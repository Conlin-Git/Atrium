// 生成 Atrium 应用图标：
// 深夜蓝圆角底板 + 香槟金古典拱门（Atrium，中庭）+ 门内透出的暖光与三级台阶，
// 寓意「推开一扇门，各个工具房间都从这里进入」。
// 用法：swift scripts/make-icon.swift Resources/AppIcon.icns
import AppKit

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// 拱门形状：底边 y0、顶部半圆，坐标为 1024 画布、左下原点。
func arch(centerX: CGFloat, bottom y0: CGFloat, width w: CGFloat, springY: CGFloat, px: CGFloat) -> NSBezierPath {
    let r = w / 2
    let path = NSBezierPath()
    path.move(to: NSPoint(x: (centerX - r) * px, y: y0 * px))
    path.line(to: NSPoint(x: (centerX - r) * px, y: springY * px))
    path.appendArc(withCenter: NSPoint(x: centerX * px, y: springY * px), radius: r * px,
                   startAngle: 180, endAngle: 0, clockwise: true)
    path.line(to: NSPoint(x: (centerX + r) * px, y: y0 * px))
    path.close()
    return path
}

func render(_ size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
    let px = size / 1024
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x * px, y: y * px, width: w * px, height: h * px)
    }

    // 底板：macOS 图标网格（1024 画布中 824 底板），深夜蓝渐变 + 柔和投影
    let tile = NSBezierPath(roundedRect: r(100, 100, 824, 824), xRadius: 185 * px, yRadius: 185 * px)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -12 * px)
    shadow.shadowBlurRadius = 30 * px
    shadow.shadowColor = rgb(0x000000, 0.28)
    shadow.set()
    rgb(0x101828).setFill()
    tile.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    NSGradient(colors: [rgb(0x22305A), rgb(0x141B33), rgb(0x0B1022)], atLocations: [0, 0.55, 1],
               colorSpace: .sRGB)!.draw(in: tile, angle: -90)
    // 顶部一道细高光，增加玻璃质感
    NSGradient(colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)])!.draw(in: r(100, 700, 824, 224), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // 拱门外框：香槟金
    let cx: CGFloat = 512
    let outer = arch(centerX: cx, bottom: 268, width: 424, springY: 560, px: px)
    let inner = arch(centerX: cx, bottom: 268, width: 316, springY: 560, px: px)
    let frame = NSBezierPath()
    frame.append(outer)
    frame.append(inner.reversed)
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowOffset = .zero
    glow.shadowBlurRadius = 40 * px
    glow.shadowColor = rgb(0xE8C27A, 0.35)
    glow.set()
    rgb(0xC9A35F).setFill()
    frame.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [rgb(0xF7E3B5), rgb(0xD8B26E), rgb(0xA77D3C)], atLocations: [0, 0.5, 1],
               colorSpace: .sRGB)!.draw(in: frame, angle: -90)
    // 拱心石
    let key = NSBezierPath()
    key.move(to: NSPoint(x: (cx - 26) * px, y: 770 * px))
    key.line(to: NSPoint(x: (cx + 26) * px, y: 770 * px))
    key.line(to: NSPoint(x: (cx + 18) * px, y: 714 * px))
    key.line(to: NSPoint(x: (cx - 18) * px, y: 714 * px))
    key.close()
    NSGradient(colors: [rgb(0xFFF1CF), rgb(0xD9B373)])!.draw(in: key, angle: -90)

    // 门内暖光：上亮下暖
    NSGradient(colors: [rgb(0xFFF6E0), rgb(0xFBDDA2), rgb(0xE9AE5E)], atLocations: [0, 0.55, 1],
               colorSpace: .sRGB)!.draw(in: inner, angle: -90)
    // 门内的远景台阶，营造纵深
    NSGraphicsContext.saveGraphicsState()
    inner.addClip()
    let steps: [(CGFloat, CGFloat, CGFloat)] = [(268, 316, 0.20), (300, 250, 0.14), (326, 190, 0.09)]
    for (y, w, a) in steps {
        rgb(0x8A5A22, a).setFill()
        NSBezierPath(rect: r(cx - w / 2, y, w, 26)).fill()
    }
    // 门内中央一点星光
    let star = NSBezierPath()
    let sc = NSPoint(x: cx * px, y: 548 * px)
    let long: CGFloat = 46 * px, short: CGFloat = 9 * px
    for i in 0..<8 {
        let angle = CGFloat(i) * .pi / 4 + .pi / 2
        let len = i % 2 == 0 ? long : short
        let point = NSPoint(x: sc.x + cos(angle) * len, y: sc.y + sin(angle) * len)
        i == 0 ? star.move(to: point) : star.line(to: point)
    }
    star.close()
    NSGraphicsContext.saveGraphicsState()
    let starGlow = NSShadow()
    starGlow.shadowBlurRadius = 24 * px
    starGlow.shadowColor = rgb(0xFFFFFF, 0.9)
    starGlow.set()
    NSColor.white.setFill()
    star.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()

    // 地面：一条金色地平线，拱门立于其上
    let floor = NSBezierPath(roundedRect: r(272, 250, 480, 18), xRadius: 9 * px, yRadius: 9 * px)
    NSGraphicsContext.saveGraphicsState()
    let floorGlow = NSShadow()
    floorGlow.shadowBlurRadius = 28 * px
    floorGlow.shadowColor = rgb(0xF2C57E, 0.55)
    floorGlow.set()
    rgb(0xE9C98A, 0.6).setFill()
    NSBezierPath(roundedRect: r(372, 254, 280, 10), xRadius: 5 * px, yRadius: 5 * px).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [rgb(0xC9A35F, 0), rgb(0xE9C98A), rgb(0xC9A35F, 0)], atLocations: [0, 0.5, 1],
               colorSpace: .sRGB)!.draw(in: floor, angle: 0)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let output = CommandLine.arguments.dropFirst().first ?? "Resources/AppIcon.icns"
let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Atrium-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        let data = render(CGFloat(base * scale)).representation(using: .png, properties: [:])!
        try data.write(to: iconset.appendingPathComponent(name))
    }
}
let png = URL(fileURLWithPath: output).deletingPathExtension().appendingPathExtension("png")
try render(1024).representation(using: .png, properties: [:])!.write(to: png)
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconset.path, "-o", output]
try process.run()
process.waitUntilExit()
try? fm.removeItem(at: iconset)
print("已生成 \(output) 与 \(png.path)")
