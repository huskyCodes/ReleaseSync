// Draws the Mac app icon: the same blue-to-violet tile with two circling arrows as the Windows app (ReleaseSync/Assets/app.ico), as a drawing
// instead of a 256-pixel picture, so it is sharp at every size. The tile follows the Mac's icon grid (824 of 1024 points).
// Run from ReleaseSyncMac: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext
    let tile = CGFloat(pixels) * 824 / 1024, edge = (CGFloat(pixels) - tile) / 2
    // from here on: the Windows icon's own coordinates, 256 across, y down
    c.translateBy(x: edge, y: CGFloat(pixels) - edge); c.scaleBy(x: tile / 256, y: -tile / 256)
    let path = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 256, height: 256), cornerWidth: 57, cornerHeight: 57, transform: nil)
    c.saveGState(); c.addPath(path); c.clip()
    let colors = [NSColor(srgbRed: 0x6C / 255, green: 0x8C / 255, blue: 1, alpha: 1).cgColor, NSColor(srgbRed: 0x8A / 255, green: 0x5C / 255, blue: 0xF6 / 255, alpha: 1).cgColor] as CFArray
    c.drawLinearGradient(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0, 1])!, start: .zero, end: CGPoint(x: 256, y: 256), options: [])
    c.restoreGState()
    c.setStrokeColor(.white); c.setFillColor(.white); c.setLineWidth(22); c.setLineCap(.round)
    let middle = CGPoint(x: 128, y: 128), r: CGFloat = 69, deg = CGFloat.pi / 180
    c.addArc(center: middle, radius: r, startAngle: 200 * deg, endAngle: 350 * deg, clockwise: false); c.strokePath()
    c.addArc(center: middle, radius: r, startAngle: 20 * deg, endAngle: 170 * deg, clockwise: false); c.strokePath()
    for p in [[(197, 71), (234, 122), (160, 122)], [(59, 185), (23, 134), (97, 134)]] {
        c.move(to: CGPoint(x: p[0].0, y: p[0].1)); c.addLine(to: CGPoint(x: p[1].0, y: p[1].1)); c.addLine(to: CGPoint(x: p[2].0, y: p[2].1)); c.closePath(); c.fillPath()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon-\(size)@\(scale)x.png"
    try draw(size * scale).write(to: out.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
}
try JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("Contents.json"))
