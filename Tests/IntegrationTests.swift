import Foundation

@main
struct IntegrationTests {
    static func checkRemoval() {
        for failures in 0...4 {
            var removal = SnapshotClear()
            var attempts = 0
            for _ in 0..<12 {
                try? removal.attempt {
                    attempts += 1
                    if attempts <= failures { throw CocoaError(.fileWriteNoPermission) }
                }
            }
            precondition(attempts == min(failures + 1, 3))
        }
    }

    static func checkRefreshTiming() {
        let start = Date(timeIntervalSinceReferenceDate: 25_000)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        var publication = Publication()
        var writes = 0
        func poll(_ time: Double, source: Double, plugged: Bool = true) -> Bool {
            let reading = Reading(
                date: at(source), inputW: plugged ? 15 : 0, usageW: 20,
                status: .draining, plugged: plugged, sampleCount: 1)
            return publication.publish(reading, now: at(time)) { _ in writes += 1 }
        }

        // A quiet interval followed by two readings two seconds apart.
        precondition(poll(-60, source: -60))
        precondition(poll(0, source: 0))
        precondition(!poll(2, source: 2) && writes == 2)
        precondition(!poll(5, source: 2) && writes == 3)
        precondition(!poll(14.99, source: 2))
        precondition(poll(15, source: 2) && writes == 3)
        precondition(!poll(16, source: 2))
        // During the cooldown, a saved sample still gets its ordinary reload.
        precondition(!poll(20, source: 20))
        precondition(!poll(30, source: 20))
        precondition(!poll(59.99, source: 20))
        precondition(poll(60, source: 20))
        // A 45-second advance in the source or a power change bypasses the limit.
        precondition(poll(65, source: 65))
        precondition(poll(66, source: 66, plugged: false))
        publication.finishPause(asleep: false)
        precondition(poll(105, source: 105))
        precondition(poll(175, source: 175))
        precondition(!poll(180, source: 180))
        precondition(!poll(194.99, source: 180))
        precondition(poll(195, source: 180))
        precondition(!poll(400, source: 180))  // No update pending.
        precondition(poll(405, source: 405))
        precondition(poll(420, source: 420))

        // Even after the cooldown expires, a continuous stream stays on the
        // ordinary schedule until there is another gap in hardware updates.
        for second in 421...825 {
            let expected = (second - 420).isMultiple(of: 45)
            precondition(poll(Double(second), source: Double(second)) == expected)
        }
    }

    static func checkSleepPublication() {
        let start = Date(timeIntervalSinceReferenceDate: 25_000)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        func sample(_ seconds: Double) -> PowerSample {
            PowerSample(date: at(seconds), inputMW: 23000, usageMW: 11000, batteryMW: 12000, plugged: true)
        }
        enum Failure: Error { case write }
        for staleFirst in [false, true] {
            for failedClear in [false, true] {
                var sampler = Sampler()
                var publication = Publication()
                var writes: [Reading?] = []
                func poll(_ source: Double, _ time: Double) -> Bool {
                    let value = sampler.accept(sample(source), at: at(time))
                    return publication.publish(value, now: at(time)) { writes.append($0) }
                }
                precondition(poll(0, 0))
                sampler.sleep()
                let cleared = try? publication.publish(nil, now: at(1)) { value in
                    if failedClear { throw Failure.write }
                    writes.append(value)
                }
                precondition(cleared == (failedClear ? nil : true))
                publication.finishPause(asleep: sampler.asleep)
                sampler.wake(at: at(2))
                if staleFirst {
                    precondition(poll(0, 2) == failedClear)
                    precondition(!poll(0, 2.5))
                    precondition(writes.count == 2 && writes[1] == nil)
                }
                // Even a short sleep and an unchanged status must allow fresh data immediately.
                precondition(poll(3, 3))
                precondition(writes.count == (failedClear && !staleFirst ? 2 : 3))
                precondition(writes.last!?.date == at(3))
                publication.finishPause(asleep: false)
                precondition(poll(3, 4))
            }
        }
    }

    static func checkInvalidSnapshots(_ store: SnapshotStore, now: Date) throws {
        func sample(_ date: Date, input: Int = 0, usage: Int = 18, count: Int? = 1) -> Reading {
            Reading(date: date, inputW: input, usageW: usage, status: .draining, plugged: false, sampleCount: count)
        }
        // Foundation accepts these dates, but converting their ages to Int would trap.
        for invalid in [
            sample(Date(timeIntervalSinceReferenceDate: 1e100)),
            sample(Date(timeIntervalSinceReferenceDate: -1e100)),
            sample(now.addingTimeInterval(0.5)), sample(now, input: 20), sample(now, usage: 1001),
            sample(now, count: 0), sample(now, count: 11),
        ] {
            try store.write(invalid)
            precondition(store.read() == nil, "Invalid snapshot reached the widget")
        }
        let legacy = sample(now, count: nil)
        try store.write(legacy)
        precondition(store.read() == legacy)
    }

    static func main() throws {
        checkRemoval()
        checkSleepPublication()
        checkRefreshTiming()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(url: directory.appendingPathComponent("current.json"))
        let now = Date(timeIntervalSinceReferenceDate: 25_000)
        func reading(_ seconds: TimeInterval, _ status: ChargeStatus = .charging, _ plugged: Bool = true) -> Reading {
            Reading(
                date: now.addingTimeInterval(seconds), inputW: plugged ? 23 : 0,
                usageW: status == .charging ? 11 : 29, status: status, plugged: plugged, sampleCount: 1)
        }
        let current = reading(0)
        precondition(store.read() == nil)
        try Data("invalid".utf8).write(to: store.url)
        precondition(store.read() == nil)
        try checkInvalidSnapshots(store, now: now)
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
        // A placement failure can pause and resume sampling before the registry updates.
        sampler.resetWindow()
        precondition(sampler.accept(sample, at: now.addingTimeInterval(12)) == nil)
        let fresh = PowerSample(
            date: now.addingTimeInterval(10), inputMW: 0, usageMW: 29000, batteryMW: -29000, plugged: false)
        precondition(sampler.accept(fresh, at: now.addingTimeInterval(13)) == reading(10, .draining, false))
        sampler.resetWindow()
        let next = PowerSample(
            date: now.addingTimeInterval(11), inputMW: 0, usageMW: 17000, batteryMW: -17000, plugged: false)
        precondition(sampler.accept(next, at: now.addingTimeInterval(14))?.usageW == 17)
        precondition(sampler.accept(nil, at: now.addingTimeInterval(15)) == nil)
        precondition(sampler.accept(fresh, at: now.addingTimeInterval(310)) == nil)
        print("Publication, storage, sleep, wake and timeline tests passed")
    }
}
