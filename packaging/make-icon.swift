// Draws the app icon (1024×1024 PNG): an indigo-to-violet gradient with a white waveform of our own.
// swift packaging/make-icon.swift packaging/icon-1024.png
import AppKit

let size = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let rect = NSRect(x: 0, y: 0, width: size, height: size)
NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.16, blue: 0.62, alpha: 1),
                    NSColor(calibratedRed: 0.55, green: 0.24, blue: 0.86, alpha: 1)])?.draw(in: rect, angle: -60)
// Our own waveform (SF Symbols may not be used in app icons): rounded bars of varied heights.
let heights: [CGFloat] = [0.15, 0.36, 0.58, 0.30, 0.46, 0.20]
let bar: CGFloat = 52, gap: CGFloat = 44
let total = CGFloat(heights.count) * bar + CGFloat(heights.count - 1) * gap
NSColor.white.setFill()
for (i, h) in heights.enumerated() {
    let height = h * CGFloat(size)
    let x = (CGFloat(size) - total) / 2 + CGFloat(i) * (bar + gap)
    let r = NSRect(x: x, y: (CGFloat(size) - height) / 2, width: bar, height: height)
    NSBezierPath(roundedRect: r, xRadius: bar / 2, yRadius: bar / 2).fill()
}
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
