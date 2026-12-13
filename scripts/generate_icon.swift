import AppKit
import CoreGraphics

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.png"
let size: CGFloat = 1024

let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(
    data: nil,
    width: Int(size),
    height: Int(size),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fatalError("Failed to create CGContext")
}

ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// 1. macOS squircle-like rounded background
let pad: CGFloat = 96
let bgRect = CGRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2)
let cornerRadius: CGFloat = 188
let bgPath = CGPath(roundedRect: bgRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()

let bgColors = [
    CGColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0),
    CGColor(red: 0.06, green: 0.07, blue: 0.10, alpha: 1.0)
] as CFArray
if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(
        grad,
        start: CGPoint(x: size / 2, y: bgRect.maxY),
        end: CGPoint(x: size / 2, y: bgRect.minY),
        options: []
    )
}

// Soft warm ambient glow behind yarn ball
let glowColors = [
    CGColor(red: 0.96, green: 0.78, blue: 0.45, alpha: 0.16),
    CGColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)
] as CFArray
if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
    ctx.drawRadialGradient(
        radial,
        startCenter: CGPoint(x: size / 2 - 20, y: size / 2 + 20),
        startRadius: 30,
        endCenter: CGPoint(x: size / 2, y: size / 2),
        endRadius: 380,
        options: []
    )
}
ctx.restoreGState()

// Inner rim highlight
ctx.saveGState()
ctx.addPath(bgPath)
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// 2. Minimalist Yarn Ball (Tether)
let center = CGPoint(x: size / 2 - 24, y: size / 2 + 22)
let radius: CGFloat = 235
let ballPath = CGMutablePath()
ballPath.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)

// Subtle filled sphere base
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.55))
ctx.addPath(ballPath)
ctx.setFillColor(CGColor(red: 0.16, green: 0.18, blue: 0.23, alpha: 1.0))
ctx.fillPath()
ctx.restoreGState()

// Intertwined yarn strands clipped inside the sphere
ctx.saveGState()
ctx.addPath(ballPath)
ctx.clip()

let strands: [(CGPoint, CGPoint, CGPoint, CGFloat, CGFloat)] = [
    // (start, end, control, lineWidth, alpha)
    (CGPoint(x: center.x - radius - 20, y: center.y + 75),  CGPoint(x: center.x + radius + 20, y: center.y + 125), CGPoint(x: center.x, y: center.y - 90),  26, 0.92),
    (CGPoint(x: center.x - radius - 20, y: center.y - 10),  CGPoint(x: center.x + radius + 20, y: center.y + 35),  CGPoint(x: center.x + 10, y: center.y - 165), 24, 0.78),
    (CGPoint(x: center.x - radius - 20, y: center.y - 105), CGPoint(x: center.x + radius + 20, y: center.y - 55),  CGPoint(x: center.x + 20, y: center.y - 235), 22, 0.62),

    (CGPoint(x: center.x - 115, y: center.y + radius + 20), CGPoint(x: center.x + 125, y: center.y - radius - 20), CGPoint(x: center.x - 135, y: center.y - 55), 26, 0.95),
    (CGPoint(x: center.x - 20,  y: center.y + radius + 20), CGPoint(x: center.x + 210, y: center.y - radius - 20), CGPoint(x: center.x - 45,  y: center.y - 40), 22, 0.72),

    (CGPoint(x: center.x + 105, y: center.y + radius + 20), CGPoint(x: center.x - 140, y: center.y - radius - 20), CGPoint(x: center.x + 145, y: center.y - 25), 24, 0.85),
    (CGPoint(x: center.x + 195, y: center.y + radius + 20), CGPoint(x: center.x - 50,  y: center.y - radius - 20), CGPoint(x: center.x + 210, y: center.y - 10), 20, 0.58)
]

for (p0, p1, ctrl, width, alpha) in strands {
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 0.97, green: 0.95, blue: 0.90, alpha: alpha))
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.move(to: p0)
    ctx.addQuadCurve(to: p1, control: ctrl)
    ctx.strokePath()
    ctx.restoreGState()
}
ctx.restoreGState()

// Outer crisp ring of the yarn ball
ctx.saveGState()
ctx.addPath(ballPath)
ctx.setStrokeColor(CGColor(red: 0.98, green: 0.96, blue: 0.92, alpha: 0.95))
ctx.setLineWidth(24)
ctx.strokePath()
ctx.restoreGState()

// Trailing loose tether thread curving out at bottom-right
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 20, color: CGColor(red: 0.98, green: 0.78, blue: 0.35, alpha: 0.55))
ctx.setStrokeColor(CGColor(red: 0.98, green: 0.80, blue: 0.42, alpha: 1.0))
ctx.setLineWidth(24)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: center.x + 148, y: center.y - 182))
ctx.addCurve(
    to: CGPoint(x: bgRect.maxX - 96, y: bgRect.minY + 128),
    control1: CGPoint(x: center.x + 225, y: center.y - 280),
    control2: CGPoint(x: bgRect.maxX - 180, y: bgRect.minY + 95)
)
ctx.strokePath()
ctx.restoreGState()

guard let cgImage = ctx.makeImage() else {
    fatalError("Failed to create CGImage")
}
let rep = NSBitmapImageRep(cgImage: cgImage)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fatalError("Failed to encode PNG")
}
try pngData.write(to: URL(fileURLWithPath: outPath))
print("Generated icon: \(outPath)")
