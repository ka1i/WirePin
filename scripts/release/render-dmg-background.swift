// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Darwin

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 4,
      let logo = NSImage(contentsOfFile: CommandLine.arguments[1]),
      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1204, pixelsHigh: 600,
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fail("Unable to render the DMG background; expected icon, output path and version arguments.") }
let width: CGFloat = 602
let height: CGFloat = 300
bitmap.size = NSSize(width: width, height: height)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.cgContext.scaleBy(x: 2, y: 2)
func color(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
        blue: CGFloat(value & 255) / 255, alpha: alpha)
}
func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: height - y - h, width: w, height: h)
}
let ink = color(0x202329)
let muted = color(0x60636C)
let red = color(0xAA1524)
func text(_ value: String, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat,
          weight: NSFont.Weight = .regular, tint: NSColor = ink, center: Bool = false) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = center ? .center : .left
    (value as NSString).draw(in: rect(x, y, w, size * 1.6), withAttributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: tint, .paragraphStyle: paragraph
    ])
}
color(0xF7F6F3).setFill()
NSBezierPath(rect: rect(0, 0, width, height)).fill()
logo.draw(in: rect(24, 20, 32, 32))
text("隧舟 WirePin", x: 68, y: 17, w: 360, size: 24, weight: .semibold)
text("拖入 Applications，然后从应用程序启动。", x: 68, y: 50, w: 450, size: 12, tint: muted)
color(0xAA1524, alpha: 0.065).setFill()
NSBezierPath(roundedRect: rect(496, 22, 82, 24), xRadius: 12, yRadius: 12).fill()
text("v\(CommandLine.arguments[3])", x: 496, y: 25, w: 82, size: 12, weight: .medium, tint: red, center: true)
for x: CGFloat in [32, 396] {
    let card = NSBezierPath(roundedRect: rect(x, 82, 174, 122), xRadius: 18, yRadius: 18)
    color(0xFFFFFF).setFill()
    card.fill()
    color(0xE5E3DE).setStroke()
    card.lineWidth = 1
    card.stroke()
}
text("01  拖入", x: 32, y: 92, w: 174, size: 11, weight: .semibold, tint: red, center: true)
text("02  打开", x: 396, y: 92, w: 174, size: 11, weight: .semibold, tint: muted, center: true)
let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 265, y: height - 144))
arrow.line(to: NSPoint(x: 337, y: height - 144))
arrow.move(to: NSPoint(x: 328, y: height - 135))
arrow.line(to: NSPoint(x: 337, y: height - 144))
arrow.line(to: NSPoint(x: 328, y: height - 153))
arrow.lineWidth = 2
arrow.lineCapStyle = .round
red.setStroke()
arrow.stroke()
text("拖拽安装", x: 236, y: 162, w: 130, size: 12, tint: muted, center: true)
NSGraphicsContext.restoreGraphicsState()
guard let png = bitmap.representation(using: .png, properties: [:]) else { fail("Unable to encode PNG") }
do {
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
    fail("Unable to write DMG background: \(error)")
}
