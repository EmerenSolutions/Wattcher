import Foundation

@MainActor @main
struct MonitorTests {
    static func main() {
        var events: [PowerMonitor.Trigger] = []
        var pauses = 0
        let monitor = PowerMonitor(read: { events.append($0) }, stop: { pauses += 1 })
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
        let startup = PowerMonitor(read: { events.append($0) }, stop: {})
        startup.update(placement: nil)
        precondition(startup.active && events.count == 5)
        startup.update(placement: false)
        precondition(!startup.active)
        print("Placement, notification, error handling and sleep transitions passed")
        if CommandLine.arguments.contains("--timers") {
            events.removeAll()
            monitor.update(placement: true)
            let observing = monitor.observing
            RunLoop.main.run(until: Date().addingTimeInterval(6))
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
}
