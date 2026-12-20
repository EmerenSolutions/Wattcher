import AppKit
import ServiceManagement
import WidgetKit
import os

/// The windowless login app owns the sensor and publishes snapshots for WidgetKit.
@main @MainActor
final class WattcherApp: NSObject, NSApplicationDelegate {
    private let sensor = PowerSensor()
    private var sampler = Sampler()
    private var publication = Publication()
    private let configurationTimer = DispatchSource.makeTimerSource(queue: .main)
    private var queryID = 0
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

    private static func report() {
        switch SMAppService.mainApp.status {
        case .enabled: print("Login enabled")
        case .requiresApproval: print("Login requires approval")
        case .notRegistered: print("Login unregistered")
        default: print("Login item unavailable")
        }
        if let value = SnapshotStore.shared()?.read() {
            let samples = value.sampleCount.map { ", samples \($0)" } ?? ""
            print(
                "Source age \(Int(-value.date.timeIntervalSinceNow))s, \(value.status.rawValue), input \(value.inputW) W, usage \(value.usageW) W\(samples)"
            )
        } else {
            print("No shared reading")
        }
        WidgetCenter.shared.getCurrentConfigurations { result in
            switch result {
            case .success(let widgets):
                print("Placed Wattcher widgets: \(widgets.filter { $0.kind == Wattcher.kind }.count)")
            case .failure(let error): print("Widget query failed: \(error)")
            }
            exit(0)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            print("Widget query timed out"); exit(1)
        }
        RunLoop.main.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = SMAppService.mainApp.status
        if status == .notRegistered || status == .notFound {
            do { try SMAppService.mainApp.register() } catch {
                logger.error("Login registration failed: \(error.localizedDescription, privacy: .public)")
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

    /// Only the latest WidgetKit query can change sampling. At launch, a timeout
    /// allows sampling until WidgetKit can confirm whether a widget is present.
    private func checkPlacement() {
        guard !monitor.asleep else { return }
        // A late reply must not undo a newer placement decision or restart sampling after sleep.
        queryID += 1
        let request = queryID
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            let placed = try? result.get().contains { $0.kind == Wattcher.kind }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queryID == request, !self.monitor.asleep else { return }
                let initial = self.monitor.placed == nil
                self.monitor.update(placement: placed)
                if initial && placed == false && self.store == nil {
                    self.clearSnapshot()
                }
            }
        }
        // If WidgetKit is unavailable at login, avoid waiting forever.
        if monitor.placed == nil && !monitor.active {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.queryID == request, self.monitor.placed == nil else { return }
                self.monitor.update(placement: nil)
            }
        }
    }

    @objc private func sleeping() {
        queryID += 1
        sampler.sleep()
        monitor.sleep()
    }

    @objc private func waking() {
        sampler.wake(at: Date())
        monitor.wake()
        checkPlacement()
    }

    private func clearSnapshot() {
        store = store ?? SnapshotStore.shared()
        do { try store?.write(nil) } catch {
            logger.error("Could not clear previous reading: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func pauseSampling() {
        sensor.invalidate()
        if sampler.asleep {
            publish(nil, now: Date())
        } else {
            // Removing a widget should never request another timeline.
            sampler = Sampler()
            clearSnapshot()
        }
        publication.finishPause(asleep: sampler.asleep)
    }

    private func poll(_ trigger: PowerMonitor.Trigger) {
        guard !sampler.asleep else { return }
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
            if !writeFailed { logger.error("Snapshot write failed: \(error.localizedDescription, privacy: .public)") }
            writeFailed = true
        }
    }
}
