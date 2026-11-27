// Draws the app icon and writes every macOS AppIcon slot plus Contents.json.
// Usage: swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
//
// Pure CoreGraphics paths: SF Symbols may not be used in app icons (SF Symbols license).
// Each size is rendered from the vector paths (not downscaled), and the bars are
// dropped at 16/32 px where they would turn to mush.
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "App/Assets.xcassets/AppIcon.appiconset")

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Draws in a 1024-unit coordinate space (origin bottom-left), scaled to `pixels`.
func render(pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    ctx.setShouldAntialias(true)
    let small = pixels <= 32

    // Rounded square on Apple's macOS grid: 824pt body centred on the 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Soft drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, alpha: 0.30))
    ctx.addPath(shape); ctx.setFillColor(color(0x4F46E5)); ctx.fillPath()
    ctx.restoreGState()

    // Blue (top) → indigo (bottom) gradient.
    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [color(0x3B82F6), color(0x4F46E5)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Artwork (cloud + bars) is laid out around this point; when small the cloud alone is centred.
    let dx: CGFloat = small ? 95 : -28, dy: CGFloat = -20
    let s: CGFloat = small ? 1.12 : 1
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 410 + (x - 410) * s + dx, y: 470 + (y - 470) * s + dy) }
    func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> CGRect {
        CGRect(origin: p(cx - r, cy - r), size: CGSize(width: 2 * r * s, height: 2 * r * s))
    }

    // Cloud: three circles whose bottoms sit on y=380, joined by a flat base between the outer centres.
    let cloud = CGMutablePath()
    cloud.addEllipse(in: circle(327, 475, 95))
    cloud.addEllipse(in: circle(448, 560, 130))
    cloud.addEllipse(in: circle(560, 470, 90))
    cloud.addRect(CGRect(origin: p(327, 380), size: CGSize(width: (560 - 327) * s, height: 95 * s)))
    ctx.addPath(cloud)
    ctx.setFillColor(color(0xFFFFFF))
    ctx.fillPath(using: .winding)

    // Status bars ▂▄▆, bottoms aligned with the cloud base.
    if !small {
        ctx.setFillColor(color(0xFFFFFF, alpha: 0.85))
        for (i, h) in [CGFloat(90), 160, 230].enumerated() {
            let bar = CGRect(x: 682 + CGFloat(i) * 62 + dx, y: 380 + dy, width: 42, height: h)
            ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 21, cornerHeight: 21, transform: nil))
        }
        ctx.fillPath()
    }

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try render(pixels: size * scale).write(to: outDir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let info = ["author": "xcode", "version": 1] as [String: Any]
func writeJSON(_ object: Any, to url: URL) throws {
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
try writeJSON(["images": images, "info": info], to: outDir.appendingPathComponent("Contents.json"))
try writeJSON(["info": info], to: outDir.deletingLastPathComponent().appendingPathComponent("Contents.json"))
print("✓ wrote \(images.count) icons to \(outDir.path)")
