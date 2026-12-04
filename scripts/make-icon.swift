// 元の絵を角丸に切り抜き、余白を付けたアイコンにする。使い方：swift scripts/make-icon.swift <元の絵.png> <出力.png>
import AppKit
let n = 1024.0
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
guard CommandLine.arguments.count == 3, let image = NSImage(contentsOfFile: CommandLine.arguments[1]) else { fatalError("元の絵を読めません") }
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current!.imageInterpolation = .high
let box = NSRect(x: 100, y: 100, width: n - 200, height: n - 200)
NSBezierPath(roundedRect: box, xRadius: 200, yRadius: 200).addClip()
// 元の絵の黒い縁が残らないように、少しだけ大きく描く
image.draw(in: box.insetBy(dx: -8, dy: -8), from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.current!.flushGraphics()
try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
