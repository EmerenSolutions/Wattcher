import Foundation

/// A hardware measurement in milliwatts. Positive battery power means charging.
struct PowerSample {
    let date: Date
    let inputMW: Int
    let usageMW: Int
    let batteryMW: Int
    let plugged: Bool
}

enum ChargeStatus: String, Codable {
    case charging = "CHARGING"
    case draining = "DRAINING"
    case idle = "IDLE"
}

/// The snapshot shared with the widget. Wattages are rounded for display.
/// Battery direction comes from the unrounded battery flow, so a plugged-in Mac can still be draining.
struct Reading: Codable, Equatable {
    let date: Date
    let inputW: Int
    let usageW: Int
    let status: ChargeStatus
    let plugged: Bool
    /// Only single-sample readings can be checked against raw telemetry.
    /// Snapshots saved by older versions have no window size.
    private(set) var sampleCount: Int?
}

/// Smooths up to ten seconds of consecutive readings before rounding to whole watts.
struct PowerWindow {
    private var samples: [PowerSample] = []

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    /// Replaces a repeated timestamp. A power source change, a backwards clock
    /// or a gap of at least two seconds starts a new averaging window.
    mutating func add(_ sample: PowerSample) -> Reading {
        if let previous = samples.last {
            let elapsed = sample.date.timeIntervalSince(previous.date)
            // Hardware timestamps have one-second resolution. After a gap,
            // averaging across old and new loads could hide a change in direction.
            if sample.plugged != previous.plugged || elapsed < 0 || elapsed >= 2 {
                reset()
            } else if elapsed == 0 {
                samples.removeLast()  // A cached measurement gets only one vote.
            }
        }

        // Bound both age and count even if a source supplies subsecond timestamps.
        samples.removeAll { sample.date.timeIntervalSince($0.date) >= 10 }
        if samples.count == 10 { samples.removeFirst() }
        samples.append(sample)

        var input = 0.0, usage = 0.0, battery = 0.0
        for value in samples {
            input += Double(value.inputMW)
            usage += Double(value.usageMW)
            battery += Double(value.batteryMW)
        }
        let count = Double(samples.count)
        let net = battery / count
        // Treat fluctuations within half a watt of zero as idle to avoid flicker.
        let status: ChargeStatus = net > 500 ? .charging : (net < -500 ? .draining : .idle)

        return Reading(
            date: sample.date,
            inputW: Int((input / count / 1_000).rounded()),
            usageW: Int((usage / count / 1_000).rounded()),
            status: status,
            plugged: sample.plugged,
            sampleCount: samples.count
        )
    }
}

/// Show the sample age after a typical minute-long hardware interval.
/// After five minutes, hide both the wattages and the last known direction.
struct Freshness {
    static let warn: TimeInterval = 60
    static let expire: TimeInterval = 300

    static func isValid(_ reading: Reading, at date: Date) -> Bool {
        let age = date.timeIntervalSince(reading.date)
        return age >= 0 && age < expire
    }
}
