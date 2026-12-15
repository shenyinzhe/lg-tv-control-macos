// Renders the app icon: `swift scripts/make-icon.swift assets/AppIcon.icns`
// Original artwork (a TV showing the letters "LG" in the system font); it is not LG's logo.
import AppKit

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

/// Draws text centred on `center`, upright even though the canvas is flipped.
func drawCentered(_ text: String, font: NSFont, color: NSColor, center: NSPoint) {
    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .kern: 6])
    NSGraphicsContext.saveGraphicsState()
    let local = NSAffineTransform()
    local.translateX(by: center.x, yBy: center.y); local.scaleX(by: 1, yBy: -1); local.concat()
    string.draw(at: NSPoint(x: -string.size().width / 2, y: -font.capHeight / 2 + font.descender))
    NSGraphicsContext.restoreGraphicsState()
}

/// Draws on a 1024-point canvas with a top-left origin, following the macOS icon grid.
func drawIcon() {
    let tile = rounded(100, 100, 824, 824, 185)
    NSGraphicsContext.saveGraphicsState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    tileShadow.shadowOffset = NSSize(width: 0, height: -10); tileShadow.shadowBlurRadius = 24
    tileShadow.set()
    color(0x3F6FF5).setFill(); tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0x5A93FF), ending: color(0x5B2FD0))!.draw(in: tile, angle: 65)

    NSGraphicsContext.saveGraphicsState()
    let tvShadow = NSShadow()
    tvShadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    tvShadow.shadowOffset = NSSize(width: 0, height: -14); tvShadow.shadowBlurRadius = 30
    tvShadow.set()
    NSColor.white.setFill()
    rounded(222, 286, 580, 374, 52).fill()
    rounded(484, 650, 56, 54, 10).fill()
    rounded(372, 696, 280, 36, 18).fill()
    NSGraphicsContext.restoreGraphicsState()

    let screen = rounded(252, 316, 520, 314, 28)
    NSGradient(starting: color(0x14244F), ending: color(0x0A1230))!.draw(in: screen, angle: -90)

    let heavy = NSFont.systemFont(ofSize: 210, weight: .heavy)
    let font = heavy.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 210) } ?? heavy
    drawCentered("LG", font: font, color: .white, center: NSPoint(x: 512, y: 473))
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 1024, height: 1024)
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    // Flip to a top-left origin so coordinates read like the design grid.
    let flip = NSAffineTransform()
    flip.translateX(by: 0, yBy: 1024); flip.scaleX(by: 1, yBy: -1); flip.concat()
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets/AppIcon.icns")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(getpid()).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(pixels: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(pixels: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
if output.pathExtension == "png" {
    try png(pixels: 1024).write(to: output)
} else {
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try iconutil.run(); iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
}
try? FileManager.default.removeItem(at: iconset)
print("Wrote \(output.path)")
