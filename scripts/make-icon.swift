// Draws the app icon.
//
//   swift scripts/make-icon.swift          the icon of the app
//   swift scripts/make-icon.swift --bar    the one before it
//
// A path after that gets a picture of it to look at, 1024 pixels wide.
//
// Every icon Marque has had is kept in Support/Icons, in the order they
// were made. The app uses Support/AppIcon.icns, which is a copy of one of
// them: to go back to another, copy it there.
//
//   1-thin-caret.icns   A lighter M, in the display cut of the serif, with
//                       a thin round caret after it. This script does not
//                       draw it.
//   2-bar-under.icns    The title of a page in Marque, cut down to its
//                       first letter: the M as a title has it, and under
//                       it the bar that is under a title. With --bar.
//   3-caret.icns        The same M with the bar upright after it, as a
//                       caret, lighter at its top. The icon of the app.

import AppKit

let options = CommandLine.arguments.dropFirst()
let barUnder = options.contains("--bar")
let picture = options.first { !$0.hasPrefix("--") }

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("Marque-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
        green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255,
        alpha: alpha)
}

/// Draw the icon on a canvas of 1024 points, whatever the pixel size.
func draw() {
    // The shape of a macOS icon: a rounded square with room around it.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 26
    shadow.set()
    color(0x1b1d33).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    shape.addClip()

    // Ink, a little lighter where the light comes from.
    NSGradient(colors: [color(0x3a4070), color(0x23264a), color(0x15172c)], atLocations: [0, 0.5, 1], colorSpace: .sRGB)!
        .draw(in: tile, angle: -90)
    NSGradient(colors: [color(0x8a94ff, alpha: 0.30), color(0x8a94ff, alpha: 0)])!
        .draw(
            fromCenter: NSPoint(x: 330, y: 900), radius: 0,
            toCenter: NSPoint(x: 330, y: 900), radius: 640, options: [])

    // The M, as a title has it: the serif of the system, heavy, in the cut
    // it has at the size of a title. Drawn that small and then enlarged,
    // because at the size of the icon the system would pick its display
    // cut, with hairlines that the title does not have.
    let titleSize: CGFloat = 17.5 * 2.7
    let heavy = NSFont.systemFont(ofSize: titleSize, weight: .heavy)
    let font = NSFont(descriptor: heavy.fontDescriptor.withDesign(.serif)!, size: titleSize)! as CTFont
    var characters = Array("M".utf16)
    var glyphs = [CGGlyph](repeating: 0, count: characters.count)
    CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
    let outline = CTFontCreatePathForGlyph(font, glyphs[0], nil)!
    let ink = outline.boundingBoxOfPath

    // The letter and the bar are one block, in the middle of the tile.
    let width: CGFloat = 500
    let scale = width / ink.width
    let height = ink.height * scale

    let corner: NSPoint
    let caret: NSRect
    let colors = [color(0xffa15e), color(0xff7446)]
    let direction: CGFloat
    if !barUnder {
        // After the letter, a little taller than it, as a caret is, and
        // lighter at its top.
        let thickness: CGFloat = 40
        let gap: CGFloat = 54
        let overshoot: CGFloat = 40
        corner = NSPoint(x: tile.midX - (width + gap + thickness) / 2, y: tile.midY - height / 2)
        caret = NSRect(x: corner.x + width + gap, y: corner.y - overshoot, width: thickness, height: height + overshoot * 2)
        direction = -90
    } else {
        // Under the letter, as wide as it is and starting where it starts,
        // as under a title, and as thick as it is there: 0.11 of the size
        // of the type. From the warm end to the hot one, left to right.
        let thickness = 0.11 * titleSize * scale
        let gap = 0.19 * titleSize * scale
        let bottom = tile.midY - (height + gap + thickness) / 2
        corner = NSPoint(x: tile.midX - width / 2, y: bottom + thickness + gap)
        caret = NSRect(x: corner.x, y: bottom, width: width, height: thickness)
        direction = 0
    }

    var place = CGAffineTransform(translationX: corner.x - ink.minX * scale, y: corner.y - ink.minY * scale)
        .scaledBy(x: scale, y: scale)
    let letter = NSBezierPath(cgPath: outline.copy(using: &place)!)

    NSGraphicsContext.saveGraphicsState()
    let letterShadow = NSShadow()
    letterShadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    letterShadow.shadowOffset = NSSize(width: 0, height: -8)
    letterShadow.shadowBlurRadius = 18
    letterShadow.set()
    color(0xf6efe0).setFill()
    letter.fill()

    // The bar, with square ends, and the same shadow as the letter.
    color(0xff8a52).setFill()
    caret.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: colors)!.draw(in: caret, angle: direction)

    NSGraphicsContext.restoreGraphicsState()

    // A hairline of light along the edge.
    NSGraphicsContext.saveGraphicsState()
    let edge = NSBezierPath(roundedRect: tile.insetBy(dx: 2, dy: 2), xRadius: 184, yRadius: 184)
    edge.lineWidth = 4
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.30), NSColor.white.withAlphaComponent(0.03)])!
        .draw(in: edge.strokedOutline, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
}

extension NSBezierPath {
    /// The area a stroke of this path covers, to fill with a gradient.
    var strokedOutline: NSBezierPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for index in 0..<elementCount {
            switch element(at: index, associatedPoints: &points) {
            case .moveTo: path.move(to: points[0])
            case .lineTo: path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo: path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo: path.addQuadCurve(to: points[1], control: points[0])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        let stroked = path.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
        return NSBezierPath(cgPath: stroked)
    }
}

func png(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: 1024, height: 1024)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for (name, pixels) in [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
] {
    try png(pixels: pixels).write(to: iconset.appendingPathComponent("\(name).png"))
}

let output = root.appendingPathComponent(barUnder ? "Support/Icons/2-bar-under.icns" : "Support/Icons/3-caret.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()

// A copy to look at.
if let picture {
    try png(pixels: 1024).write(to: URL(fileURLWithPath: picture))
}
try? FileManager.default.removeItem(at: iconset)
guard iconutil.terminationStatus == 0 else {
    print("iconutil failed")
    exit(1)
}
print("Wrote \(output.path)")

// The one with the caret is the icon of the app.
if !barUnder {
    let appIcon = root.appendingPathComponent("Support/AppIcon.icns")
    try? FileManager.default.removeItem(at: appIcon)
    try FileManager.default.copyItem(at: output, to: appIcon)
    print("Wrote \(appIcon.path)")
}
