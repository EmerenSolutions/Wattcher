import AppKit
import SwiftUI
import WidgetKit

// A standalone, sandboxed reader with the extension's App Group entitlement.
// Export the actual view to stdout without passing sensor data in arguments.
@main @MainActor
struct LiveRender {
    static func main() throws {
        let current = PowerFrame.schedule(SnapshotStore.shared()?.read(), now: Date())[0]
        let view = VStack(spacing: 12) {
            ForEach([ColorScheme.dark, .light], id: \.self) { scheme in
                HStack(spacing: 12) {
                    ForEach([WidgetFamily.systemSmall, .systemMedium], id: \.self) { family in
                        PowerFace(frame: current, family: family)
                            .padding(16).frame(width: family == .systemSmall ? 164 : 344, height: 164)
                            .background(WattcherBackground())
                            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                }
                .environment(\.colorScheme, scheme)
            }
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        FileHandle.standardOutput.write(png)
    }
}
