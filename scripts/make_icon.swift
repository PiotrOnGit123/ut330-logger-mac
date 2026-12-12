import AppKit
// Draws the app icon (1024×1024 PNG) to the path given as argument.
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
// Rounded square background with gradient
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let bg = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
ctx.saveGState()
bg.addClip()
let g = NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.36, alpha: 1), NSColor(calibratedRed: 0.05, green: 0.42, blue: 0.62, alpha: 1)])!
g.draw(in: rect, angle: 90)
// grid lines
NSColor.white.withAlphaComponent(0.08).setStroke()
for i in 1..<6 {
    let y = rect.minY + CGFloat(i) * rect.height / 6
    let p = NSBezierPath(); p.move(to: NSPoint(x: rect.minX, y: y)); p.line(to: NSPoint(x: rect.maxX, y: y)); p.lineWidth = 4; p.stroke()
}
// humidity curve (blue)
func curve(_ f: (CGFloat) -> CGFloat, color: NSColor, width: CGFloat) {
    let p = NSBezierPath()
    for i in 0...120 {
        let t = CGFloat(i) / 120
        let pt = NSPoint(x: rect.minX + t * rect.width, y: rect.minY + f(t) * rect.height)
        i == 0 ? p.move(to: pt) : p.line(to: pt)
    }
    p.lineWidth = width; p.lineCapStyle = .round; p.lineJoinStyle = .round
    color.setStroke(); p.stroke()
}
curve({ 0.30 + 0.10 * sin($0 * 9) + 0.05 * sin($0 * 23) }, color: NSColor(calibratedRed: 0.35, green: 0.75, blue: 1, alpha: 1), width: 26)
curve({ 0.58 + 0.13 * sin($0 * 6 + 1) + 0.04 * sin($0 * 19) }, color: NSColor(calibratedRed: 1, green: 0.45, blue: 0.32, alpha: 1), width: 30)
ctx.restoreGState()
// thermometer
let tx: CGFloat = 640, tw: CGFloat = 120
let tube = NSBezierPath(roundedRect: CGRect(x: tx, y: 330, width: tw, height: 470), xRadius: tw / 2, yRadius: tw / 2)
NSColor.white.setFill(); tube.fill()
let bulb = NSBezierPath(ovalIn: CGRect(x: tx - 50, y: 190, width: tw + 100, height: tw + 100)); bulb.fill()
NSColor(calibratedRed: 0.93, green: 0.30, blue: 0.22, alpha: 1).setFill()
NSBezierPath(ovalIn: CGRect(x: tx - 22, y: 218, width: tw + 44, height: tw + 44)).fill()
NSBezierPath(roundedRect: CGRect(x: tx + 32, y: 300, width: tw - 64, height: 330), xRadius: 28, yRadius: 28).fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
