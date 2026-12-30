import AppKit

// Genera el iconset de la app: swift icon.swift <carpeta.iconset>
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        let u = CGFloat(px) / 100
        func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x * u, y: y * u, width: w * u, height: h * u),
                         xRadius: r * u, yRadius: r * u).fill()
        }
        box(8, 8, 84, 84, 19, NSColor(red: 0.09, green: 0.10, blue: 0.14, alpha: 1))
        box(20, 52, 28, 28, 5, .systemGreen)
        box(52, 52, 28, 28, 5, .systemBlue)
        box(20, 20, 28, 28, 5, .systemPurple)
        box(52, 20, 28, 28, 5, .systemOrange)
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    }
}
