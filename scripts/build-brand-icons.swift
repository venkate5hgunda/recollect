import AppKit
import Foundation

guard CommandLine.arguments.count == 4 else {
    fatalError("Usage: swift build-brand-icons.swift MASTER.png TEMPLATE.pdf OUTPUT.iconset")
}
let masterURL = URL(fileURLWithPath: CommandLine.arguments[1])
let glyphURL = URL(fileURLWithPath: CommandLine.arguments[2])
let output = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
guard let master = NSImage(contentsOf: masterURL), let glyph = NSImage(contentsOf: glyphURL) else {
    fatalError("Missing approved app-icon artwork or template glyph")
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let destination = output.appendingPathComponent(name)
        if pixels == 1024 {
            try Data(contentsOf: masterURL).write(to: destination)
            continue
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Cannot render app icon") }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let bounds = NSRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels))
        if points <= 32 {
            NSColor(srgbRed: 24 / 255, green: 26 / 255, blue: 30 / 255, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: CGFloat(pixels) * 0.065, dy: CGFloat(pixels) * 0.065),
                         xRadius: CGFloat(pixels) * 0.20, yRadius: CGFloat(pixels) * 0.20).fill()
            let mark = NSImage(size: bounds.size, flipped: false) { _ in
                glyph.draw(in: bounds.insetBy(dx: CGFloat(pixels) * 0.12, dy: CGFloat(pixels) * 0.12))
                NSColor(srgbRed: 199 / 255, green: 245 / 255, blue: 71 / 255, alpha: 1).setFill()
                bounds.fill(using: .sourceIn)
                return true
            }
            mark.draw(in: bounds)
        } else {
            master.draw(in: bounds)
        }
        context.flushGraphics()
        NSGraphicsContext.current = previous
        guard let bytes = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode app icon") }
        try bytes.write(to: destination)
    }
}
