// Renders the app icon into an .appiconset.
// Usage: swift scripts/make-icon.swift Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func symbol(_ name: String, pointSize: CGFloat) -> NSImage {
    let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        .applying(.init(paletteColors: [.white]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(configuration)!
}

func render(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        // macOS icon grid: the shape fills about 80% of the canvas.
        let inset = size * 0.1
        let rect = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
        let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = size * 0.02
        shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
        shadow.set()
        NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.47, blue: 0.96, alpha: 1),
                            NSColor(srgbRed: 0.05, green: 0.24, blue: 0.62, alpha: 1)])!
            .draw(in: shape, angle: -90)
        NSGraphicsContext.current?.restoreGraphicsState()

        let camera = symbol("camera.fill", pointSize: rect.width * 0.42)
        let cameraSize = camera.size
        camera.draw(in: NSRect(x: rect.midX - cameraSize.width / 2, y: rect.midY - cameraSize.height / 2 - rect.height * 0.06,
                               width: cameraSize.width, height: cameraSize.height))
        let wifi = symbol("wifi", pointSize: rect.width * 0.2)
        let wifiSize = wifi.size
        wifi.draw(in: NSRect(x: rect.midX - wifiSize.width / 2, y: rect.maxY - rect.height * 0.12 - wifiSize.height,
                             width: wifiSize.width, height: wifiSize.height))
        return true
    }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(pixels: points * scale).write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icons to \(output.path)")
