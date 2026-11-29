// Draws the app icon: light glass look top left, HUD look bottom right, split diagonally.
// swift icon.swift <output.png>
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let S: CGFloat = 1024
// macOS grid: 824 px tile with 100 px margin
let body = CGRect(x: 100, y: 112, width: 824, height: 812)
let radius: CGFloat = 185
let cyan = NSColor(srgbRed: 0.235, green: 0.796, blue: 0.957, alpha: 1)
let ink = NSColor(white: 0.07, alpha: 1)

func symbol(_ name: String, pt: CGFloat, weight: NSFont.Weight, center: CGPoint, color: NSColor) {
    let cfg = NSImage.SymbolConfiguration(pointSize: pt, weight: weight)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    guard let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
    let sz = sym.size
    sym.draw(in: CGRect(x: center.x - sz.width / 2, y: center.y - sz.height / 2, width: sz.width, height: sz.height))
}

// Both halves use the same symbol geometry so arrow and drive line up across the split.
func glyphs(_ color: NSColor) {
    symbol("arrow.down", pt: 210, weight: .bold, center: CGPoint(x: 512, y: 630), color: color)
    symbol("externaldrive.fill", pt: 290, weight: .regular, center: CGPoint(x: 512, y: 360), color: color)
}

func light(_ ctx: CGContext) {
    let face = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.92, alpha: 1))!.draw(in: face, angle: -90)
    glyphs(ink)
}

func hud(_ ctx: CGContext) {
    let face = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
    NSColor(srgbRed: 0.012, green: 0.03, blue: 0.045, alpha: 1).setFill()
    face.fill()
    ctx.saveGState()
    face.addClip()
    NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.30, blue: 0.40, alpha: 0.6), .clear])!
        .draw(in: face, relativeCenterPosition: NSPoint(x: 0.3, y: -0.4))
    let c = CGPoint(x: 512, y: 512)
    for i in 0..<60 {
        let a = CGFloat(i) / 60 * .pi * 2
        let r1: CGFloat = 345, r2: CGFloat = i % 5 == 0 ? 312 : 328
        let p = NSBezierPath()
        p.move(to: CGPoint(x: c.x + cos(a) * r1, y: c.y + sin(a) * r1))
        p.line(to: CGPoint(x: c.x + cos(a) * r2, y: c.y + sin(a) * r2))
        cyan.withAlphaComponent(0.5).setStroke(); p.lineWidth = 5; p.stroke()
    }
    let ring = NSBezierPath()
    ring.appendArc(withCenter: c, radius: 372, startAngle: 250, endAngle: 345)
    ctx.setShadow(offset: .zero, blur: 18, color: cyan.cgColor)
    cyan.setStroke(); ring.lineWidth = 9; ring.lineCapStyle = .round; ring.stroke()
    glyphs(cyan)
    ctx.restoreGState()
}

let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// Shadow under the whole tile
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.3).cgColor)
NSColor.white.setFill()
NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius).fill()
ctx.restoreGState()

light(ctx)

// Diagonal split: from top right to bottom left, bottom right becomes HUD
let cut = NSBezierPath()
cut.move(to: CGPoint(x: body.maxX + 40, y: body.maxY + 40))
cut.line(to: CGPoint(x: body.maxX + 40, y: body.minY - 40))
cut.line(to: CGPoint(x: body.minX - 40, y: body.minY - 40))
cut.close()
ctx.saveGState()
cut.addClip()
hud(ctx)
ctx.restoreGState()

// thin line along the split
ctx.saveGState()
NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius).addClip()
let line = NSBezierPath()
line.move(to: CGPoint(x: body.maxX + 40, y: body.maxY + 40))
line.line(to: CGPoint(x: body.minX - 40, y: body.minY - 40))
cyan.withAlphaComponent(0.7).setStroke(); line.lineWidth = 3; line.stroke()
ctx.restoreGState()

img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
