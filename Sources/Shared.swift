import Foundation

enum Wattcher {
    static let kind = "io.emeren.wattcher.power"
    // Both bundles and the preview get the same group as their signed entitlements.
    static let group = Bundle.main.object(forInfoDictionaryKey: "WattcherAppGroup") as? String
    static let placementHint = (group ?? kind) + ".placement"
}

/// The group holds only the latest reading. Never use the file modification date
/// as a substitute for the time at which the hardware supplied the measurement.
struct SnapshotStore {
    let url: URL

    static func shared() -> SnapshotStore? {
        guard let group = Wattcher.group else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            .map { SnapshotStore(url: $0.appendingPathComponent("current.json")) }
    }

    /// Returns nil for cleared, unreadable or malformed snapshots. Callers must
    /// check freshness against the time the reading will be displayed.
    func read() -> Reading? {
        guard let data = try? Data(contentsOf: url),
            let result = try? JSONDecoder().decode(Reading.self, from: data),
            result.inputW >= 0, result.usageW >= 0
        else { return nil }
        return result
    }

    func write(_ value: Reading?) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

/// A widget timeline entry. Its date specifies when to show it, while
/// a non-nil reading keeps the original measurement time.
struct PowerFrame: Equatable {
    let date: Date
    let reading: Reading?
    let showAge: Bool

    /// Age and expire readings from the hardware timestamp even when WidgetKit delays a reload.
    static func schedule(_ reading: Reading?, now: Date) -> [PowerFrame] {
        guard let reading, Freshness.isValid(reading, at: now) else {
            return [PowerFrame(date: now, reading: nil, showAge: false)]
        }
        let warning = reading.date.addingTimeInterval(Freshness.warn)
        let expiry = reading.date.addingTimeInterval(Freshness.expire)
        var frames = [PowerFrame(date: now, reading: reading, showAge: now >= warning)]
        if now < warning {
            frames.append(PowerFrame(date: warning, reading: reading, showAge: true))
        }
        frames.append(PowerFrame(date: expiry, reading: nil, showAge: false))
        return frames
    }
}
