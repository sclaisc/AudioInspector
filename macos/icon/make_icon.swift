import AppKit
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState(); ctx.addPath(path); ctx.clip()
let cs = CGColorSpaceCreateDeviceRGB()
let g = CGGradient(colorsSpace: cs, colors: [CGColor(red: 0.10, green: 0.05, blue: 0.25, alpha: 1), CGColor(red: 0.02, green: 0.02, blue: 0.08, alpha: 1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
// spectrum bars
let heights: [CGFloat] = [0.35, 0.55, 0.8, 0.95, 0.7, 0.85, 0.6, 0.4, 0.25]
let bw: CGFloat = 52, gap: CGFloat = 20
let total = CGFloat(heights.count) * bw + CGFloat(heights.count - 1) * gap
var x = (S - total) / 2
for (i, h) in heights.enumerated() {
    let t = CGFloat(i) / CGFloat(heights.count - 1)
    ctx.setFillColor(CGColor(red: 0.95 - 0.5 * t, green: 0.35 + 0.5 * t, blue: 0.6 + 0.3 * t, alpha: 1))
    let hh = 520 * h
    let r = CGRect(x: x, y: 512 - hh / 2 - 40, width: bw, height: hh)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: 26, cornerHeight: 26, transform: nil)); ctx.fillPath()
    x += bw + gap
}
// magnifier
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95)); ctx.setLineWidth(34); ctx.setLineCap(.round)
ctx.strokeEllipse(in: CGRect(x: 500, y: 190, width: 230, height: 230))
ctx.move(to: CGPoint(x: 700, y: 230)); ctx.addLine(to: CGPoint(x: 790, y: 150)); ctx.strokePath()
ctx.restoreGState()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "icon/icon1024.png"))
