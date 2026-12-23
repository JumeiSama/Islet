// 为 Finder 的图标视图生成两档原生分辨率。文字和箭头直接按矢量绘制，
// 图标留给 Finder 渲染，确保拖动目标与画面一致，且无需控制用户的访达。
import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let width = 620, height = 354
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
    NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}

func background(scale: Int) throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    // 指定逻辑尺寸后，AppKit 用相同的点坐标绘制 1x 和 2x，合并成 TIFF 时不会错位。
    bitmap.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let paper = NSGradient(starting: color(250, 252, 253), ending: color(229, 243, 244))!
    paper.draw(in: NSRect(origin: .zero, size: bitmap.size), angle: -90)
    func label(_ value: String, fromTop y: CGFloat, size: CGFloat, bold: Bool = false) {
        let text = NSAttributedString(string: value, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
            .foregroundColor: bold ? color(21, 45, 62) : color(56, 84, 96)
        ])
        let box = text.size()
        text.draw(at: NSPoint(x: ((CGFloat(width) - box.width) / 2).rounded(),
                              y: (CGFloat(height) - y - box.height / 2).rounded()))
    }
    label("将 Islet 拖到「应用程序」", fromTop: 50, size: 22, bold: true)
    // 中心高度与脚本里两个图标的 Iloc 坐标相同。在下方留足文件名与辅助功能大字号的空间。
    let center = CGFloat(height - 162)
    let arrow = NSBezierPath()
    arrow.lineWidth = 4
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 278, y: center))
    arrow.line(to: NSPoint(x: 342, y: center))
    arrow.move(to: NSPoint(x: 327, y: center + 15))
    arrow.line(to: NSPoint(x: 342, y: center))
    arrow.line(to: NSPoint(x: 327, y: center - 15))
    color(0, 108, 116).setStroke()
    arrow.stroke()
    label("复制完成后，推出此磁盘，再从「应用程序」打开 Islet。", fromTop: 309, size: 14)
    let filename = scale == 1 ? "install.png" : "install@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(filename))
}
try background(scale: 1)
try background(scale: 2)
