import Foundation

@main
struct SensorTests {
    static func testCache() {
        let sensor = PowerSensor()
        let stamp = 1_799_999_947
        let now = Date(timeIntervalSince1970: TimeInterval(stamp))
        var properties: [String: Any] = [
            "UpdateTime": stamp, "ExternalConnected": true,
            "PowerTelemetryData": ["SystemPowerIn": 64_750, "SystemLoad": 12_250, "BatteryPower": 52_500],
        ]
        var loads = 0
        func read(at date: Date, missing: String? = nil, failed: Bool = false) -> PowerSample? {
            sensor.readSnapshot(
                now: date,
                property: { key in
                    key == missing ? nil : properties[key]
                },
                snapshot: {
                    loads += 1
                    return failed ? nil : properties as NSDictionary
                })
        }

        precondition(read(at: now)?.date == now)
        // A frozen sensor never makes its old sample appear fresh.
        precondition(read(at: now.addingTimeInterval(Freshness.expire))?.date == now)
        precondition(loads == 1 && sensor.cacheHitCount == 1)

        // Unplugging can precede the next telemetry update. Never return the
        // old cached charging value, or cache a failed read that blocks recovery.
        properties["ExternalConnected"] = false
        precondition(read(at: now) == nil)
        properties["PowerTelemetryData"] = ["SystemPowerIn": 0, "SystemLoad": 10_500, "BatteryPower": -10_500]
        precondition(read(at: now)?.batteryMW == -10_500)
        precondition(loads == 3)
        let later = now.addingTimeInterval(60)
        properties["UpdateTime"] = stamp + 60
        precondition(read(at: later)?.date == later)
        precondition(loads == 4)
        precondition(read(at: later, missing: "ExternalConnected")?.plugged == false)
        precondition(read(at: later, missing: "UpdateTime", failed: true) == nil)
        precondition(read(at: later)?.date == later)
        precondition(loads == 7)
        sensor.invalidate()
        precondition(read(at: later)?.date == later)
        precondition(read(at: now) == nil)  // A clock reversal invalidates the cache.
        precondition(loads == 9 && sensor.fullReadCount == loads && sensor.cacheHitCount == 1)
    }

    static func main() {
        testCache()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func decode(
            input: Any? = 64_750, usage: Any? = 12_250,
            battery: Any? = 52_500, plugged: Any? = true,
            updated: Any? = 1_799_999_947
        ) -> PowerSample? {
            let telemetry = NSMutableDictionary()
            telemetry["SystemPowerIn"] = input
            telemetry["SystemLoad"] = usage
            telemetry["BatteryPower"] = battery
            let properties = NSMutableDictionary()
            properties["PowerTelemetryData"] = telemetry
            properties["ExternalConnected"] = plugged
            properties["UpdateTime"] = updated
            return PowerSensor.decode(properties, now: now)
        }

        guard let charging = decode() else { fatalError("Missing AC reading") }
        precondition(charging.inputMW == 64_750 && charging.usageMW == 12_250)
        precondition(charging.plugged && charging.batteryMW == 52_500)
        precondition(charging.date == now.addingTimeInterval(-53))
        precondition(decode()?.date == charging.date)
        let wrapped = NSNumber(value: UInt64(bitPattern: -12_250))
        let discharging = decode(input: 0, battery: wrapped, plugged: false)
        precondition(discharging?.batteryMW == -12_250 && discharging?.plugged == false)
        let supplemental = decode(input: 5_000, battery: -7_250)
        precondition(supplemental?.batteryMW == -7_250 && supplemental?.plugged == true)
        precondition(decode(input: 12_250, battery: 0)?.batteryMW == 0)
        precondition(decode(input: 0, battery: -12_250)?.inputMW == 0)

        precondition(PowerSensor.decode([:], now: now) == nil)
        precondition(decode(input: nil) == nil)
        precondition(decode(usage: nil) == nil)
        precondition(decode(battery: nil) == nil)
        precondition(decode(plugged: nil) == nil)
        precondition(decode(updated: nil) == nil)
        precondition(decode(updated: 0) == nil)
        precondition(decode(updated: 1_800_000_001) == nil)
        precondition(decode(plugged: "Yes") == nil)
        precondition(decode(input: true) == nil)
        precondition(decode(usage: 12_250.5) == nil)
        precondition(decode(battery: "52500") == nil)
        precondition(decode(input: -1) == nil)
        precondition(decode(usage: 0) == nil)
        precondition(decode(battery: Int.min) == nil)
        precondition(decode(plugged: false) == nil)
        precondition(decode(input: 0, plugged: false) == nil)
        print("Sensor fixtures passed")

        if CommandLine.arguments.contains("--live") {
            let sensor = PowerSensor()
            guard let sample = sensor.read() else { fatalError("No AppleSmartBattery measurement") }
            print("Live sample", sample)
            for _ in 0..<20 { _ = sensor.read() }
            precondition(sensor.fullReadCount + sensor.cacheHitCount == 21)
            precondition(sensor.cacheHitCount > 0)
            print("Live probe: \(sensor.fullReadCount) full reads, \(sensor.cacheHitCount) cache hits")
        }
    }
}
