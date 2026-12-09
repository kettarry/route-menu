// Render the icon artwork and its preview with: swift Packaging/DrawIcon.swift Packaging
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func ink(_ r: Int, _ g: Int, _ b: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: rgb, components: [CGFloat(r)/255, CGFloat(g)/255, CGFloat(b)/255, alpha])!
}

func roundedTile(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: stops)!
}

// The stem splits into two rounded bends. One illuminated endpoint marks the selected route.
func glyph(in context: CGContext, shade: CGColor) {
    context.setStrokeColor(shade)
    context.setFillColor(shade)
    context.setLineWidth(68)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    for x: CGFloat in [326, 698] {
        let side: CGFloat = x < 512 ? -1 : 1
        context.move(to: CGPoint(x: 512, y: 326))
        context.addLine(to: CGPoint(x: 512, y: 411))
        context.addCurve(to: CGPoint(x: 512 + 108 * side, y: 521),
                         control1: CGPoint(x: 512, y: 482), control2: CGPoint(x: 512 + 43 * side, y: 508))
        context.addCurve(to: CGPoint(x: x, y: 619),
                         control1: CGPoint(x: 512 + 159 * side, y: 532), control2: CGPoint(x: x, y: 562))
        context.addLine(to: CGPoint(x: x, y: 661))
        context.strokePath()
    }
    for (x, y, radius): (CGFloat, CGFloat, CGFloat) in [(512, 316, 66), (326, 674, 75), (698, 674, 75)] {
        context.fillEllipse(in: CGRect(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius))
    }
}

func render(pixels: Int, file: String) throws {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels)/1024
    ctx.scaleBy(x: scale, y: scale)
    let tile = roundedTile(CGRect(x: 93, y: 103, width: 838, height: 838), radius: 189)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -9 * scale), blur: 17 * scale, color: ink(1, 20, 25, 0.42))
    ctx.addPath(tile)
    ctx.setFillColor(ink(23, 50, 92))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    ctx.drawLinearGradient(gradient([ink(85, 149, 225), ink(39, 85, 151), ink(18, 40, 79)], [0, 0.48, 1]),
                           start: CGPoint(x: 247, y: 960), end: CGPoint(x: 780, y: 88), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.drawRadialGradient(gradient([ink(154, 198, 250, 0.23), ink(152, 206, 250, 0)], [0, 1]),
                           startCenter: CGPoint(x: 184, y: 895), startRadius: 4,
                           endCenter: CGPoint(x: 184, y: 895), endRadius: 604, options: [])
    ctx.addPath(tile)
    ctx.setStrokeColor(ink(196, 224, 255, 0.28))
    ctx.setLineWidth(6)
    ctx.strokePath()

    ctx.saveGState()
    ctx.translateBy(x: 0, y: -8)
    ctx.setShadow(offset: CGSize(width: 0, height: -7 * scale), blur: 16 * scale, color: ink(4, 26, 32, 0.56))
    glyph(in: ctx, shade: ink(132, 159, 192))
    ctx.restoreGState()
    glyph(in: ctx, shade: ink(235, 244, 255))
    for (x, y, radius): (CGFloat, CGFloat, CGFloat) in [(512, 316, 29), (326, 674, 37), (698, 674, 37)] {
        let socket = CGRect(x: x-radius, y: y-radius, width: 2*radius, height: 2*radius)
        ctx.setFillColor(ink(35, 68, 112))
        ctx.fillEllipse(in: socket)
        if x == 698 {
            ctx.setFillColor(ink(143, 207, 255))
            ctx.fillEllipse(in: socket.insetBy(dx: 8, dy: 8))
        }
    }
    ctx.restoreGState()

    let bitmap = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
}

try render(pixels: 1024, file: "RouteMenuIcon.png")
try render(pixels: 192, file: "RouteMenuPreview.png")
