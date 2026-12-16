// Draws Sweep's app icon: soap bubbles with sparkles on a dark background.
// Usage: swift Tools/make-icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
let s = size / 120 // artwork is designed on a 120 pt grid

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Flip so y runs down, like the design grid.
ctx.translateBy(x: 0, y: size)
ctx.scaleBy(x: 1, y: -1)

// Background, full bleed. macOS applies the rounded mask.
ctx.setFillColor(color(0x1C1C1E))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

func bubble(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, highlight: Bool) {
    let rect = CGRect(x: (cx - r) * s, y: (cy - r) * s, width: 2 * r * s, height: 2 * r * s)
    ctx.setFillColor(color(0x185FA5, 0.45))
    ctx.fillEllipse(in: rect)
    ctx.setStrokeColor(color(0x85B7EB))
    ctx.setLineWidth(4 * s)
    ctx.strokeEllipse(in: rect)
    guard highlight else { return }
    // A short arc in the upper left catches the light.
    ctx.setLineCap(.round)
    ctx.addArc(center: CGPoint(x: cx * s, y: cy * s), radius: r * 0.62 * s,
               startAngle: .pi * 1.08, endAngle: .pi * 1.42, clockwise: false)
    ctx.strokePath()
}

func sparkle(_ cx: CGFloat, _ cy: CGFloat, _ arm: CGFloat, _ hex: UInt32) {
    // Four-point star with gently pinched sides.
    let w = arm * 0.28
    let p = CGMutablePath()
    p.move(to: CGPoint(x: cx * s, y: (cy - arm) * s))
    p.addQuadCurve(to: CGPoint(x: (cx + arm) * s, y: cy * s), control: CGPoint(x: (cx + w) * s, y: (cy - w) * s))
    p.addQuadCurve(to: CGPoint(x: cx * s, y: (cy + arm) * s), control: CGPoint(x: (cx + w) * s, y: (cy + w) * s))
    p.addQuadCurve(to: CGPoint(x: (cx - arm) * s, y: cy * s), control: CGPoint(x: (cx - w) * s, y: (cy + w) * s))
    p.addQuadCurve(to: CGPoint(x: cx * s, y: (cy - arm) * s), control: CGPoint(x: (cx - w) * s, y: (cy - w) * s))
    ctx.addPath(p)
    ctx.setFillColor(color(hex))
    ctx.fillPath()
}

bubble(52, 66, 28, highlight: true)
bubble(86, 42, 16, highlight: true)
bubble(85, 88, 10, highlight: false)

sparkle(26, 26, 11, 0xAFA9EC)
sparkle(104, 70, 7, 0xAFA9EC)
sparkle(42, 104, 4.5, 0x7F77DD)

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]))
