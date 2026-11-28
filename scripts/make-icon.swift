// MuseListens のアプリアイコンを描く。
//   swift scripts/make-icon.swift   → Resources/AppIcon.icns と docs/icon.png を作り直す
// 図柄: 白い小文字の m（Muse の頭文字）と、右上の2本の音の輪（コーラル＝声、ティール＝機械音）。
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let navy = CGColor(red: 0x1F / 255, green: 0x2A / 255, blue: 0x44 / 255, alpha: 1)
let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
let coral = CGColor(red: 0xF0 / 255, green: 0x8A / 255, blue: 0x5D / 255, alpha: 1)
let teal = CGColor(red: 0x4F / 255, green: 0xB3 / 255, blue: 0xA9 / 255, alpha: 1)

/// 中心 c・半径 r の円弧を折れ線で近似した点列（角度はラジアン、y は下向き）。
func arc(_ c: CGPoint, _ r: CGFloat, from a0: CGFloat, to a1: CGFloat, steps: Int = 48) -> [CGPoint] {
    (0...steps).map { i in
        let t = a0 + (a1 - a0) * CGFloat(i) / CGFloat(steps)
        return CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t))
    }
}

func stroke(_ ctx: CGContext, _ pts: [CGPoint], width: CGFloat, color: CGColor) {
    ctx.beginPath()
    ctx.addLines(between: pts)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()
}

/// 1024 基準の図柄を size ピクセルで描く。
func render(size: Int) -> CGImage {
    let s = CGFloat(size) / 1024
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: s, y: -s)  // 1024 基準・y 下向き

    // macOS のアイコン枠（1024 のうち 824 角、角丸 185）
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    ctx.addPath(CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil))
    ctx.setFillColor(navy); ctx.fillPath()

    // 図柄は 130 角のタイル座標で設計し、枠に合わせて拡大する（重心を中央へ寄せる）
    let k: CGFloat = 824 / 130
    ctx.translateBy(x: 100 - 10 * k, y: 100 + 6 * k)
    ctx.scaleBy(x: k, y: k)

    let m1 = [CGPoint(x: 32, y: 100)] + arc(CGPoint(x: 49, y: 72), 17, from: .pi, to: 2 * .pi) + [CGPoint(x: 66, y: 100)]
    let m2 = arc(CGPoint(x: 83, y: 72), 17, from: .pi, to: 2 * .pi) + [CGPoint(x: 100, y: 100)]
    stroke(ctx, m1, width: 9, color: white)
    stroke(ctx, m2, width: 9, color: white)
    stroke(ctx, arc(CGPoint(x: 94, y: 42), 14, from: -.pi / 2, to: 0), width: 5, color: coral)
    stroke(ctx, arc(CGPoint(x: 94, y: 42), 26, from: -.pi / 2, to: 0), width: 5, color: teal)
    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("..").standardized
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    writePNG(render(size: base), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(render(size: base * 2), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
writePNG(render(size: 512), root.appendingPathComponent("docs/icon.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote Resources/AppIcon.icns, docs/icon.png" : "iconutil failed")
