import Foundation
import IOKit.ps

/// Manages the power listener and fallback timer on the main run loop.
/// Sleep or confirmed removal of the last widget stops both.
@MainActor
final class PowerMonitor {
    enum Trigger: String { case start, notification, fallback }
    private let read: (Trigger) -> Void
    private let stop: () -> Void
    private var fallback: DispatchSourceTimer?
    private var source: CFRunLoopSource?
    private(set) var placed: Bool?
    private(set) var asleep = false
    var active: Bool { fallback != nil }
    var observing: Bool { source != nil }

    init(read: @escaping (Trigger) -> Void, stop: @escaping () -> Void) {
        self.read = read
        self.stop = stop
    }

    /// A nil placement means the current placement is unknown. Keep the last known state,
    /// or start sampling while waiting for the first successful query.
    func update(placement: Bool?) {
        guard !asleep else { return }
        if let placement { placed = placement }
        if placed == false {
            pause()
        } else if !active {
            // The callback borrows self. Invalidate the source on this same
            // run loop before releasing the monitor.
            let context = Unmanaged.passUnretained(self).toOpaque()
            source = IOPSNotificationCreateRunLoopSource(
                { pointer in
                    guard let pointer else { return }
                    let monitor = Unmanaged<PowerMonitor>.fromOpaque(pointer).takeUnretainedValue()
                    MainActor.assumeIsolated { monitor.receive() }
                }, context)?.takeRetainedValue()
            if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }

            // Check for missed updates every five seconds. Without a listener,
            // poll every second to catch power changes promptly.
            let interval: DispatchTimeInterval = source == nil ? .seconds(1) : .seconds(5)
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.setEventHandler { [weak self] in
                guard let self, self.active else { return }
                self.read(.fallback)
            }
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(150))
            fallback = timer
            timer.resume()
            read(.start)
        }
    }

    func receive() {
        if active { read(.notification) }
    }

    func sleep() {
        asleep = true
        pause()
    }

    func wake() {
        asleep = false
        update(placement: nil)
    }

    private func pause() {
        guard active else { return }
        fallback?.cancel()
        fallback = nil
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        stop()
    }

    isolated deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
        fallback?.cancel()
    }
}
