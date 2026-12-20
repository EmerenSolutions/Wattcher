import Foundation

private extension PowerMonitor {
    @discardableResult
    func update(placement: Bool?) -> Int {
        let request = beginQuery()
        resolve(request, placement: placement)
        return request
    }
}

@MainActor @main
struct MonitorTests {
    static func main() {
        var events: [PowerMonitor.Trigger] = []
        var pauses = 0
        let liveTimers = CommandLine.arguments.contains("--timers")
        let monitor = PowerMonitor(
            makeSource: liveTimers ? PowerMonitor.powerSource : fakeSource, read: { events.append($0) },
            stop: { pauses += 1 })
        monitor.update(placement: false)
        monitor.receive()
        precondition(!monitor.active && !monitor.observing && events.isEmpty)
        monitor.update(placement: nil)
        precondition(!monitor.active)
        monitor.update(placement: true)
        precondition(monitor.active && events == [.start])
        monitor.update(placement: true)
        monitor.update(placement: nil)
        monitor.receive()
        precondition(events == [.start, .notification])
        monitor.update(placement: false)
        monitor.receive()
        precondition(!monitor.active && !monitor.observing && pauses == 1 && events.count == 2)
        monitor.sleep()
        monitor.wake()
        precondition(!monitor.active && pauses == 1)
        monitor.update(placement: true)
        monitor.sleep()
        monitor.update(placement: true)
        monitor.receive()
        precondition(!monitor.active && !monitor.observing && events.count == 3 && pauses == 2)
        monitor.wake()
        precondition(monitor.active && events.last == .start && events.count == 4)
        monitor.update(placement: false)
        testOutage(initial: nil)
        testOutage(initial: true)
        testLateReplies()
        testListenerRecovery()
        testListenerBackoff()
        testActiveTeardown()
        testInterruptedRegistration()
        print("Placement, notification, backoff, recovery and sleep transitions passed")
        if liveTimers {
            events.removeAll()
            monitor.update(placement: true)
            let observing = monitor.observing
            // Exercise the real five-second query timeout alongside the fallback timer.
            let startup = PowerMonitor(makeSource: fakeSource, read: { _ in }, stop: {})
            let request = startup.beginQuery()
            RunLoop.main.run(until: Date().addingTimeInterval(6))
            precondition(startup.active && startup.placed == nil)
            startup.resolve(request, placement: false)
            precondition(!startup.active)
            let ticks = events.filter { $0 == .fallback }.count
            // A missing listener retries after one and then two seconds.
            // Recovery on either attempt restores the five-second fallback.
            precondition(observing ? ticks == 1 : (1...2).contains(ticks))
            monitor.update(placement: false)
            let count = events.count
            RunLoop.main.run(until: Date().addingTimeInterval(11))
            precondition(events.count == count)
            monitor.update(placement: true)
            precondition(events.count == count + 1 && events.last == .start)
            monitor.update(placement: false)
            print("Live fallback fired, no callbacks for 11 seconds when absent, immediate resume passed")
        }
    }

    /// Inert source to exercise the real run-loop registration and teardown without IOKit.
    private static func fakeSource(_: PowerMonitor) -> CFRunLoopSource? {
        var context = CFRunLoopSourceContext()
        context.perform = { _ in }
        return CFRunLoopSourceCreate(nil, 0, &context)
    }

    /// The listener borrows its owner. Dropping the owner during a pending
    /// placement query must invalidate that source before another callback.
    private static func testActiveTeardown() {
        var source: CFRunLoopSource?
        var monitor: PowerMonitor? = PowerMonitor(
            makeSource: { owner in
                source = fakeSource(owner)
                return source
            }, read: { _ in }, stop: {})
        monitor?.update(placement: true)
        _ = monitor?.beginQuery()
        precondition(CFRunLoopContainsSource(CFRunLoopGetMain(), source, .defaultMode))
        monitor = nil
        precondition(!CFRunLoopSourceIsValid(source))
    }

    private static func testListenerRecovery() {
        var attempts = 0
        var listener: CFRunLoopSource?
        var events: [PowerMonitor.Trigger] = []
        let monitor = PowerMonitor(
            makeSource: { monitor in
                attempts += 1
                listener = attempts.isMultiple(of: 2) ? fakeSource(monitor) : nil
                return listener
            }, read: { events.append($0) }, stop: {})
        monitor.update(placement: true)
        precondition(attempts == 1 && !monitor.observing && monitor.fallbackSeconds == 1)
        monitor.fallbackTick()
        precondition(attempts == 2 && monitor.observing && monitor.fallbackSeconds == 5)
        precondition(CFRunLoopContainsSource(CFRunLoopGetMain(), listener, .defaultMode))
        monitor.receive()
        monitor.fallbackTick()
        precondition(events == [.start, .fallback, .notification, .fallback] && attempts == 2)

        // If a valid source later dies, the next poll restarts the short retry sequence.
        CFRunLoopSourceInvalidate(listener)
        monitor.fallbackTick()
        precondition(attempts == 3 && !monitor.observing && monitor.fallbackSeconds == 1)
        monitor.fallbackTick()
        precondition(attempts == 4 && monitor.observing && monitor.fallbackSeconds == 5)
        monitor.update(placement: false)
        precondition(!CFRunLoopSourceIsValid(listener) && monitor.fallbackSeconds == nil)
    }

    private static func testListenerBackoff() {
        var attempts = 0
        var events: [PowerMonitor.Trigger] = []
        let monitor = PowerMonitor(
            makeSource: { _ in
                attempts += 1
                return nil
            }, read: { events.append($0) }, stop: {})
        monitor.update(placement: true)
        var elapsed = 0
        let registrations = [0, 1, 3, 7, 17, 37, 77, 137, 197]
        let intervals = [1, 2, 4] + Array(repeating: 5, count: 38)
        for seconds in intervals {
            monitor.update(placement: true)
            precondition(monitor.fallbackSeconds == seconds)
            elapsed += seconds
            monitor.fallbackTick()
            precondition(attempts == registrations.filter { $0 <= elapsed }.count)
        }
        precondition(events == [.start] + Array(repeating: .fallback, count: intervals.count))
        monitor.update(placement: false)
    }

    private static func testInterruptedRegistration() {
        var attempts = 0
        var events: [PowerMonitor.Trigger] = []
        let monitor = PowerMonitor(
            makeSource: { _ in
                attempts += 1
                return nil
            }, read: { events.append($0) }, stop: {})
        monitor.update(placement: true)
        monitor.fallbackTick()
        precondition(monitor.fallbackSeconds == 2 && attempts == 2)
        monitor.sleep()
        monitor.fallbackTick()
        precondition(monitor.fallbackSeconds == nil && attempts == 2 && events == [.start, .fallback])
        monitor.wake()
        precondition(monitor.fallbackSeconds == 1 && attempts == 3 && events.last == .start)

        // Degraded placement checks allow slow polling but never listener retries.
        events.removeAll()
        monitor.update(placement: nil)
        monitor.update(placement: nil)
        monitor.fallbackTick()
        precondition(monitor.fallbackSeconds == 15 && attempts == 3 && events == [.fallback])
        monitor.update(placement: nil)
        monitor.fallbackTick()
        precondition(monitor.fallbackSeconds == nil && attempts == 3 && events == [.fallback])
        monitor.update(placement: true)
        precondition(monitor.fallbackSeconds == 1 && attempts == 4)
        monitor.update(placement: false)
        monitor.fallbackTick()
        precondition(monitor.fallbackSeconds == nil && attempts == 4 && events == [.fallback, .start])
    }

    /// Drive the same nil result used by the timeout handler without wall-clock waits.
    private static func testOutage(initial: Bool?) {
        var events: [PowerMonitor.Trigger] = []
        var pauses = 0
        let monitor = PowerMonitor(
            makeSource: fakeSource, read: { events.append($0) }, stop: { pauses += 1 })
        if let initial { monitor.update(placement: initial) }
        let first = monitor.update(placement: nil)
        monitor.resolve(first, placement: nil)  // An error arriving after the timeout is the same miss.
        monitor.receive()
        precondition(monitor.sampling == .normal && events == [.start, .notification])
        monitor.update(placement: nil)
        monitor.receive()
        precondition(monitor.sampling == .reduced && !monitor.observing && events.count == 2)
        monitor.update(placement: nil)
        precondition(!monitor.active && pauses == 1 && monitor.placed == initial)
        monitor.sleep()
        monitor.wake()
        for _ in 0..<10 { monitor.update(placement: nil) }
        monitor.receive()
        precondition(!monitor.active && pauses == 1 && events.count == 2)
        monitor.update(placement: true)
        precondition(monitor.sampling == .normal && events.count == 3 && events.last == .start)
        monitor.update(placement: nil)
        precondition(monitor.sampling == .normal)
        monitor.update(placement: false)
        for _ in 0..<5 { monitor.update(placement: nil) }
        precondition(!monitor.active && pauses == 2 && events.count == 3)
    }

    private static func testLateReplies() {
        var events: [PowerMonitor.Trigger] = []
        let monitor = PowerMonitor(makeSource: fakeSource, read: { events.append($0) }, stop: {})
        let older = monitor.update(placement: nil)
        let latest = monitor.update(placement: nil)
        precondition(!monitor.resolve(older, placement: true))
        precondition(monitor.sampling == .reduced && monitor.placed == nil)
        precondition(monitor.resolve(latest, placement: true))
        precondition(monitor.sampling == .normal && events == [.start, .start])
        monitor.resolve(latest, placement: nil)  // A queued timeout after success has no effect.
        monitor.update(placement: nil)
        precondition(monitor.sampling == .normal)
        monitor.update(placement: nil)
        let timedOut = monitor.update(placement: nil)
        precondition(!monitor.active)
        monitor.resolve(timedOut, placement: true)
        precondition(monitor.sampling == .normal && events.count == 3)
        let beforeSleep = monitor.beginQuery()
        monitor.sleep()
        monitor.wake()
        precondition(!monitor.resolve(beforeSleep, placement: false))
        precondition(monitor.active && monitor.placed == true && events.count == 4)
        monitor.update(placement: false)
    }
}
