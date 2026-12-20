import Foundation
import ServiceManagement

/// Exercise the same encoder and exit decisions as the CLI using only a temporary snapshot.
@main
struct StatusTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SnapshotStore(url: directory.appendingPathComponent("test.json"))
        let now = Date(timeIntervalSince1970: 1_800_000_005)
        func report(_ placement: StatusReport.Placement = .count(1)) -> StatusReport {
            StatusReport(login: .enabled, store: store, placement: placement, now: now)
        }
        func object(_ report: StatusReport) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(report.json().utf8)) as! [String: Any]
        }

        let missing = report()
        precondition(missing.exitCode != 0 && missing.errors == [.readingUnavailable] && missing.placedWidgets == 1)
        try store.write(nil)
        precondition(report(.count(0)).exitCode == 0 && report().exitCode != 0)
        let empty = try object(report(.count(0)))
        precondition(empty["reading"] == nil && empty["placedWidgets"] as? Int == 0)
        let inaccessible = StatusReport(login: .notFound, store: nil, placement: .failed, now: now)
        precondition(inaccessible.errors == [.loginUnavailable, .widgetQueryFailed, .storeUnavailable])
        precondition(inaccessible.exitCode != 0)

        try Data("invalid".utf8).write(to: store.url)
        precondition(report().errors == [.invalidReading])
        func write(age: Double = 5, input: Int = 4, count: Int? = 1) throws {
            try store.write(
                Reading(
                    date: now.addingTimeInterval(-age), inputW: input, usageW: 5, status: .draining, plugged: true,
                    sampleCount: count))
        }
        try write(age: 300)
        precondition(report().errors == [.expiredReading] && report().reading == nil)
        try write(age: -1)
        precondition(report().errors == [.invalidReading])
        try write(input: -1)
        precondition(report().exitCode != 0)
        try write(count: 0)
        precondition(report().exitCode != 0)
        try write(count: nil)
        precondition(report().exitCode == 0 && report().reading?.sampleCount == nil)

        try write()
        let success = report()
        let human = """
            Login enabled
            Source age 5s, DRAINING, input 4 W, usage 5 W, samples 1
            Placed Wattcher widgets: 1
            """
        precondition(success.text(at: now) == human && success.exitCode == 0)
        let full = try object(success)
        precondition(full["schemaVersion"] as? Int == 1 && full["login"] as? String == "enabled")
        precondition(full["placedWidgets"] as? Int == 1 && full["errors"] as? [String] == [])
        let reading = full["reading"] as! [String: Any]
        precondition(reading["date"] as? Int == 1_800_000_000 && reading["sampleCount"] as? Int == 1)
        precondition(reading["inputW"] as? Int == 4 && reading["usageW"] as? Int == 5)
        precondition(reading["plugged"] as? Bool == true && reading["status"] as? String == "DRAINING")
        for (placement, issue) in [
            (StatusReport.Placement.failed, "widgetQueryFailed"), (.timedOut, "widgetQueryTimedOut"),
        ] {
            let partial = report(placement)
            let json = try object(partial)
            precondition(partial.exitCode != 0 && partial.reading == success.reading)
            precondition(json["placedWidgets"] == nil && json["errors"] as? [String] == [issue])
            precondition(partial.text(at: now).contains("Source age 5s"))
        }
        // Pass the actual wire bytes to the Python consumer in the offline suite.
        if let path = CommandLine.arguments.dropFirst().first {
            let fixtures = try [success, report(.failed), report(.timedOut), inaccessible].map { try $0.json() }
            try fixtures.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        print("Human and JSON status, errors and partial diagnostics passed")
    }
}
