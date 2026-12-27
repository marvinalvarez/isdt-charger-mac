import AppKit

// Draws the app icon into the .iconset folder given as the first argument.
let out = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = CGFloat(pixels) / 1024
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ color: NSColor) {
        color.setFill()
        NSBezierPath(roundedRect: NSRect(x: x * k, y: y * k, width: w * k, height: h * k), xRadius: r * k, yRadius: r * k).fill()
    }
    box(100, 100, 824, 824, 185, NSColor(red: 0.11, green: 0.13, blue: 0.17, alpha: 1))
    for (n, level) in [0.45, 1.0, 0.7].enumerated() {
        let x = CGFloat(232 + n * 208)
        box(x + 42, 738, 60, 46, 12, .lightGray)
        box(x, 240, 144, 500, 34, NSColor(white: 0.3, alpha: 1))
        box(x + 14, 254, 116, 472 * level, 22, level > 0.6 ? .systemGreen : .systemOrange)
    }
    NSGraphicsContext.current?.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
