// Draws the app icon. Usage: swift make_icon.swift OUTPUT.iconset
import Cocoa

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

/// Draws on a 1024-point canvas, scaled to `pixels`.
func icon(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(pixels) / 1024)
    scale.concat()

    // Rounded square with the margin macOS icons use.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGradient(starting: NSColor(red: 0.86, green: 0.22, blue: 0.20, alpha: 1),
               ending: NSColor(red: 0.55, green: 0.07, blue: 0.13, alpha: 1))!.draw(in: tile, angle: -90)

    let text = NSAttributedString(string: "中", attributes: [
        .font: NSFont(name: "PingFangSC-Semibold", size: 500) ?? .systemFont(ofSize: 500, weight: .semibold),
        .foregroundColor: NSColor.white,
    ])
    let size = text.size()
    text.draw(at: NSPoint(x: 512 - size.width / 2, y: 560 - size.height / 2))

    // Play button underneath.
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 462, y: 296))
    play.line(to: NSPoint(x: 462, y: 168))
    play.line(to: NSPoint(x: 590, y: 232))
    play.close()
    NSColor(red: 1, green: 0.80, blue: 0.30, alpha: 1).setFill()
    play.fill()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for points in [16, 32, 128, 256, 512] {
    try icon(points).write(to: folder.appendingPathComponent("icon_\(points)x\(points).png"))
    try icon(points * 2).write(to: folder.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
