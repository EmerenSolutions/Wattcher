import Foundation
import IOKit.ps

/// Manages placement queries, the power listener and fallback timer on the main run loop.
@MainActor
final class PowerMonitor {
    enum Trigger: String { case start, notification, fallback }
    enum Sampling { case normal, reduced, paused }

    private let read: (Trigger) -> Void
    private let stop: () -> Void
    private let registerNotifications: Bool
    private var fallback: DispatchSourceTimer?
    private var source: CFRunLoopSource?
    private var queryID = 0
    private var timeout: DispatchSourceTimer?
    private var misses = 0
    private static let pauseAfter = 3
    private(set) var sampling: Sampling = .paused
    private(set) var placed: Bool?
    private(set) var asleep = false
    var active: Bool { sampling != .paused }
    var observing: Bool { source != nil }

    init(registerNotifications: Bool = true, read: @escaping (Trigger) -> Void, stop: @escaping () -> Void) {
        self.registerNotifications = registerNotifications
        self.read = read
        self.stop = stop
    }

    /// A hung WidgetKit query counts as one miss after five seconds. Once paused,
    /// only a confirmed placement can restart sampling, so no timeout is needed.
    func beginQuery() -> Int {
        queryID += 1
        let request = queryID
        cancelTimeout()
        if !asleep && placed != false && misses < Self.pauseAfter {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.setEventHandler { [weak self] in self?.resolve(request, placement: nil) }
            timer.schedule(deadline: .now() + 5)
            timeout = timer
            timer.resume()
        }
        return request
    }

    /// Count a timeout and its eventual error only once. A late success still
    /// matters until another query or sleep supersedes the request.
    func resolve(_ request: Int, placement: Bool?) {
        guard !asleep, queryID == request else { return }
        if let placement {
            placed = placement
            misses = 0
        } else {
            guard timeout != nil else { return }
            misses += 1
        }
        cancelTimeout()
        reconcile()
    }

    private func cancelTimeout() {
        timeout?.cancel()
        timeout = nil
    }

    func receive() {
        if sampling == .normal { read(.notification) }
    }

    func sleep() {
        queryID += 1
        cancelTimeout()
        asleep = true
        reconcile()
    }

    func wake() {
        asleep = false
        reconcile()
    }

    /// Tolerate one miss at login or during normal operation. On the second,
    /// drop the listener and poll every 15 seconds. On the third, stop both.
    /// Sleep preserves the failure count and the last confirmed placement.
    private func reconcile() {
        let next: Sampling
        if asleep || placed == false || misses >= Self.pauseAfter {
            next = .paused
        } else {
            next = misses > 1 ? .reduced : .normal
        }
        guard next != sampling else { return }
        let wasActive = active
        sampling = next
        fallback?.cancel()
        fallback = nil
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        guard active else {
            stop()
            return
        }

        if next == .normal && registerNotifications { observe() }
        // Without a listener in normal operation, poll every second to catch power changes promptly.
        let interval: DispatchTimeInterval = next == .reduced ? .seconds(15) : (observing ? .seconds(5) : .seconds(1))
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            guard let self, self.sampling == next else { return }
            self.read(.fallback)
        }
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(150))
        fallback = timer
        timer.resume()
        if !wasActive || next == .normal { read(.start) }
    }

    /// The callback borrows self. Invalidate the source on this same run loop
    /// before releasing the monitor.
    private func observe() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource(
            { pointer in
                guard let pointer else { return }
                let monitor = Unmanaged<PowerMonitor>.fromOpaque(pointer).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.receive() }
            }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    isolated deinit {
        timeout?.cancel()
        if let source { CFRunLoopSourceInvalidate(source) }
        fallback?.cancel()
    }
}
