import AppKit
import CoreGraphics

// Draws Bureau's app icon at 1024 × 1024. Usage: draw <out.png> [mac|ios]
//   mac: the macOS icon grid, an 824-point rounded square with a 100-point margin and a drop shadow.
//   ios: the same artwork filling an opaque square; iOS applies its own mask.
// Three sheets on a bureau's ink-blue: the agents' journal (amber), a note (pale blue) and a checked to-do.
// Regenerate the app icons with design/icon/make-icons.sh.
func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func squircle(_ r: CGRect, radius: CGFloat) -> CGPath {
    // A continuous-corner rounded rectangle, close to Apple's icon shape.
    let p = CGMutablePath()
    let k: CGFloat = 1.12 * radius
    let x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
    p.move(to: CGPoint(x: x0 + k, y: y0))
    p.addLine(to: CGPoint(x: x1 - k, y: y0))
    p.addCurve(to: CGPoint(x: x1, y: y0 + k), control1: CGPoint(x: x1 - k * 0.25, y: y0), control2: CGPoint(x: x1, y: y0 + k * 0.25))
    p.addLine(to: CGPoint(x: x1, y: y1 - k))
    p.addCurve(to: CGPoint(x: x1 - k, y: y1), control1: CGPoint(x: x1, y: y1 - k * 0.25), control2: CGPoint(x: x1 - k * 0.25, y: y1))
    p.addLine(to: CGPoint(x: x0 + k, y: y1))
    p.addCurve(to: CGPoint(x: x0, y: y1 - k), control1: CGPoint(x: x0 + k * 0.25, y: y1), control2: CGPoint(x: x0, y: y1 - k * 0.25))
    p.addLine(to: CGPoint(x: x0, y: y0 + k))
    p.addCurve(to: CGPoint(x: x0 + k, y: y0), control1: CGPoint(x: x0, y: y0 + k * 0.25), control2: CGPoint(x: x0 + k * 0.25, y: y0))
    p.closeSubpath()
    return p
}

func bar(_ c: CGContext, _ r: CGRect) {
    c.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)); c.fillPath()
}

func linear(_ ctx: CGContext, _ path: CGPath, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

func sheet(_ ctx: CGContext, rect: CGRect, angle: CGFloat, fill: [CGColor], shadow: CGFloat, content: (CGContext, CGRect) -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: rect.midX, y: rect.midY)
    ctx.rotate(by: angle * .pi / 180)
    let r = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
    let path = squircle(r, radius: 46)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 46, color: rgb(0x020a2a, shadow))
    ctx.addPath(path); ctx.setFillColor(fill.last!); ctx.fillPath()
    ctx.restoreGState()
    linear(ctx, path, fill, from: CGPoint(x: r.minX, y: r.maxY), to: CGPoint(x: r.maxX, y: r.minY))
    // A thin bright rim along the top edge, as glass catches light.
    ctx.saveGState(); ctx.addPath(path); ctx.clip()
    ctx.addPath(path); ctx.setStrokeColor(rgb(0xffffff, 0.55)); ctx.setLineWidth(5); ctx.strokePath()
    content(ctx, r)
    ctx.restoreGState()
    ctx.restoreGState()
}

let size = 1024
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let ios = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "ios"
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
if ios {
    // Scale the 824-point body up to fill the canvas.
    ctx.translateBy(x: -100 * 1024 / 824, y: -100 * 1024 / 824)
    ctx.scaleBy(x: 1024 / 824, y: 1024 / 824)
}
let shape = ios ? CGPath(rect: body, transform: nil) : squircle(body, radius: 168)

// Drop shadow under the whole icon, as macOS icons have.
ctx.saveGState()
if ios { ctx.setShadow(offset: .zero, blur: 0, color: nil) }
if !ios { ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35)) }
ctx.addPath(shape); ctx.setFillColor(rgb(0x0b1f5c)); ctx.fillPath()
ctx.restoreGState()

// Background: deep ink blue, lighter toward the top.
linear(ctx, shape, [rgb(0x2d5bd8), rgb(0x16328f), rgb(0x0b1a52)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
// A soft glow behind the sheets.
ctx.saveGState(); ctx.addPath(shape); ctx.clip()
let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                      colors: [rgb(0x7fb0ff, 0.45), rgb(0x7fb0ff, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 600), startRadius: 0, endCenter: CGPoint(x: 512, y: 600), endRadius: 420, options: [])
ctx.restoreGState()

ctx.saveGState(); ctx.addPath(shape); ctx.clip()

// Back: the agents' journal, amber.
sheet(ctx, rect: CGRect(x: 236, y: 300, width: 470, height: 560), angle: 11, fill: [rgb(0xffd27a), rgb(0xf4a425)], shadow: 0.45) { c, r in
    c.setFillColor(rgb(0xffffff, 0.35))
    for i in 0..<4 { bar(c, CGRect(x: r.minX + 60, y: r.maxY - 120 - CGFloat(i) * 62, width: r.width - 140 - CGFloat(i % 2) * 70, height: 18)) }
}
// Middle: a note, pale blue glass with lines.
sheet(ctx, rect: CGRect(x: 300, y: 250, width: 470, height: 560), angle: -6, fill: [rgb(0xe9f1ff), rgb(0xb9cff7)], shadow: 0.45) { c, r in
    c.setFillColor(rgb(0x3b63c9, 0.30))
    for i in 0..<5 { bar(c, CGRect(x: r.minX + 56, y: r.maxY - 110 - CGFloat(i) * 58, width: r.width - 112 - CGFloat(i == 4 ? 140 : 0), height: 16)) }
}
// Front: the to-do, white, with a checked box and two lines.
sheet(ctx, rect: CGRect(x: 262, y: 168, width: 500, height: 300), angle: 0, fill: [rgb(0xffffff), rgb(0xeef3fb)], shadow: 0.55) { c, r in
    let box = CGRect(x: r.minX + 58, y: r.midY - 62, width: 124, height: 124)
    let boxPath = squircle(box, radius: 30)
    linear(c, boxPath, [rgb(0x4d9bff), rgb(0x0a63e8)], from: CGPoint(x: box.minX, y: box.maxY), to: CGPoint(x: box.maxX, y: box.minY))
    c.setStrokeColor(rgb(0xffffff)); c.setLineWidth(19); c.setLineCap(.round); c.setLineJoin(.round)
    c.move(to: CGPoint(x: box.minX + 30, y: box.midY + 2))
    c.addLine(to: CGPoint(x: box.minX + 54, y: box.minY + 34))
    c.addLine(to: CGPoint(x: box.maxX - 26, y: box.maxY - 30))
    c.strokePath()
    c.setFillColor(rgb(0x1b2a4a, 0.85))
    bar(c, CGRect(x: box.maxX + 44, y: r.midY + 10, width: 210, height: 30))
    c.setFillColor(rgb(0x1b2a4a, 0.30))
    bar(c, CGRect(x: box.maxX + 44, y: r.midY - 42, width: 140, height: 22))
}
ctx.restoreGState()

// The glass sheen across the top half of the whole icon.
ctx.saveGState(); ctx.addPath(shape); ctx.clip()
linear(ctx, shape, [rgb(0xffffff, 0.16), rgb(0xffffff, 0)], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 560))
if !ios { ctx.addPath(shape); ctx.setStrokeColor(rgb(0xffffff, 0.28)); ctx.setLineWidth(4); ctx.strokePath() }
ctx.restoreGState()

var img = ctx.makeImage()!
if ios {
    // App Store and TestFlight reject an iOS icon with an alpha channel.
    let opaque = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    opaque.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
    img = opaque.makeImage()!
}
let rep = NSBitmapImageRep(cgImage: img)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
