import AppKit

// Renders LibreTV's layered tvOS icon and top-shelf images, and the iPhone icon. Usage: render <tv brandassets dir> [ios appiconset dir]
let out = URL(fileURLWithPath: CommandLine.arguments[1])

func png(_ name: String, _ w: Int, _ h: Int, opaque: Bool, _ draw: (CGContext, CGFloat, CGFloat) -> Void) {
    let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    draw(ctx, CGFloat(w), CGFloat(h))
    NSGraphicsContext.restoreGraphicsState()
    let url = out.appendingPathComponent(name)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

let space = CGColorSpaceCreateDeviceRGB()
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func background(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat) {
    let linear = CGGradient(colorsSpace: space, colors: [color(0x140F2E), color(0x2A1B6B), color(0x5B2BC9)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(linear, start: CGPoint(x: 0, y: 0), end: CGPoint(x: w, y: h), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [color(0xFF5E8A, 0.55), color(0xFF5E8A, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: w * 0.78, y: h * 0.85), startRadius: 0,
                           endCenter: CGPoint(x: w * 0.78, y: h * 0.85), endRadius: max(w, h) * 0.55, options: [])
    let glow2 = CGGradient(colorsSpace: space, colors: [color(0x38BDF8, 0.35), color(0x38BDF8, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow2, startCenter: CGPoint(x: w * 0.1, y: h * 0.1), startRadius: 0,
                           endCenter: CGPoint(x: w * 0.1, y: h * 0.1), endRadius: max(w, h) * 0.5, options: [])
}

/// TV glyph: rounded screen, two antennae, and a play triangle with a warm gradient.
func logo(_ ctx: CGContext, center: CGPoint, height s: CGFloat) {
    let screenW = s * 1.45, screenH = s
    let screen = CGRect(x: center.x - screenW / 2, y: center.y - screenH / 2 - s * 0.06, width: screenW, height: screenH)
    let line = s * 0.085
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.04), blur: s * 0.12, color: color(0x000000, 0.45))

    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(line)
    let top = CGPoint(x: center.x, y: screen.maxY + s * 0.02)
    ctx.move(to: top); ctx.addLine(to: CGPoint(x: center.x - s * 0.28, y: screen.maxY + s * 0.30))
    ctx.move(to: top); ctx.addLine(to: CGPoint(x: center.x + s * 0.28, y: screen.maxY + s * 0.30))
    ctx.strokePath()
    ctx.addPath(CGPath(roundedRect: screen, cornerWidth: s * 0.2, cornerHeight: s * 0.2, transform: nil))
    ctx.strokePath()

    let t = s * 0.44
    let tri = CGMutablePath()
    let cx = screen.midX + t * 0.1, cy = screen.midY
    tri.move(to: CGPoint(x: cx - t * 0.45, y: cy + t * 0.55))
    tri.addLine(to: CGPoint(x: cx + t * 0.6, y: cy))
    tri.addLine(to: CGPoint(x: cx - t * 0.45, y: cy - t * 0.55))
    tri.closeSubpath()
    let rounded = tri.copy(strokingWithWidth: t * 0.18, lineCap: .round, lineJoin: .round, miterLimit: 1)
    ctx.saveGState()
    ctx.addPath(tri); ctx.addPath(rounded)
    ctx.clip(using: .winding)
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let warm = CGGradient(colorsSpace: space, colors: [color(0xFFD166), color(0xFF5E8A)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(warm, start: CGPoint(x: cx, y: cy + t), end: CGPoint(x: cx, y: cy - t), options: [])
    ctx.restoreGState()
}

func wordmark(_ ctx: CGContext, origin: CGPoint, size: CGFloat) {
    let title = NSAttributedString(string: "LibreTV", attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: .heavy), .foregroundColor: NSColor.white, .kern: -size * 0.02,
    ])
    let subtitle = NSAttributedString(string: "影视聚合 · Apple TV", attributes: [
        .font: NSFont.systemFont(ofSize: size * 0.32, weight: .semibold), .foregroundColor: NSColor.white.withAlphaComponent(0.75),
    ])
    title.draw(at: CGPoint(x: origin.x, y: origin.y))
    subtitle.draw(at: CGPoint(x: origin.x + size * 0.05, y: origin.y - size * 0.42))
}

let stacks: [(String, Int, Int, [Int])] = [("App Icon.imagestack", 400, 240, [1, 2]), ("App Icon - App Store.imagestack", 1280, 768, [1])]
for (stack, w, h, scales) in stacks {
    for scale in scales {
        let suffix = scale == 1 ? "" : "@\(scale)x"
        let (pw, ph) = (w * scale, h * scale)
        png("\(stack)/Back.imagestacklayer/Content.imageset/back\(suffix).png", pw, ph, opaque: true) { ctx, w, h in background(ctx, w, h) }
        png("\(stack)/Front.imagestacklayer/Content.imageset/front\(suffix).png", pw, ph, opaque: false) { ctx, w, h in
            logo(ctx, center: CGPoint(x: w / 2, y: h / 2), height: h * 0.42)
        }
    }
}
for (set, w, h) in [("Top Shelf Image.imageset", 1920, 720), ("Top Shelf Image Wide.imageset", 2320, 720)] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@\(scale)x"
        png("\(set)/topshelf\(suffix).png", w * scale, h * scale, opaque: true) { ctx, w, h in
            background(ctx, w, h)
            logo(ctx, center: CGPoint(x: w * 0.30, y: h * 0.5), height: h * 0.36)
            wordmark(ctx, origin: CGPoint(x: w * 0.30 + h * 0.42, y: h * 0.47), size: h * 0.2)
        }
    }
}

if CommandLine.arguments.count > 2 {
    let iosOut = URL(fileURLWithPath: CommandLine.arguments[2])
    try! FileManager.default.createDirectory(at: iosOut, withIntermediateDirectories: true)
    let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    background(ctx, 1024, 1024)
    logo(ctx, center: CGPoint(x: 512, y: 512), height: 1024 * 0.36)
    NSGraphicsContext.restoreGraphicsState()
    let dest = CGImageDestinationCreateWithURL(iosOut.appendingPathComponent("icon-1024.png") as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    let contents = #"{"images":[{"filename":"icon-1024.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}"#
    try! contents.write(to: iosOut.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
}
