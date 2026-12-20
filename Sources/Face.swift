import SwiftUI
import WidgetKit

struct WattcherBackground: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        LinearGradient(colors: scheme == .dark
                       ? [Color(red: 0.15, green: 0.17, blue: 0.19), Color(white: 0.095)]
                       : [Color(white: 1), Color(red: 0.94, green: 0.96, blue: 0.97)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Renders the same reading as stacked rows or side-by-side columns.
/// Symbols and text preserve the battery state when macOS overrides the colors.
struct PowerFace: View {
    let frame: PowerFrame
    let family: WidgetFamily
    private var wide: Bool { family == .systemMedium }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode

    private var title: String { frame.reading?.status.rawValue ?? "UNAVAILABLE" }
    // The battery can supply the difference when the Mac draws more than the adapter provides.
    private var isSupplementing: Bool {
        frame.reading?.plugged == true && frame.reading?.status == .draining
    }
    private var symbol: String {
        switch frame.reading?.status {
        case .charging: "bolt.fill"
        case .draining: "arrow.down.circle.fill"
        case .idle: "pause.circle.fill"
        case nil: "exclamationmark.circle"
        }
    }
    private var inputColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark ? .green : Color(red: 0.00, green: 0.45, blue: 0.24)
    }

    private var usageColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark
            ? Color(red: 1.00, green: 0.40, blue: 0.40)
            : Color(red: 0.76, green: 0.12, blue: 0.16)
    }

    private var ink: Color {
        guard mode == .fullColor else { return .primary }
        switch frame.reading?.status {
        case .charging: return inputColor
        case .draining: return usageColor
        default: return .primary.opacity(0.68)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                status
                if wide {
                    Spacer(minLength: 0)
                    age
                }
            }
            if wide {
                Divider().padding(.vertical, 12)
                HStack(spacing: 0) {
                    watts("Input", frame.reading?.inputW, icon: "powerplug.fill", color: inputColor, dimZero: true)
                    Divider().padding(.vertical, 5)
                    watts("Usage", frame.reading?.usageW, icon: "laptopcomputer", color: usageColor)
                }
                .frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 4)
                Divider()
                Spacer(minLength: 3)
                watts("Input", frame.reading?.inputW, icon: "powerplug.fill", color: inputColor, dimZero: true)
                Spacer(minLength: 3)
                watts("Usage", frame.reading?.usageW, icon: "laptopcomputer", color: usageColor)
                if frame.showAge {
                    Spacer(minLength: 2)
                    age
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.68)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var status: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(title).tracking(0.35)
            if isSupplementing {
                if !wide { Spacer(minLength: 0) }
                Image(systemName: "powerplug.fill")
            }
        }
        .font(.system(size: wide ? 16 : 14, weight: .bold, design: .rounded))
        .foregroundStyle(ink)
        .widgetAccentable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isSupplementing ? "Draining while plugged in" : title.capitalized)
    }

    @ViewBuilder private var age: some View {
        if frame.showAge, let date = frame.reading?.date {
            HStack(spacing: 3) {
                Image(systemName: "clock")
                Text(date, style: .relative)
            }
            .font(.system(size: wide ? 12 : 11, weight: .medium))
            .foregroundStyle(.primary.opacity(0.68))
            .accessibilityLabel(Text("Reading age \(date, style: .relative)"))
        }
    }

    private func watts(_ name: String, _ amount: Int?, icon: String, color: Color, dimZero: Bool = false) -> some View {
        let label = HStack(spacing: wide ? 6 : 4) {
            Image(systemName: icon)
                .font(.system(size: wide ? 14 : 12, weight: .semibold))
                .frame(width: wide ? 18 : 15)
                .foregroundStyle(amount == nil ? Color.primary.opacity(0.68) : color)
            Text(name)
                .font(.system(size: wide ? 15 : 14, weight: .medium))
                .foregroundStyle(.primary.opacity(0.68))
        }
        let valueColor: Color = dimZero && amount == 0 ? .primary.opacity(0.68) : color
        let value = HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(amount.map(String.init) ?? "-")
                .font(.system(size: wide ? 36 : 23, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(" W")
                .font(.system(size: wide ? 20 : 14, weight: .medium, design: .rounded))
        }
        .foregroundStyle(amount == nil ? Color.primary : valueColor)
        return Group {
            if wide {
                VStack(spacing: 3) {
                    label
                    value
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(alignment: .center, spacing: 0) {
                    label
                    Spacer(minLength: 5)
                    value
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(amount.map { "\($0) watts" } ?? "Unavailable")
    }
}
