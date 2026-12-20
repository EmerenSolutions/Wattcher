import Foundation
import IOKit.ps

/// Manages placement queries, the power listener and fallback timer on the main run loop.
@MainActor
final class PowerMonitor {
    enum Trigger: String { case start, notification, fallback }
    enum Sampling { case normal, reduced, paused }

    typealias SourceFactory = @MainActor (PowerMonitor) -> CFRunLoopSource?

    private let read: (Trigger) -> Void
    private let stop: () -> Void
    private let makeSource: SourceFactory
    private var fallback: DispatchSourceTimer?
    private var source: CFRunLoopSource?
    private static let retryDelays = [1, 2, 4, 10, 20, 40, 60]
    private var retryIndex = 0
    private var retryRemaining = 0
    private var queryID = 0
    private var timeout: DispatchSourceTimer?
    private var misses = 0
    private static let pauseAfter = 3
    private(set) var sampling: Sampling = .paused
    private(set) var placed: Bool?
    private(set) var asleep = false
    var active: Bool { sampling != .paused }
    var observing: Bool { source.map(CFRunLoopSourceIsValid) ?? false }

    /// Keep polling at most five seconds apart in normal mode. Only the first
    /// three retries need shorter intervals. No separate retry timer runs.
    var fallbackSeconds: Int? {
        switch sampling {
        case .paused: nil
        case .reduced: 15
        case .normal: retryRemaining > 0 ? min(5, retryRemaining) : 5
        }
    }

    init(
        makeSource: @escaping SourceFactory = PowerMonitor.powerSource,
        read: @escaping (Trigger) -> Void, stop: @escaping () -> Void
    ) {
        self.makeSource = makeSource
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
    @discardableResult
    func resolve(_ request: Int, placement: Bool?) -> Bool {
        guard !asleep, queryID == request else { return false }
        if let placement {
            placed = placement
            misses = 0
        } else {
            guard timeout != nil else { return false }
            misses += 1
        }
        cancelTimeout()
        reconcile()
        return true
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
        retryIndex = 0
        retryRemaining = 0
        guard active else {
            stop()
            return
        }

        if next == .normal { observe() }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            guard let self, self.sampling == next else { return }
            self.fallbackTick()
        }
        fallback = timer
        scheduleFallback()
        timer.resume()
        if !wasActive || next == .normal { read(.start) }
    }

    private func scheduleFallback() {
        guard let seconds = fallbackSeconds else { return }
        fallback?.schedule(
            deadline: .now() + .seconds(seconds), repeating: .seconds(seconds), leeway: .milliseconds(150))
    }

    /// Count scheduled seconds so a delayed timer never causes a burst of
    /// catch-up attempts. Successful placement queries leave the backoff intact.
    func fallbackTick() {
        guard let seconds = fallbackSeconds else { return }
        if sampling == .normal && !observing {
            retryRemaining = max(0, retryRemaining - seconds)
            if retryRemaining == 0 { observe() }
            if fallbackSeconds != seconds { scheduleFallback() }
        }
        read(.fallback)
    }

    private func observe() {
        source = makeSource(self)
        if let source, CFRunLoopSourceIsValid(source) {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            retryIndex = 0
        } else {
            retryRemaining = Self.retryDelays[retryIndex]
            retryIndex = min(retryIndex + 1, Self.retryDelays.count - 1)
        }
    }

    /// The callback borrows the monitor. Invalidate the source on this same
    /// run loop before releasing the monitor.
    static func powerSource(for monitor: PowerMonitor) -> CFRunLoopSource? {
        let context = Unmanaged.passUnretained(monitor).toOpaque()
        return IOPSNotificationCreateRunLoopSource(
            { pointer in
                guard let pointer else { return }
                let monitor = Unmanaged<PowerMonitor>.fromOpaque(pointer).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.receive() }
            }, context)?.takeRetainedValue()
    }

    isolated deinit {
        timeout?.cancel()
        if let source { CFRunLoopSourceInvalidate(source) }
        fallback?.cancel()
    }
}
