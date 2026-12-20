import Foundation

@main
struct IntegrationTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(url: directory.appendingPathComponent("current.json"))
        let now = Date(timeIntervalSinceReferenceDate: 25_000)
        func reading(_ seconds: TimeInterval, _ status: ChargeStatus = .charging, _ plugged: Bool = true) -> Reading {
            Reading(date: now.addingTimeInterval(seconds), inputW: plugged ? 23 : 0,
                    usageW: status == .charging ? 11 : 29, status: status, plugged: plugged)
        }
        let current = reading(0)
        precondition(store.read() == nil)
        try Data("invalid".utf8).write(to: store.url)
        precondition(store.read() == nil)
        let missing = [PowerFrame(date: now, reading: nil, showAge: false)]
        precondition(PowerFrame.schedule(nil, now: now) == missing)
        precondition(PowerFrame.schedule(reading(1), now: now) == missing)
        precondition(PowerFrame.schedule(reading(-300), now: now) == missing)
        let plan = PowerFrame.schedule(current, now: now)
        precondition(plan.map { $0.date.timeIntervalSince(now) } == [0, 60, 300])
        precondition(plan.map(\.showAge) == [false, true, false])
        precondition(plan.map(\.reading) == [current, current, nil])
        for age in [60.0, 90.0, 299.0] {
            let aged = PowerFrame.schedule(reading(-age), now: now)
            precondition(aged.count == 2 && aged[0].showAge)
            precondition(aged[1].date == now.addingTimeInterval(300 - age) && aged[1].reading == nil)
        }
        var publication = Publication()
        func tick(_ value: Reading?, _ time: TimeInterval, expectReload: Bool) throws {
            let changed = try publication.publish(value, now: now.addingTimeInterval(time), save: store.write)
            precondition(changed == expectReload)
        }
        try tick(current, 0, expectReload: true)
        precondition(store.read() == current)
        try tick(current, 1, expectReload: false)
        try tick(reading(2), 2, expectReload: false)
        precondition(store.read() == current)
        try tick(reading(5), 5, expectReload: false)
        precondition(store.read() == reading(5))
        try tick(reading(53), 53, expectReload: true)
        try tick(reading(54, .draining), 54, expectReload: true)
        try tick(reading(55, .draining, false), 55, expectReload: true)
        try tick(nil, 56, expectReload: true)
        precondition(store.read() == nil)
        try tick(nil, 57, expectReload: false)
        enum Failure: Error { case write }
        do {
            _ = try publication.publish(current, now: now) { _ in throw Failure.write }
            fatalError("Failed write accepted")
        } catch Failure.write {}
        try tick(current, 0, expectReload: true)
        precondition(store.read() == current)
        // A poll served from cache must not swallow a previously delayed reload.
        try tick(reading(25), 25, expectReload: false)
        try tick(reading(25), 45, expectReload: true)
        try tick(reading(25), 46, expectReload: false)
        try tick(reading(78), 78, expectReload: true)
        var sampler = Sampler()
        let sample = PowerSample(date: now, inputMW: 23000, usageMW: 11000, batteryMW: 12000, plugged: true)
        precondition(sampler.accept(sample, at: now) == current)
        sampler.sleep()
        precondition(sampler.asleep && sampler.accept(sample, at: now) == nil)
        sampler.wake(at: now.addingTimeInterval(10.5))
        precondition(!sampler.asleep && sampler.accept(sample, at: now.addingTimeInterval(11)) == nil)
        let fresh = PowerSample(date: now.addingTimeInterval(10), inputMW: 0, usageMW: 29000, batteryMW: -29000, plugged: false)
        precondition(sampler.accept(fresh, at: now.addingTimeInterval(11)) == reading(10, .draining, false))
        precondition(sampler.accept(nil, at: now.addingTimeInterval(12)) == nil)
        precondition(sampler.accept(fresh, at: now.addingTimeInterval(310)) == nil)
        print("Publication, storage, sleep, wake and timeline tests passed")
    }
}
