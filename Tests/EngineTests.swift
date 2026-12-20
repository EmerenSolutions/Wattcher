import Foundation

@main
struct EngineTests {
    static func sample(
        _ second: TimeInterval,
        input: Int = 0,
        usage: Int = 0,
        battery: Int = 0,
        plugged: Bool = true
    ) -> PowerSample {
        PowerSample(
            date: Date(timeIntervalSinceReferenceDate: second),
            inputMW: input, usageMW: usage, batteryMW: battery, plugged: plugged
        )
    }

    static func main() throws {
        try checkReadings()
        checkAverages()
        checkResets()
        checkFreshness()
        print("Engine tests passed")
    }

    static func checkReadings() throws {
        var window = PowerWindow()
        let fixture = sample(0, input: 64_750, usage: 12_250, battery: 52_500)
        let reading = window.add(fixture)
        precondition(
            reading
                == Reading(
                    date: fixture.date, inputW: 65, usageW: 12, status: .charging, plugged: true, sampleCount: 1
                ))
        let encoded = try JSONEncoder().encode(reading)
        let decoded = try JSONDecoder().decode(Reading.self, from: encoded)
        precondition(decoded == reading)
        let legacy = Data(#"{"date":0,"inputW":65,"usageW":12,"status":"CHARGING","plugged":true}"#.utf8)
        let previous = try JSONDecoder().decode(Reading.self, from: legacy)
        precondition(previous.sampleCount == nil && previous.status == .charging)

        for (battery, expected) in [
            (-501, "DRAINING"), (-500, "IDLE"), (0, "IDLE"),
            (500, "IDLE"), (501, "CHARGING"),
        ] {
            window.reset()
            let result = window.add(sample(1, input: 4_499, usage: 4_500, battery: battery))
            precondition(result.inputW == 4 && result.usageW == 5)
            precondition(result.status.rawValue == expected)
        }

        window.reset()
        let weak = window.add(sample(2, input: 18_000, usage: 29_000, battery: -11_000))
        precondition(weak.plugged && weak.status == .draining)
        let off = window.add(sample(3, usage: 11_000, battery: -11_000, plugged: false))
        precondition(!off.plugged && off.status == .draining && off.inputW == 0)
    }

    static func checkAverages() {
        var window = PowerWindow()
        _ = window.add(sample(0, input: 1_500, usage: 2_500, battery: 2_000))
        let mean = window.add(sample(1, input: 1_490, usage: 2_480, battery: -1_000))
        precondition(mean.sampleCount == 2)
        precondition(mean.inputW == 1 && mean.usageW == 2 && mean.status == .idle)
        precondition(mean.date == sample(1).date)
        let replacement = window.add(sample(1, battery: -999))
        precondition(replacement.status == .charging && replacement.sampleCount == 2)

        window.reset()
        _ = window.add(sample(0, input: 100_000, usage: 20_000, battery: 80_000))
        for tick in 1...8 { _ = window.add(sample(Double(tick))) }
        let tenth = window.add(sample(9))
        precondition(tenth.sampleCount == 10)
        precondition(tenth.inputW == 10 && tenth.usageW == 2 && tenth.status == .charging)
        let eleventh = window.add(sample(9.98))
        precondition(eleventh.inputW == 0 && eleventh.usageW == 0 && eleventh.status == .idle)

        window.reset()
        _ = window.add(sample(0, input: 100_000))
        for tick in 1...8 { _ = window.add(sample(Double(tick) * 1.125)) }
        precondition(window.add(sample(10)).inputW == 0)
    }

    static func checkResets() {
        var window = PowerWindow()
        _ = window.add(sample(0, usage: 25_000, battery: -25_000, plugged: false))
        let ac = window.add(sample(1, input: 12_000, usage: 9_000, battery: 3_000))
        precondition(ac.sampleCount == 1)
        precondition(ac.plugged && ac.inputW == 12 && ac.usageW == 9 && ac.status == .charging)
        window.reset()
        precondition(window.add(sample(2)).inputW == 0)
        for time in [5.0, 7.0, 7_000.0, 1.0] {
            _ = window.add(sample(3, input: 80_000, battery: 80_000))
            let result = window.add(sample(time))
            precondition(result.sampleCount == 1)
            precondition(result.inputW == 0 && result.status == .idle)
        }
    }

    static func checkFreshness() {
        var window = PowerWindow()
        let reading = window.add(sample(1_000))
        precondition(Freshness.warn == 60 && Freshness.expire == 300)
        for age in [-1.0, 0, 59, 60, 299.99, 300, 301] {
            let valid = Freshness.isValid(reading, at: reading.date.addingTimeInterval(age))
            precondition(valid == (age >= 0 && age < 300))
        }
    }
}
