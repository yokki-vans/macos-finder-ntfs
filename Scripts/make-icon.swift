import AppKit

let directory = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

func render(_ pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = CGFloat(pixels) / 1024
    NSAffineTransform(transform: AffineTransform(scale: scale)).concat()

    let tile = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 190, yRadius: 190)
    NSGradient(starting: NSColor(srgbRed: 0.15, green: 0.46, blue: 0.91, alpha: 1),
               ending: NSColor(srgbRed: 0.05, green: 0.16, blue: 0.42, alpha: 1))!.draw(in: tile, angle: -55)

    let body = NSBezierPath()
    body.move(to: NSPoint(x: 285, y: 510))
    body.line(to: NSPoint(x: 350, y: 660))
    body.curve(to: NSPoint(x: 390, y: 689), controlPoint1: NSPoint(x: 357, y: 678), controlPoint2: NSPoint(x: 373, y: 689))
    body.line(to: NSPoint(x: 634, y: 689))
    body.curve(to: NSPoint(x: 674, y: 660), controlPoint1: NSPoint(x: 651, y: 689), controlPoint2: NSPoint(x: 667, y: 678))
    body.line(to: NSPoint(x: 739, y: 510))
    body.close()
    NSColor(srgbRed: 0.71, green: 0.84, blue: 0.98, alpha: 1).setFill()
    body.fill()

    let face = NSBezierPath(roundedRect: NSRect(x: 257, y: 344, width: 510, height: 205), xRadius: 54, yRadius: 54)
    NSColor(srgbRed: 0.96, green: 0.98, blue: 1, alpha: 1).setFill()
    face.fill()
    NSColor(srgbRed: 0.14, green: 0.43, blue: 0.83, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 647, y: 426, width: 49, height: 49)).fill()
    NSBezierPath(roundedRect: NSRect(x: 330, y: 432, width: 185, height: 30), xRadius: 15, yRadius: 15).fill()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try render(size).write(to: directory.appending(path: "icon_\(size)x\(size).png"))
    try render(size * 2).write(to: directory.appending(path: "icon_\(size)x\(size)@2x.png"))
}
