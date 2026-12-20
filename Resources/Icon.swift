// Regenerate from this directory with: swift Icon.swift
import AppKit

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255,
            blue: Double(hex & 255) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
               colors: colors as CFArray, locations: nil)!
}

func icon(pixels: Int) -> Data {
    // Use the same geometry at each scale. Oversample the tiny icon variants.
    let dimension = max(256, pixels)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let c = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                      bytesPerRow: dimension * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = Double(dimension) / 1024
    c.translateBy(x: 0, y: Double(dimension))
    c.scaleBy(x: scale, y: -scale)
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
                            xRadius: 185, yRadius: 185).cgPath
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 20 * scale, color: color(0x000514, 0.3))
    c.setFillColor(color(0x091830))
    c.addPath(tile)
    c.fillPath()
    c.restoreGState()
    c.addPath(tile)
    c.clip()
    c.drawLinearGradient(gradient([color(0x156472), color(0x0B303F), color(0x071327)]),
                         start: CGPoint(x: 800, y: 100), end: CGPoint(x: 300, y: 920), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([color(0x21FFBA, 0.24), color(0x21FFBA, 0)]),
        startCenter: CGPoint(x: 755, y: 140), startRadius: 0,
        endCenter: CGPoint(x: 755, y: 140), endRadius: 540, options: [])
    c.saveGState()
    c.addPath(tile)
    c.setLineWidth(10)
    c.replacePathWithStrokedPath()
    c.clip()
    c.drawLinearGradient(gradient([color(0xE2FBFF, 0.48), color(0xE2FBFF, 0.06)]),
                         start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    c.restoreGState()

    // Two open arcs form an eye around the bolt.
    let eye = CGMutablePath()
    let trim: CGFloat = pixels <= 16 ? 45 : pixels <= 32 ? 26 : 0
    eye.move(to: CGPoint(x: 430 - trim, y: 335 + trim * 0.4))
    eye.addCurve(to: CGPoint(x: 215, y: 512), control1: CGPoint(x: 334, y: 362), control2: CGPoint(x: 259, y: 436))
    eye.addCurve(to: CGPoint(x: 365 - trim * 0.5, y: 659 - trim * 0.3), control1: CGPoint(x: 250, y: 573), control2: CGPoint(x: 300, y: 624))
    eye.move(to: CGPoint(x: 594 + trim, y: 689 - trim * 0.4))
    eye.addCurve(to: CGPoint(x: 809, y: 512), control1: CGPoint(x: 690, y: 662), control2: CGPoint(x: 765, y: 588))
    eye.addCurve(to: CGPoint(x: 659 + trim * 0.5, y: 365 + trim * 0.3), control1: CGPoint(x: 774, y: 451), control2: CGPoint(x: 724, y: 400))
    c.saveGState()
    c.addPath(eye)
    c.setLineWidth(pixels <= 32 ? 74 : 68)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.replacePathWithStrokedPath()
    c.clip()
    c.drawLinearGradient(gradient([color(0x98FFE2), color(0x45F6C8), color(0x16CFAC)]),
                         start: CGPoint(x: 620, y: 310), end: CGPoint(x: 400, y: 710), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()

    let bolt = CGMutablePath()
    bolt.move(to: CGPoint(x: 583, y: 232))
    bolt.addQuadCurve(to: CGPoint(x: 616, y: 249), control: CGPoint(x: 629, y: 190))
    bolt.addLine(to: CGPoint(x: 552, y: 463))
    bolt.addLine(to: CGPoint(x: 651, y: 463))
    bolt.addQuadCurve(to: CGPoint(x: 670, y: 506), control: CGPoint(x: 699, y: 463))
    bolt.addLine(to: CGPoint(x: 441, y: 792))
    bolt.addQuadCurve(to: CGPoint(x: 408, y: 775), control: CGPoint(x: 395, y: 834))
    bolt.addLine(to: CGPoint(x: 472, y: 561))
    bolt.addLine(to: CGPoint(x: 373, y: 561))
    bolt.addQuadCurve(to: CGPoint(x: 354, y: 518), control: CGPoint(x: 325, y: 561))
    bolt.closeSubpath()
    c.setShadow(offset: CGSize(width: 0, height: -5 * scale), blur: 16 * scale, color: color(0x000618, 0.28))
    c.addPath(bolt)
    c.setFillColor(color(0xFFFFFF))
    c.fillPath()

    var image = c.makeImage()!
    if dimension > pixels {
        let small = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                              bytesPerRow: pixels * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        image = small.makeImage()!
    }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = temporary.appendingPathComponent("Wattcher.iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: temporary) }
for size in [16, 32, 128, 256, 512] {
    for multiple in 1...2 {
        let suffix = multiple == 1 ? "" : "@2x"
        try icon(pixels: size * multiple).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", iconset.path, "-o", directory.appendingPathComponent("Wattcher.icns").path]
try tool.run()
tool.waitUntilExit()
if tool.terminationStatus != 0 { throw CocoaError(.fileWriteUnknown) }
