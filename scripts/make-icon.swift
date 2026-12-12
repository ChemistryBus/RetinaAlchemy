// make-icon.swift — 用 CoreGraphics 生成 RetinaAlchemy 应用图标（1024×1024 PNG）
// 用法: swift scripts/make-icon.swift app/Resources/AppIcon.png
// 设计：紫罗兰渐变圆角方块 + 白色显示器线稿 + 四角星光（炼金意象）

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1] : "app/Resources/AppIcon.png"

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8,
                    bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// ---- 背景：紫罗兰渐变 + 圆角方块（macOS squircle 近似）----
let full = CGRect(x: 0, y: 0, width: S, height: S)
ctx.addPath(CGPath(roundedRect: full, cornerWidth: 224, cornerHeight: 224, transform: nil))
ctx.clip()
let colors = [
    CGColor(srgbRed: 0.30, green: 0.14, blue: 0.52, alpha: 1),
    CGColor(srgbRed: 0.56, green: 0.35, blue: 0.92, alpha: 1),
] as CFArray
let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: S), end: CGPoint(x: S, y: 0), options: [])

// 顶部高光（很淡的一层）
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.07))
ctx.fill(CGRect(x: 0, y: S * 0.55, width: S, height: S * 0.45))

let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

// ---- 显示器：白色线稿 ----
ctx.setStrokeColor(white)
ctx.setLineWidth(30)
ctx.setLineCap(.round)

let screen = CGRect(x: 262, y: 430, width: 500, height: 330)
ctx.addPath(CGPath(roundedRect: screen, cornerWidth: 34, cornerHeight: 34, transform: nil))
ctx.strokePath()

// 屏内淡光
ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.13))
ctx.addPath(CGPath(roundedRect: screen.insetBy(dx: 22, dy: 22),
                   cornerWidth: 22, cornerHeight: 22, transform: nil))
ctx.fillPath()

// 支架与底座
ctx.move(to: CGPoint(x: 512, y: 430))
ctx.addLine(to: CGPoint(x: 512, y: 340))
ctx.strokePath()
ctx.move(to: CGPoint(x: 386, y: 316))
ctx.addLine(to: CGPoint(x: 638, y: 316))
ctx.strokePath()

// ---- 四角星光 ----
func sparkle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, alpha: CGFloat) {
    let k: CGFloat = 0.22 * r
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
    ctx.move(to: CGPoint(x: cx, y: cy + r))
    ctx.addLine(to: CGPoint(x: cx + k, y: cy + k))
    ctx.addLine(to: CGPoint(x: cx + r, y: cy))
    ctx.addLine(to: CGPoint(x: cx + k, y: cy - k))
    ctx.addLine(to: CGPoint(x: cx, y: cy - r))
    ctx.addLine(to: CGPoint(x: cx - k, y: cy - k))
    ctx.addLine(to: CGPoint(x: cx - r, y: cy))
    ctx.addLine(to: CGPoint(x: cx - k, y: cy + k))
    ctx.closePath()
    ctx.fillPath()
}

// 屏幕旁的炼金星光（一大两小）
sparkle(672, 676, 92, alpha: 1)
sparkle(640, 540, 46, alpha: 0.85)
sparkle(360, 700, 40, alpha: 0.7)

// ---- 写出 PNG ----
let img = ctx.makeImage()!
let url = URL(fileURLWithPath: outPath) as CFURL
let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else {
    FileHandle.standardError.write("写 PNG 失败\n".data(using: .utf8)!)
    exit(1)
}
print("✅ 图标已生成: \(outPath)")
