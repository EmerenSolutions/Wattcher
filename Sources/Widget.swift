import SwiftUI
import WidgetKit
import os

extension PowerFrame: TimelineEntry {}

/// Turns the helper's last snapshot into a WidgetKit timeline, including
/// future entries for the age warning and expiration.
struct Provider: TimelineProvider {
    private let logger = Logger(subsystem: "io.emeren.wattcher", category: "widget")

    func placeholder(in context: Context) -> PowerFrame {
        let now = Date()
        return PowerFrame(
            date: now,
            reading: Reading(
                date: now, inputW: 65, usageW: 24,
                status: .charging, plugged: true), showAge: false)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (PowerFrame) -> Void) {
        let value = SnapshotStore.shared()?.read()
        let current = PowerFrame.schedule(value, now: Date())[0]
        completion(context.isPreview && current.reading == nil ? placeholder(in: context) : current)
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<PowerFrame>) -> Void) {
        let value = SnapshotStore.shared()?.read()
        let now = Date()
        let entries = PowerFrame.schedule(value, now: now)
        let current = entries[0].reading
        // A first placement can precede the helper's periodic placement check.
        // Browsing previews should leave the sensor paused.
        if !context.isPreview && current == nil {
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(Wattcher.placementHint as CFString), nil, nil, true)
        }
        // Only a reading inside the freshness window has a bounded age.
        let age = current.map { Int(now.timeIntervalSince($0.date)) } ?? -1
        logger.info("Timeline requested, source age in seconds: \(age, privacy: .public)")
        // Retry sooner when data is missing. WidgetKit schedules the actual
        // reload and may defer even an explicit request from the helper.
        let retry = now.addingTimeInterval(current == nil ? 60 : 180)
        completion(Timeline(entries: entries, policy: .after(retry)))
    }
}

private struct WidgetContent: View {
    @Environment(\.widgetFamily) private var family
    let entry: PowerFrame

    var body: some View {
        PowerFace(frame: entry, family: family)
            .containerBackground(for: .widget) { WattcherBackground() }
    }
}

@main
struct WattcherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Wattcher.kind, provider: Provider()) { entry in
            WidgetContent(entry: entry)
        }
        .configurationDisplayName("Wattcher")
        .description("See battery direction, incoming power and your Mac’s power usage.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
