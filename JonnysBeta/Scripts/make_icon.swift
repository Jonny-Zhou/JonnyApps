// 生成 Jonny's Beta 的 1024 图标：深蓝到紫粉渐变圆角底 + 白色 JB。
// 用法：swift make_icon.swift <输出路径>
import Foundation
import CoreGraphics
import ImageIO
import CoreText

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon1024.png"
let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let context = CGContext(
    data: nil,
    width: size,
    height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("无法创建绘图上下文\n", stderr)
    exit(1)
}

let rect = CGRect(x: 0, y: 0, width: size, height: size)
let cornerRadius: CGFloat = 225
let rounded = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
context.addPath(rounded)
context.clip()

// 渐变底
let colors = [
    CGColor(red: 0.16, green: 0.35, blue: 0.95, alpha: 1),
    CGColor(red: 0.45, green: 0.25, blue: 0.85, alpha: 1),
    CGColor(red: 0.92, green: 0.30, blue: 0.60, alpha: 1)
] as CFArray
let locations: [CGFloat] = [0, 0.55, 1]
if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: size),
        end: CGPoint(x: size, y: 0),
        options: []
    )
}

// 顶部高光
context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.10))
context.fillEllipse(in: CGRect(x: -200, y: size - 420, width: size + 400, height: 520))

// JB 文字
let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 430, nil)
let attributes: [NSAttributedString.Key: Any] = [
    NSAttributedString.Key(kCTFontAttributeName as String): font,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)
]
let attributed = NSAttributedString(string: "JB", attributes: attributes)
let line = CTLineCreateWithAttributedString(attributed)
let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
context.textPosition = CGPoint(
    x: (CGFloat(size) - bounds.width) / 2 - bounds.origin.x,
    y: (CGFloat(size) - bounds.height) / 2 - bounds.origin.y
)
context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.25))
CTLineDraw(line, context)

guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outputPath) as CFURL, "public.png" as CFString, 1, nil) else {
    fputs("无法写出 PNG\n", stderr)
    exit(1)
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
    fputs("PNG 写出失败\n", stderr)
    exit(1)
}
print("图标已生成：\(outputPath)")
