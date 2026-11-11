// Generates a 1024x1024 app icon PNG: gradient rounded square + SF Symbol.
// Usage: swift scripts/make-icon.swift out.png
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let inset: CGFloat = 100
let rect = NSRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2)
let path = NSBezierPath(roundedRect: rect, xRadius: 190, yRadius: 190)
NSGradient(colors: [NSColor(red: 0.22, green: 0.42, blue: 1.0, alpha: 1),
                    NSColor(red: 0.50, green: 0.32, blue: 0.98, alpha: 1),
                    NSColor(red: 0.85, green: 0.35, blue: 0.80, alpha: 1)])!.draw(in: path, angle: -50)

let config = NSImage.SymbolConfiguration(pointSize: 420, weight: .bold)
if let sym = NSImage(systemSymbolName: "arrow.triangle.swap", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
    let tinted = NSImage(size: sym.size, flipped: false) { r in
        sym.draw(in: r)
        NSColor.white.set()
        r.fill(using: .sourceIn)
        return true
    }
    let s = tinted.size
    tinted.draw(in: NSRect(x: (CGFloat(size) - s.width) / 2, y: (CGFloat(size) - s.height) / 2, width: s.width, height: s.height))
}
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
