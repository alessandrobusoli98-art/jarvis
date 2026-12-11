import AppKit
// Disegna l'icona (anello "reattore" azzurro su fondo scuro) e la salva come PNG 1024x1024.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rect = CGRect(x: 0, y: 0, width: size, height: size)
let bg = NSBezierPath(roundedRect: rect.insetBy(dx: 100, dy: 100), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.03, green: 0.07, blue: 0.12, alpha: 1), NSColor(calibratedRed: 0.0, green: 0.02, blue: 0.05, alpha: 1)])!.draw(in: bg, angle: -90)
let c = CGPoint(x: size / 2, y: size / 2)
let cyan = NSColor(calibratedRed: 0.35, green: 0.85, blue: 1, alpha: 1)
let glow = NSGradient(colors: [cyan.withAlphaComponent(0.55), cyan.withAlphaComponent(0)])!
glow.draw(in: NSBezierPath(ovalIn: CGRect(x: c.x - 330, y: c.y - 330, width: 660, height: 660)), relativeCenterPosition: .zero)
func ring(_ r: CGFloat, _ w: CGFloat, _ a: CGFloat, dash: [CGFloat]? = nil, from: CGFloat = 0, to: CGFloat = 360) {
    let p = NSBezierPath()
    p.appendArc(withCenter: c, radius: r, startAngle: from, endAngle: to)
    p.lineWidth = w
    p.lineCapStyle = .round
    if let dash { p.setLineDash(dash, count: dash.count, phase: 0) }
    cyan.withAlphaComponent(a).setStroke()
    p.stroke()
}
ring(300, 6, 0.35)
ring(265, 22, 0.9, dash: [46, 30], from: 20, to: 300)
ring(205, 10, 0.6, from: 120, to: 250)
ctx.setShadow(offset: .zero, blur: 60, color: cyan.cgColor)
NSGradient(colors: [.white, cyan, cyan.withAlphaComponent(0.25)])!.draw(in: NSBezierPath(ovalIn: CGRect(x: c.x - 110, y: c.y - 110, width: 220, height: 220)), relativeCenterPosition: .zero)
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
