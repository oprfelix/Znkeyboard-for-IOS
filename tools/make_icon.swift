// ZnKeyboard's iOS app icon, from the Android launcher icon's artwork: a blue card with a sparkle popping up from a pale keyboard,
// like a key preview. The blue gradient and sparkle match the macOS and Windows apps' icon; the
// keyboard marks this one as the input method. The same artwork in charcoal and in ivory makes the
// two icons the user can choose instead.
//
// Usage: copy to main.swift, build with swiftc, and run with the path of Assets.xcassets
import AppKit

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

/// A four-point star pinched to [waist] between its points.
func sparkle(center: NSPoint, radius: CGFloat, waist: CGFloat) -> NSBezierPath {
    let tips = [NSPoint(x: 0, y: -radius), NSPoint(x: radius, y: 0), NSPoint(x: 0, y: radius), NSPoint(x: -radius, y: 0)]
    let path = NSBezierPath()
    path.move(to: NSPoint(x: center.x + tips[0].x, y: center.y + tips[0].y))
    for i in 0..<4 {
        let tip = tips[(i + 1) % 4]
        let c = NSPoint(x: center.x + (tips[i].x + tip.x) * waist / radius * 0.5, y: center.y + (tips[i].y + tip.y) * waist / radius * 0.5)
        path.curve(to: NSPoint(x: center.x + tip.x, y: center.y + tip.y), controlPoint1: c, controlPoint2: c)
    }
    path.close()
    return path
}

// Geometry on a flipped 1024 canvas (origin top-left); the artwork spans x and y 128...896.
let baseRect = NSRect(x: 128, y: 470, width: 768, height: 426)
let cardRect = NSRect(x: 300, y: 128, width: 424, height: 470)

/// One row of six keys over a spacebar.
func keyPaths() -> [NSBezierPath] {
    let area = NSRect(x: 196, y: 640, width: 632, height: 200)
    let gap: CGFloat = 26, columns = 6
    let height = (area.height - gap) / 2
    let width = (area.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
    var paths = (0..<columns).map { column in
        rounded(NSRect(x: area.minX + CGFloat(column) * (width + gap), y: area.minY, width: width, height: height), 18)
    }
    paths.append(rounded(NSRect(x: area.minX + width + gap, y: area.minY + height + gap, width: area.width - 2 * (width + gap), height: height), 18))
    return paths
}

func sparkles() -> [NSBezierPath] {
    [sparkle(center: NSPoint(x: 500, y: 365), radius: 150, waist: 30), sparkle(center: NSPoint(x: 640, y: 215), radius: 48, waist: 11)]
}

func withShadow(alpha: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = rgb(30, 70, 160, alpha)
    shadow.shadowBlurRadius = 28
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

func drawColor() {
    let base = rounded(baseRect, 80)
    withShadow(alpha: 0.14) { rgb(214, 228, 255).setFill(); base.fill() }
    NSGradient(starting: rgb(232, 240, 255), ending: rgb(196, 216, 255))!.draw(in: base, angle: -60)
    rgb(255, 255, 255, 0.75).setStroke()
    base.lineWidth = 6
    base.stroke()
    rgb(104, 150, 240).setFill()
    keyPaths().forEach { $0.fill() }

    let card = rounded(cardRect, 76)
    withShadow(alpha: 0.25) { rgb(42, 112, 255).setFill(); card.fill() }
    NSGradient(starting: rgb(42, 112, 255), ending: rgb(118, 168, 255))!.draw(in: card, angle: -50)
    rgb(255, 255, 255, 0.35).setStroke()
    card.lineWidth = 10
    card.stroke()
    rgb(255, 255, 255, 0.95).setFill()
    sparkles().forEach { $0.fill() }
}

func hex(_ value: Int, _ alpha: CGFloat = 1) -> NSColor {
    rgb(CGFloat(value >> 16 & 255), CGFloat(value >> 8 & 255), CGFloat(value & 255), alpha)
}

/// The colours of an alternate icon; each pair runs from top to bottom.
struct Finish {
    let page: (Int, Int), base: (Int, Int), card: (Int, Int)
    let baseEdge: NSColor, cardEdge: NSColor
    let keys: Int, sparkle: Int
    let baseShadow: CGFloat, cardShadow: CGFloat
}

let charcoal = Finish(page: (0x2A2A2D, 0x121213), base: (0x45433F, 0x323130), card: (0xEAD5AE, 0xC09A62),
                      baseEdge: hex(0xD0B183, 0.28), cardEdge: hex(0xFFF3DA, 0.55),
                      keys: 0xA98D62, sparkle: 0x1C1C1E, baseShadow: 0.45, cardShadow: 0.5)
let ivory = Finish(page: (0xFBF9F5, 0xEFEBE3), base: (0xF3EADA, 0xE0D2B8), card: (0x3A3A3D, 0x161617),
                   baseEdge: hex(0xFFFFFF, 0.8), cardEdge: hex(0xE8D3AB, 0.35),
                   keys: 0xB89A68, sparkle: 0xE8D3AB, baseShadow: 0.14, cardShadow: 0.3)

func draw(_ finish: Finish) {
    func fill(_ path: NSBezierPath, _ colors: (Int, Int)) {
        NSGradient(starting: hex(colors.0), ending: hex(colors.1))!.draw(in: path, angle: 90)
    }
    func panel(_ path: NSBezierPath, _ colors: (Int, Int), edge: NSColor, shadow alpha: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
        shadow.shadowBlurRadius = 36
        shadow.shadowOffset = NSSize(width: 0, height: -14)
        shadow.set()
        hex(colors.1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        fill(path, colors)
        edge.setStroke()
        path.lineWidth = 6
        path.stroke()
    }
    // Past the canvas on every side, because the artwork is drawn scaled down.
    fill(NSBezierPath(rect: NSRect(x: -200, y: -200, width: 1424, height: 1424)), finish.page)
    panel(rounded(baseRect, 80), finish.base, edge: finish.baseEdge, shadow: finish.baseShadow)
    hex(finish.keys).setFill()
    keyPaths().forEach { $0.fill() }
    panel(rounded(cardRect, 76), finish.card, edge: finish.cardEdge, shadow: finish.cardShadow)
    hex(finish.sparkle).setFill()
    sparkles().forEach { $0.fill() }
}

/// One colour with transparency, for themed icons: the keyboard half strength with its keys cut
/// out, a clear gap around the card, and the sparkles cut out of the card.
func drawMonochrome() {
    let context = NSGraphicsContext.current!
    NSColor.white.withAlphaComponent(0.5).setFill()
    rounded(baseRect, 80).fill()
    context.compositingOperation = .clear
    keyPaths().forEach { $0.fill() }
    rounded(cardRect.insetBy(dx: -22, dy: -22), 98).fill()
    context.compositingOperation = .sourceOver
    NSColor.white.setFill()
    rounded(cardRect, 76).fill()
    context.compositingOperation = .clear
    sparkles().forEach { $0.fill() }
    context.compositingOperation = .sourceOver
}

/// [draw] on a [pixels]-square bitmap, the 1024 design scaled by [scale] about the centre so the
/// artwork stays inside the adaptive icon's safe zone.
func png(pixels: Int, scale: CGFloat, _ draw: () -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let cg = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    cg.interpolationQuality = .high
    cg.translateBy(x: 0, y: CGFloat(pixels))
    cg.scaleBy(x: CGFloat(pixels) / 1024, y: -CGFloat(pixels) / 1024)
    cg.translateBy(x: 512, y: 512)
    cg.scaleBy(x: scale, y: scale)
    cg.translateBy(x: -512, y: -512)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// iOS rounds the corners itself and wants no transparency, so the artwork sits on opaque white.
func write(_ name: String, _ draw: () -> Void) {
    let artwork = NSBitmapImageRep(data: png(pixels: 1024, scale: 0.86, draw))!.cgImage!
    let canvas = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    canvas.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    canvas.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    canvas.draw(artwork, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let assets = URL(fileURLWithPath: CommandLine.arguments[1]), icon = canvas.makeImage()!
    try! NSBitmapImageRep(cgImage: icon).representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("\(name).appiconset/\(name)-1024.png"))
    // An app cannot load its alternate icons as images, so the settings page shows this copy: 96 points at 3x.
    let small = CGContext(data: nil, width: 288, height: 288, bitsPerComponent: 8, bytesPerRow: 0, space: canvas.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    small.interpolationQuality = .high
    small.draw(icon, in: CGRect(x: 0, y: 0, width: 288, height: 288))
    try! NSBitmapImageRep(cgImage: small.makeImage()!).representation(using: .png, properties: [:])!.write(to: assets.appendingPathComponent("\(name)Preview.imageset/\(name)Preview.png"))
}

write("AppIcon", drawColor)
write("AppIconCharcoal") { draw(charcoal) }
write("AppIconIvory") { draw(ivory) }
