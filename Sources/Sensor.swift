import Foundation
import IOKit

/// Reads AppleSmartBattery through IOKit. Call from one queue because the
/// service handle and cached measurement are shared across reads.
final class PowerSensor {
    private var service: io_service_t = IO_OBJECT_NULL
    private var cached: PowerSample?
    private(set) var fullReadCount = 0
    private(set) var cacheHitCount = 0

    deinit { invalidate() }

    func invalidate() {
        cached = nil
        if service != IO_OBJECT_NULL {
            IOObjectRelease(service)
            service = IO_OBJECT_NULL
        }
    }

    func read() -> PowerSample? {
        if service == IO_OBJECT_NULL {
            service = IOServiceGetMatchingService(
                kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")
            )
            guard service != IO_OBJECT_NULL else { return nil }
        }

        return readSnapshot(
            now: Date(),
            property: { key in
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            },
            snapshot: {
                var result: Unmanaged<CFMutableDictionary>?
                guard
                    IORegistryEntryCreateCFProperties(service, &result, kCFAllocatorDefault, 0)
                        == KERN_SUCCESS, let result
                else { return nil }
                return result.takeRetainedValue() as NSDictionary
            })
    }

    /// Reuses a complete sample only when its timestamp and power source still match.
    /// A cache miss requires a full snapshot because the power source can change before UpdateTime.
    func readSnapshot(
        now: @autoclosure () -> Date, property: (String) -> Any?,
        snapshot: () -> NSDictionary?
    ) -> PowerSample? {
        if let cached, cached.date <= now(),
            let updated = Self.integer(property("UpdateTime")),
            cached.date.timeIntervalSince1970 == TimeInterval(updated),
            Self.connection(property("ExternalConnected")) == cached.plugged
        {
            cacheHitCount += 1
            return cached  // Preserve the hardware timestamp for stale-data checks.
        }

        fullReadCount += 1
        guard let properties = snapshot() else {
            invalidate()  // Reacquire on the next poll if the service disappeared.
            return nil
        }
        cached = Self.decode(properties, now: now())
        return cached
    }

    /// Returns nil for missing or inconsistent telemetry and future timestamps.
    /// The sampler checks the age of otherwise valid readings, including cache hits.
    static func decode(_ properties: NSDictionary, now: Date) -> PowerSample? {
        guard let telemetry = properties["PowerTelemetryData"] as? NSDictionary,
            let connected = connection(properties["ExternalConnected"]),
            let updated = integer(properties["UpdateTime"]), updated > 0,
            let input = integer(telemetry["SystemPowerIn"]),
            let usage = integer(telemetry["SystemLoad"]),
            let battery = integer(telemetry["BatteryPower"])
        else { return nil }

        // Reject sentinels, empty measurements and stale AC values after unplugging.
        // A 1 kW ceiling is deliberately well beyond MacBook operating power.
        let limit = 1_000_000
        guard (0...limit).contains(input), (1...limit).contains(usage),
            (-limit...limit).contains(battery),
            connected || (input == 0 && battery <= 0)
        else { return nil }

        // Polls can return the same hardware snapshot for tens of seconds.
        // Preserve its actual timestamp for both smoothing and stale-data handling.
        let date = Date(timeIntervalSince1970: TimeInterval(updated))
        guard date <= now else { return nil }
        return PowerSample(
            date: date, inputMW: input, usageMW: usage,
            batteryMW: battery, plugged: connected)
    }

    private static func connection(_ value: Any?) -> Bool? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return value.boolValue
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID(),
            !CFNumberIsFloatType(number)
        else { return nil }
        // The registry can expose a negative battery flow as its UInt64 bit pattern.
        return Int(Int64(bitPattern: number.uint64Value))
    }
}
