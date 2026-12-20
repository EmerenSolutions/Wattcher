import AppKit
import ServiceManagement
import WidgetKit
import os

#if !STATUS_TESTS
    @main
#endif
/// The windowless login app owns the sensor and publishes snapshots for WidgetKit.
@MainActor
final class WattcherApp: NSObject, NSApplicationDelegate {
    private let sensor = PowerSensor()
    private var sampler = Sampler()
    private var publication = Publication()
    private var removal = SnapshotClear()
    private let configurationTimer = DispatchSource.makeTimerSource(queue: .main)
    private var lastHint: TimeInterval = -.infinity
    private lazy var monitor = PowerMonitor(
        read: { [weak self] trigger in self?.poll(trigger) },
        stop: { [weak self] in self?.pauseSampling() }
    )
    private let logger = Logger(subsystem: "io.emeren.wattcher", category: "sampler")
    private var store: SnapshotStore?
    private var writeFailed = false

    static func main() {
        if CommandLine.arguments.contains("--status") {
            report()
            return
        }
        let application = NSApplication.shared
        let delegate = WattcherApp()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    /// Both paths finish on the main queue. The first reply or timeout prints
    /// exactly one report and exits without starting the app or registering login.
    private static func report() {
        WidgetCenter.shared.getCurrentConfigurations { result in
            let count = try? result.get().filter { $0.kind == Wattcher.kind }.count
            DispatchQueue.main.async { finishReport(count.map(StatusReport.Placement.count) ?? .failed) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finishReport(.timedOut) }
        RunLoop.main.run()
    }

    private static func finishReport(_ placement: StatusReport.Placement) -> Never {
        let now = Date()
        let status = StatusReport(login: SMAppService.mainApp.status, store: .shared(), placement: placement, now: now)
        do {
            print(try CommandLine.arguments.contains("--json") ? status.json() : status.text(at: now))
            exit(status.exitCode)
        } catch {
            FileHandle.standardError.write(Data("Could not encode status.\n".utf8))
            exit(1)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = SMAppService.mainApp.status
        if status == .notRegistered || status == .notFound {
            do { try SMAppService.mainApp.register() } catch {
                logger.error("Login registration failed: \(error.localizedDescription, privacy: .private)")
            }
        }
        let events = NSWorkspace.shared.notificationCenter
        events.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        events.addObserver(self, selector: #selector(waking), name: NSWorkspace.didWakeNotification, object: nil)
        // A newly placed widget can ask us to recheck immediately. This hint
        // never enables the sensor itself. WidgetKit remains authoritative.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    guard let app = NSApplication.shared.delegate as? WattcherApp,
                        !app.monitor.active, !app.monitor.asleep
                    else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    guard now - app.lastHint >= 2 else { return }
                    app.lastHint = now
                    app.checkPlacement()
                }
            }, Wattcher.placementHint as CFString, nil, .deliverImmediately)
        // WidgetKit has no placement-change callback. Keep checking for additions
        // and removals even while sensor monitoring is paused.
        configurationTimer.setEventHandler { [weak self] in self?.checkPlacement() }
        configurationTimer.schedule(deadline: .now(), repeating: .seconds(30), leeway: .seconds(2))
        configurationTimer.resume()
    }

    /// Keep checking while sampling is paused so the first successful placement
    /// after a WidgetKit outage can resume monitoring immediately.
    private func checkPlacement() {
        guard !monitor.asleep else { return }
        let request = monitor.beginQuery()
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            let placed = try? result.get().contains { $0.kind == Wattcher.kind }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // A transition from active to paused already clears the snapshot.
                // Only an accepted absence can retry that write or clear on launch.
                let wasActive = self.monitor.active
                let accepted = self.monitor.resolve(request, placement: placed)
                if accepted && placed == false && !wasActive { self.clearSnapshot() }
            }
        }
    }

    @objc private func sleeping() {
        sampler.sleep()
        monitor.sleep()
    }

    @objc private func waking() {
        sampler.wake(at: Date())
        monitor.wake()
        checkPlacement()
    }

    private func clearSnapshot() {
        do {
            try removal.attempt {
                store = store ?? SnapshotStore.shared()
                guard let store else { throw CocoaError(.fileWriteNoPermission) }
                try store.write(nil)
            }
        } catch {
            logger.error("Could not clear the previous reading in the shared App Group")
        }
    }

    private func pauseSampling() {
        sensor.invalidate()
        if sampler.asleep {
            publish(nil, now: Date())
        } else {
            // Removal and extended placement failures both pause without requesting a timeline.
            sampler.resetWindow()
            clearSnapshot()
        }
        publication.finishPause(asleep: sampler.asleep)
    }

    private func poll(_ trigger: PowerMonitor.Trigger) {
        guard !sampler.asleep else { return }
        if trigger == .start { removal = SnapshotClear() }
        let previousCount = sensor.fullReadCount
        let sample = sensor.read()
        let now = Date()
        if sensor.fullReadCount != previousCount, sample != nil {
            logger.info(
                "New snapshot via \(trigger.rawValue, privacy: .public), full reads \(self.sensor.fullReadCount), cache hits \(self.sensor.cacheHitCount)"
            )
        }
        publish(sampler.accept(sample, at: now), now: now)
    }

    private func publish(_ value: Reading?, now: Date) {
        if store == nil { store = SnapshotStore.shared() }
        guard let store else {
            if !writeFailed { logger.error("Cannot access the shared App Group") }
            writeFailed = true
            return
        }
        do {
            if try publication.publish(value, now: now, save: store.write) {
                WidgetCenter.shared.reloadTimelines(ofKind: Wattcher.kind)
            }
            writeFailed = false
        } catch {
            if !writeFailed { logger.error("Snapshot write failed: \(error.localizedDescription, privacy: .private)") }
            writeFailed = true
        }
    }
}

/// Diagnostic failures leave other fields available. Absent optionals are
/// omitted from JSON. A count of zero means WidgetKit confirmed no placement.
struct StatusReport: Encodable {
    enum Placement { case count(Int), failed, timedOut }
    enum Login: String, Encodable { case enabled, requiresApproval, unregistered, unavailable }
    enum Issue: String, Encodable {
        case loginUnavailable, widgetQueryFailed, widgetQueryTimedOut
        case storeUnavailable, readingUnavailable, invalidReading, expiredReading
    }

    let schemaVersion = 1
    let login: Login
    private(set) var placedWidgets: Int?
    private(set) var reading: Reading?
    private(set) var errors: [Issue] = []
    var exitCode: Int32 { errors.isEmpty ? 0 : 1 }

    init(login status: SMAppService.Status, store: SnapshotStore?, placement: Placement, now: Date) {
        switch status {
        case .enabled: login = .enabled
        case .requiresApproval: login = .requiresApproval
        case .notRegistered: login = .unregistered
        default:
            login = .unavailable
            errors.append(.loginUnavailable)
        }
        switch placement {
        case .count(let count): placedWidgets = count
        case .failed: errors.append(.widgetQueryFailed)
        case .timedOut: errors.append(.widgetQueryTimedOut)
        }

        // A cleared snapshot is normal after removal. Diagnose corrupt data
        // separately without printing paths, service errors or raw contents.
        guard let store else {
            errors.append(.storeUnavailable)
            return
        }
        do {
            let data = try Data(contentsOf: store.url)
            guard let value = try JSONDecoder().decode(Reading?.self, from: data) else {
                if placedWidgets != 0 { errors.append(.readingUnavailable) }
                return
            }
            guard value.isValidSnapshot, value.date <= now else {
                errors.append(.invalidReading)
                return
            }
            guard Freshness.isValid(value, at: now) else {
                errors.append(.expiredReading)
                return
            }
            reading = value
        } catch is DecodingError {
            errors.append(.invalidReading)
        } catch {
            errors.append(.readingUnavailable)
        }
    }

    /// The source date is the registry's Unix second, independent of how long
    /// the WidgetKit query took. Older snapshots can lack a sample count.
    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try String(decoding: encoder.encode(self), as: UTF8.self)
    }

    func text(at now: Date) -> String {
        var lines: [String] = []
        switch login {
        case .enabled: lines.append("Login enabled")
        case .requiresApproval: lines.append("Login requires approval")
        case .unregistered: lines.append("Login unregistered")
        case .unavailable: lines.append("Login item unavailable")
        }
        if let reading {
            let samples = reading.sampleCount.map { ", samples \($0)" } ?? ""
            let age = Int(now.timeIntervalSince(reading.date))
            lines.append(
                "Source age \(age)s, \(reading.status.rawValue), input \(reading.inputW) W, usage \(reading.usageW) W\(samples)"
            )
        } else if errors.contains(.invalidReading) {
            lines.append("No shared reading (invalid snapshot)")
        } else if errors.contains(.expiredReading) {
            lines.append("No shared reading (expired snapshot)")
        } else if errors.contains(.storeUnavailable) {
            lines.append("No shared reading (storage unavailable)")
        } else {
            lines.append("No shared reading")
        }
        if let placedWidgets {
            lines.append("Placed Wattcher widgets: \(placedWidgets)")
        } else {
            lines.append(errors.contains(.widgetQueryTimedOut) ? "Widget query timed out" : "Widget query failed")
        }
        return lines.joined(separator: "\n")
    }
}
