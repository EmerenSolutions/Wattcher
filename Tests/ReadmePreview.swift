import AppKit
import SwiftUI
import WidgetKit

/// The documentation preview uses fixed examples so it can be regenerated offline.
@main @MainActor
struct ReadmePreview {
    static func widget(_ family: WidgetFamily, input: Int, usage: Int) -> some View {
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let example = Reading(date: date, inputW: input, usageW: usage,
                              status: input > usage ? .charging : .draining, plugged: input > 0)
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return PowerFace(frame: PowerFrame(date: date, reading: example, showAge: false), family: family)
            .padding(16)
            .frame(width: family == .systemSmall ? 164 : 344, height: 164)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.13), lineWidth: 0.75))
    }

    static func main() throws {
        let content = VStack(spacing: 16) {
            HStack(spacing: 16) {
                widget(.systemSmall, input: 65, usage: 18)
                widget(.systemMedium, input: 30, usage: 42)
            }
            .environment(\.colorScheme, .dark)
            HStack(spacing: 16) {
                widget(.systemSmall, input: 0, usage: 12)
                widget(.systemMedium, input: 60, usage: 24)
            }
            .environment(\.colorScheme, .light)
        }
        .padding(12)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
        guard let surface = CGContext(data: nil, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        surface.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let pixels = surface.makeImage(),
              let png = NSBitmapImageRep(cgImage: pixels).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
    }
}
