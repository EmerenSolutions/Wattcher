import Foundation

/// One clear on removal and at most two retries on later placement checks.
/// A successful clear ends all disk activity until sampling resumes.
struct SnapshotClear {
    private var remaining = 3

    mutating func attempt(_ clear: () throws -> Void) rethrows {
        guard remaining > 0 else { return }
        remaining -= 1
        try clear()
        remaining = 0
    }
}

/// Limits disk writes and WidgetKit requests independently. Changes in power
/// source, direction or availability bypass both limits.
struct Publication {
    private static let normalInterval: TimeInterval = 45
    private static let earlyInterval: TimeInterval = 15
    private static let earlyCooldown: TimeInterval = 180

    private var last: Reading?
    private var savedAt: Date?
    private var requestedAt: Date?
    private var requestedSource: Date?
    private var lastEarlyRequest: Date?
    private var earlyRefreshAvailable = false
    private var pending = false

    mutating func finishPause(asleep: Bool) {
        // Keep a successful sleep clear so a pre-wake sample won't publish nil twice.
        // A failed clear leaves the old reading in last. Retry on wake in that case.
        // Clear the previous reading on removal, but keep the early refresh limit.
        if !asleep || last != nil { self = Publication(lastEarlyRequest: lastEarlyRequest) }
    }

    /// Returns true when the host should request a timeline reload. A saved reading
    /// can remain pending until a later poll, even if the sensor reports the same value.
    /// If saving throws, the next poll can retry without waiting for the write interval.
    mutating func publish(_ value: Reading?, now: Date, save: (Reading?) throws -> Void) rethrows -> Bool {
        let changed = savedAt == nil || value?.plugged != last?.plugged || value?.status != last?.status
        if changed || (value != last && !(0..<5).contains(now.timeIntervalSince(savedAt ?? now))) {
            try save(value)
            // After a quiet interval, the sensor sometimes delivers a second reading
            // within a few seconds. Frequent samples don't enable more requests.
            if value == nil {
                earlyRefreshAvailable = false
            } else if let value, let last, value.date.timeIntervalSince(last.date) >= Self.normalInterval {
                earlyRefreshAvailable = true
            }
            last = value
            savedAt = now
            pending = true
        }
        guard pending else { return false }
        // At launch the first sample may already be nearly a minute old.
        // Check both the time since our request and the advance in source time.
        if !changed, let requestedAt, let requestedSource, let last,
            (0..<Self.normalInterval).contains(now.timeIntervalSince(requestedAt)),
            (0..<Self.normalInterval).contains(last.date.timeIntervalSince(requestedSource))
        {
            // The existing poll or notification can release a saved update early.
            guard earlyRefreshAvailable, now.timeIntervalSince(requestedAt) >= Self.earlyInterval else {
                return false
            }
            if let lastEarlyRequest, (0..<Self.earlyCooldown).contains(now.timeIntervalSince(lastEarlyRequest)) {
                return false
            }
            earlyRefreshAvailable = false
            lastEarlyRequest = now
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

    /// Dropping the averaging window during a placement outage must preserve
    /// the wake cutoff until the first fresh measurement arrives.
    mutating func resetWindow() {
        window.reset()
    }

    mutating func sleep() {
        asleep = true
        window.reset()
    }

    /// Discards the pre-sleep window. Only samples from the wake second or later
    /// can seed the next window, even if the registry still holds a recent reading.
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
