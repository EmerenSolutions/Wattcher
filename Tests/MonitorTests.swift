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
            registerNotifications: liveTimers, read: { events.append($0) }, stop: { pauses += 1 })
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
        print("Placement, notification, backoff, recovery and sleep transitions passed")
        if liveTimers {
            events.removeAll()
            monitor.update(placement: true)
            let observing = monitor.observing
            // Exercise the real five-second query timeout alongside the fallback timer.
            let startup = PowerMonitor(registerNotifications: false, read: { _ in }, stop: {})
            let request = startup.beginQuery()
            RunLoop.main.run(until: Date().addingTimeInterval(6))
            precondition(startup.active && startup.placed == nil)
            startup.resolve(request, placement: false)
            precondition(!startup.active)
            let ticks = events.filter { $0 == .fallback }.count
            // Some machines cannot register an IOKit listener and poll every second.
            precondition(observing ? ticks == 1 : (5...6).contains(ticks))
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

    /// Drive the same nil result used by the timeout handler without wall-clock waits.
    private static func testOutage(initial: Bool?) {
        var events: [PowerMonitor.Trigger] = []
        var pauses = 0
        let monitor = PowerMonitor(
            registerNotifications: false, read: { events.append($0) }, stop: { pauses += 1 })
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
        let monitor = PowerMonitor(registerNotifications: false, read: { events.append($0) }, stop: {})
        let older = monitor.update(placement: nil)
        let latest = monitor.update(placement: nil)
        monitor.resolve(older, placement: true)
        precondition(monitor.sampling == .reduced && monitor.placed == nil)
        monitor.resolve(latest, placement: true)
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
        monitor.resolve(beforeSleep, placement: false)
        precondition(monitor.active && monitor.placed == true && events.count == 4)
        monitor.update(placement: false)
    }
}
