import AppKit
import SwiftUI
import WidgetKit

@main @MainActor
struct Render {
    static func main() throws {
        let now = Date()
        let examples: [(Reading?, Bool)] = [
            (Reading(date: now, inputW: 65, usageW: 24, status: .charging, plugged: true), false),
            (Reading(date: now, inputW: 0, usageW: 18, status: .draining, plugged: false), false),
            (Reading(date: now, inputW: 12, usageW: 12, status: .idle, plugged: true), false),
            (Reading(date: now, inputW: 96, usageW: 113, status: .draining, plugged: true), false),
            (
                Reading(date: now.addingTimeInterval(-120), inputW: 118, usageW: 103, status: .charging, plugged: true),
                true
            ),
            (nil, false),
        ]
        let size = CGFloat(Double(CommandLine.arguments.dropFirst(2).first ?? "") ?? 155)
        let view = VStack(spacing: 12) {
            ForEach([ColorScheme.dark, .light], id: \.self) { scheme in
                ForEach([WidgetFamily.systemSmall, .systemMedium], id: \.self) { family in
                    let columns = family == .systemSmall ? 6 : 3
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(0..<(examples.count / columns), id: \.self) { row in
                            GridRow {
                                ForEach(0..<columns, id: \.self) { column in
                                    let pair = examples[row * columns + column]
                                    let frame = PowerFrame(date: now, reading: pair.0, showAge: pair.1)
                                    PowerFace(frame: frame, family: family)
                                        .padding(16)
                                        .frame(width: family == .systemSmall ? size : size * 2 + 12, height: size)
                                        .background(WattcherBackground())
                                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                                        .environment(\.colorScheme, scheme)
                                }
                            }
                        }
                    }
                }
            }
        }.padding(12)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
    }
}
