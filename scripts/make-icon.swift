// 盾と波形の簡単なアイコンを描く。使い方：swift scripts/make-icon.swift <出力.png>
import AppKit
let n = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let box = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: n - 200, height: n - 200), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(red: 0.20, green: 0.50, blue: 0.75, alpha: 1), ending: NSColor(red: 0.08, green: 0.22, blue: 0.42, alpha: 1))!.draw(in: box, angle: -90)
let shield = NSBezierPath()
shield.move(to: NSPoint(x: 512, y: 800))
shield.curve(to: NSPoint(x: 740, y: 715), controlPoint1: NSPoint(x: 580, y: 750), controlPoint2: NSPoint(x: 660, y: 720))
shield.curve(to: NSPoint(x: 512, y: 225), controlPoint1: NSPoint(x: 750, y: 470), controlPoint2: NSPoint(x: 670, y: 300))
shield.curve(to: NSPoint(x: 284, y: 715), controlPoint1: NSPoint(x: 354, y: 300), controlPoint2: NSPoint(x: 274, y: 470))
shield.curve(to: NSPoint(x: 512, y: 800), controlPoint1: NSPoint(x: 364, y: 720), controlPoint2: NSPoint(x: 444, y: 750))
NSColor.white.setFill(); shield.fill()
NSColor(red: 0.13, green: 0.36, blue: 0.60, alpha: 1).setFill()
for (i, h) in [120.0, 240, 320, 180, 90].enumerated() {
    NSBezierPath(roundedRect: NSRect(x: 372 + Double(i) * 60, y: 530 - h / 2, width: 40, height: h), xRadius: 20, yRadius: 20).fill()
}
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
