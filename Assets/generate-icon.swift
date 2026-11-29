import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 3 || CommandLine.arguments.count == 4 else {
    fputs("Usage: generate-icon <input-artwork.png> <output.icns> [preview.png]\n", stderr)
    exit(1)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputICNS = URL(fileURLWithPath: CommandLine.arguments[2])
let previewPNG = CommandLine.arguments.count == 4 ? URL(fileURLWithPath: CommandLine.arguments[3]) : nil

guard let nsImage = NSImage(contentsOf: inputURL),
      let sourceCG = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source artwork: \(inputURL.path)\n", stderr)
    exit(1)
}

/// True macOS continuous-curvature squircle (Apple superellipse approximation).
func makeAppleSquirclePath(in rect: CGRect) -> CGPath {
    let path = CGMutablePath()
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    let w = rect.width
    let h = rect.height

    // Classic Apple continuous icon corner geometry (approx. n=5 superellipse)
    let r = min(w, h) * 0.225
    let c = r * 1.28195 // Continuous tangent extension
    let k = r * 0.448   // Cubic handle factor

    // Start at top-left straight edge start
    path.move(to: CGPoint(x: minX + c, y: maxY))
    // Top edge
    path.addLine(to: CGPoint(x: maxX - c, y: maxY))
    // Top-right continuous corner
    path.addCurve(
        to: CGPoint(x: maxX, y: maxY - c),
        control1: CGPoint(x: maxX - k, y: maxY),
        control2: CGPoint(x: maxX, y: maxY - k)
    )
    // Right edge
    path.addLine(to: CGPoint(x: maxX, y: minY + c))
    // Bottom-right continuous corner
    path.addCurve(
        to: CGPoint(x: maxX - c, y: minY),
        control1: CGPoint(x: maxX, y: minY + k),
        control2: CGPoint(x: maxX - k, y: minY)
    )
    // Bottom edge
    path.addLine(to: CGPoint(x: minX + c, y: minY))
    // Bottom-left continuous corner
    path.addCurve(
        to: CGPoint(x: minX, y: minY + c),
        control1: CGPoint(x: minX + k, y: minY),
        control2: CGPoint(x: minX, y: minY + k)
    )
    // Left edge
    path.addLine(to: CGPoint(x: minX, y: maxY - c))
    // Top-left continuous corner
    path.addCurve(
        to: CGPoint(x: minX + c, y: maxY),
        control1: CGPoint(x: minX, y: maxY - k),
        control2: CGPoint(x: minX + k, y: maxY)
    )
    path.closeSubpath()
    return path
}

func renderPNG(pixels: Int) -> Data {
    let cs = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: pixels * 4,
        space: cs,
        bitmapInfo: bitmapInfo
    ) else {
        fputs("Failed to create CGContext for \(pixels)px\n", stderr)
        exit(1)
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let scale = CGFloat(pixels) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // Standard Apple macOS app icon grid: 824x824 squircle inside 1024x1024 canvas
    let inset: CGFloat = 100
    let squircleRect = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let squircle = makeAppleSquirclePath(in: squircleRect)

    // Authentic soft macOS ambient drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: CGColor(gray: 0, alpha: 0.24))
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to continuous squircle and draw the studio master artwork with slight optical zoom
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    let zoom: CGFloat = 1.04
    let drawW = squircleRect.width * zoom
    let drawH = squircleRect.height * zoom
    let drawRect = CGRect(
        x: squircleRect.midX - drawW / 2,
        y: squircleRect.midY - drawH / 2,
        width: drawW,
        height: drawH
    )
    ctx.draw(sourceCG, in: drawRect)

    // Delicate inner specular glass rim
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.65))
    ctx.setLineWidth(6)
    ctx.strokePath()
    ctx.restoreGState()

    // Hairline subtle edge definition so light icon pops cleanly on light Finder backgrounds
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.08))
    ctx.setLineWidth(2.5)
    ctx.strokePath()
    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else {
        fputs("Failed to make CGImage for \(pixels)px\n", stderr)
        exit(1)
    }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode PNG for \(pixels)px\n", stderr)
        exit(1)
    }
    return png
}

func appendBigEndian(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

// Standard macOS ICNS PNG chunks covering 16..512 at 1x and 2x
let entries: [(String, Int)] = [
    ("icp4", 16),   // 16x16
    ("ic11", 32),   // 16x16@2x
    ("icp5", 32),   // 32x32
    ("ic12", 64),   // 32x32@2x
    ("ic07", 128),  // 128x128
    ("ic13", 256),  // 128x128@2x
    ("ic08", 256),  // 256x256
    ("ic14", 512),  // 256x256@2x
    ("ic09", 512),  // 512x512
    ("ic10", 1024), // 512x512@2x
]

var renderedCache: [Int: Data] = [:]
var body = Data()

for (tag, px) in entries {
    let png: Data
    if let cached = renderedCache[px] {
        png = cached
    } else {
        png = renderPNG(pixels: px)
        renderedCache[px] = png
    }
    body.append(contentsOf: tag.utf8)
    appendBigEndian(UInt32(8 + png.count), to: &body)
    body.append(png)
}

var icns = Data("icns".utf8)
appendBigEndian(UInt32(8 + body.count), to: &icns)
icns.append(body)

try FileManager.default.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: outputICNS)

if let previewURL = previewPNG, let png1024 = renderedCache[1024] {
    try png1024.write(to: previewURL)
}
