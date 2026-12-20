import AppKit
import PDFKit
import SwiftUI
import WidgetKit

private struct RenderFailure: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}

/// Read the text SwiftUI actually drew, including the units and placeholders.
/// Use the same layout in memory for PDF text extraction and the preview bitmap.
@MainActor
private struct Tile {
    let page: PDFPage
    let image: CGImage
    let width: CGFloat
    let height: CGFloat
    let marks: [Mark]

    enum Ink { case neutral, green, red }
    struct Mark {
        let point: CGPoint
        let ink: Ink
    }

    init(frame: PowerFrame, family: WidgetFamily, scheme: ColorScheme, size: CGFloat) throws {
        let width = family == .systemSmall ? size : size * 2 + 12
        self.width = width
        self.height = size
        let view = PowerFace(frame: frame, family: family)
            .padding(16).frame(width: width, height: size)
            .background(WattcherBackground())
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "en_US"))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let data = NSMutableData()
        renderer.render { dimensions, draw in
            var box = CGRect(origin: .zero, size: dimensions)
            guard let consumer = CGDataConsumer(data: data),
                let pdf = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return }
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
        }
        guard let page = PDFDocument(data: data as Data)?.page(at: 0), let image = renderer.cgImage,
            image.width == Int(2 * width), image.height == Int(2 * size)
        else { throw RenderFailure("Could not render the requested dimensions") }
        self.image = image
        self.page = page
        marks = try Self.foreground(image, scheme: scheme)
    }

    /// Ignore dividers, gradients and antialiasing. A generous clear border catches
    /// overflow into the 16-point widget padding without pinning glyph metrics.
    private static func foreground(_ image: CGImage, scheme: ColorScheme) throws -> [Mark] {
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let bitmap = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: info),
            let bytes = bitmap.data?.assumingMemoryBound(to: UInt8.self)
        else { throw RenderFailure("Could not inspect bitmap") }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var result: [Mark] = []
        for y in 0..<image.height {
            for x in 0..<image.width {
                let p = bytes + y * bitmap.bytesPerRow + x * 4
                let r = Int(p[0]), g = Int(p[1])
                guard p[3] > 200, scheme == .dark ? max(r, g) > 135 : min(r, g) < 145 else { continue }
                guard min(x, y, image.width - x, image.height - y) >= 20 else {
                    throw RenderFailure("Content reaches the outer 10 points")
                }
                let ink: Ink = r - g > 35 ? .red : (g - r > 35 ? .green : .neutral)
                result.append(Mark(point: CGPoint(x: CGFloat(x) / 2, y: CGFloat(image.height - y) / 2), ink: ink))
            }
        }
        return result
    }

    private func text(_ rect: CGRect) -> String {
        page.selection(for: rect)?.string?.filter { !$0.isWhitespace } ?? ""
    }

    /// At 2x, forty contrasting pixels require just ten square points of ink.
    private func visible(_ ink: Ink, in rect: CGRect) -> Bool {
        marks.lazy.filter { $0.ink == ink && rect.contains($0.point) }.prefix(40).count == 40
    }

    private func require(_ ink: Ink, in rect: CGRect, _ field: String) throws {
        guard visible(ink, in: rect) else {
            throw RenderFailure("Missing or low-contrast \(field) (\(ink))")
        }
    }

    func verify(_ frame: PowerFrame, title: String, wide: Bool) throws {
        let reading = frame.reading
        let headerWidth = wide ? width * 0.56 : width
        let header = CGRect(x: 0, y: height - 43, width: headerWidth, height: 43)
        guard text(header) == title, let bounds = page.selection(for: header)?.bounds(for: page) else {
            throw RenderFailure("Expected \(title), got \(text(header))")
        }
        let status: Ink = reading?.status == .charging ? .green : (reading?.status == .draining ? .red : .neutral)
        // Find the symbols beside the measured title, regardless of the system font.
        try require(status, in: header.intersection(bounds), "status")
        try require(status, in: header.divided(atDistance: bounds.minX - 2, from: .minXEdge).slice, "status symbol")
        if reading?.status == .draining {
            let plug = header.divided(atDistance: bounds.maxX + 2, from: .minXEdge).remainder
            guard visible(.red, in: plug) == reading?.plugged else { throw RenderFailure("Incorrect plug indicator") }
        }

        // Separate the two meters by row in small widgets and by column in medium ones.
        let split = height * (frame.showAge ? 0.55 : 0.65)
        let end = height * (frame.showAge ? 0.77 : 1)
        let input =
            wide
            ? CGRect(x: 0, y: 0, width: width / 2, height: height - 43)
            : CGRect(x: 0, y: height - split, width: width, height: split - 43)
        let usage =
            wide
            ? CGRect(x: width / 2, y: 0, width: width / 2, height: height - 43)
            : CGRect(x: 0, y: height - end, width: width, height: end - split)
        for (name, watts, area) in [("Input", reading?.inputW, input), ("Usage", reading?.usageW, usage)] {
            let expected = name + (watts.map(String.init) ?? "-") + "W"
            guard text(area) == expected, let bounds = page.selection(for: area)?.bounds(for: page) else {
                throw RenderFailure("Expected \(expected), got \(text(area))")
            }
            // Clipping can leave the PDF string intact but obscure its final glyph.
            guard marks.contains(where: { area.contains($0.point) && $0.point.x > bounds.maxX - 6 }) else {
                throw RenderFailure("Clipped \(name) text")
            }
            let (label, value) =
                wide
                ? area.divided(atDistance: area.height - height * 0.4, from: .maxYEdge)
                : area.divided(atDistance: width / 2, from: .minXEdge)
            let accent: Ink = watts == nil ? .neutral : (name == "Input" ? .green : .red)
            try require(.neutral, in: label, "\(name) label")
            try require(accent, in: label, "\(name) symbol")
            try require(name == "Input" && watts == 0 ? .neutral : accent, in: value, "\(name) watts")
        }
        let age =
            wide
            ? CGRect(x: headerWidth, y: height - 43, width: width - headerWidth, height: 43)
            : CGRect(x: 0, y: 0, width: width, height: height - end)
        let ageText = text(age)
        if frame.showAge {
            guard ageText.contains(where: \.isNumber), !ageText.contains("…") else {
                throw RenderFailure("Missing or truncated reading age")
            }
            try require(.neutral, in: age, "reading age")
        } else if !ageText.isEmpty {
            throw RenderFailure("Unexpected reading age")
        }
    }
}

@main @MainActor
struct Render {
    static func main() {
        do { try preview() } catch { print("Render test failed: \(error)"); exit(1) }
    }

    static func preview() throws {
        let now = Date()
        let examples: [(Reading?, String, Bool)] = [
            (Reading(date: now, inputW: 65, usageW: 24, status: .charging, plugged: true), "CHARGING", false),
            (Reading(date: now, inputW: 0, usageW: 18, status: .draining, plugged: false), "DRAINING", false),
            (Reading(date: now, inputW: 12, usageW: 12, status: .idle, plugged: true), "IDLE", false),
            (Reading(date: now, inputW: 96, usageW: 113, status: .draining, plugged: true), "DRAINING", false),
            (
                Reading(date: now.addingTimeInterval(-120), inputW: 118, usageW: 103, status: .charging, plugged: true),
                "CHARGING", true
            ),
            (nil, "UNAVAILABLE", false),
        ]
        let size = CGFloat(Double(CommandLine.arguments.dropFirst(2).first ?? "") ?? 155)
        let families = [WidgetFamily.systemSmall, .systemMedium]
        let sections = try [ColorScheme.dark, .light].flatMap { scheme in
            try families.map { family in
                try examples.map { reading, title, age in
                    let frame = PowerFrame(date: now, reading: reading, showAge: age)
                    do {
                        let tile = try Tile(frame: frame, family: family, scheme: scheme, size: size)
                        try tile.verify(frame, title: title, wide: family == .systemMedium)
                        return tile.image
                    } catch {
                        throw RenderFailure("\(Int(size)) \(scheme) \(family) \(title) age=\(age): \(error)")
                    }
                }
            }
        }
        let view = VStack(spacing: 12) {
            ForEach(sections.indices, id: \.self) { i in
                let columns = families[i % 2] == .systemSmall ? 6 : 3
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    ForEach(0..<(examples.count / columns), id: \.self) { row in
                        GridRow {
                            ForEach(0..<columns, id: \.self) { column in
                                Image(decorative: sections[i][row * columns + column], scale: 2)
                            }
                        }
                    }
                }
            }
        }.padding(12)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let sheet = renderer.cgImage,
            let png = NSBitmapImageRep(cgImage: sheet).representation(using: .png, properties: [:])
        else { throw RenderFailure("Failed to encode preview") }
        try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        print("Checked \(sections.count * examples.count) widget faces at \(Int(size)) points")
    }
}
