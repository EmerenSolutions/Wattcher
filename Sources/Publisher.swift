import Foundation

/// Limits disk writes and WidgetKit requests independently. Changes in power
/// source, direction or availability bypass both limits.
struct Publication {
    private var last: Reading?
    private var savedAt: Date?
    private var requestedAt: Date?
    private var requestedSource: Date?
    private var pending = false

    /// Returns true when the host should request a timeline reload.
    mutating func publish(_ value: Reading?, now: Date, save: (Reading?) throws -> Void) rethrows -> Bool {
        let changed = savedAt == nil || value?.plugged != last?.plugged || value?.status != last?.status
        if changed || (value != last && !(0..<5).contains(now.timeIntervalSince(savedAt ?? now))) {
            try save(value)
            last = value
            savedAt = now
            pending = true
        }
        guard pending else { return false }
        // At launch the first sample may already be nearly a minute old.
        // Either 45 seconds of elapsed time or a 45-second jump in sample
        // time lets a pending update through.
        if !changed, let requestedAt, let requestedSource, let last,
           (0..<45).contains(now.timeIntervalSince(requestedAt)),
           (0..<45).contains(last.date.timeIntervalSince(requestedSource)) {
            return false
        }
        pending = false
        requestedAt = now
        requestedSource = last?.date
        return true
    }
}

/// Rejects stale snapshots, including samples left in the registry across sleep.
struct Sampler {
    private var window = PowerWindow()
    private var earliest: Date?
    private(set) var asleep = false

    mutating func sleep() {
        asleep = true
        window.reset()
    }

    mutating func wake(at date: Date) {
        asleep = false
        window.reset()
        // The hardware timestamp has whole-second precision.
        earliest = Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    mutating func accept(_ sample: PowerSample?, at now: Date) -> Reading? {
        guard !asleep, let sample, sample.date >= (earliest ?? .distantPast) else {
            window.reset()
            return nil
        }
        let reading = window.add(sample)
        guard Freshness.isValid(reading, at: now) else {
            window.reset()
            return nil
        }
        earliest = nil
        return reading
    }
}
