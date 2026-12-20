import AppKit

// 只维护一份矢量原稿。网页与侧栏使用满版，Dock 另留系统图标的光学边距。
// 每档从矢量源直接绘制，避免连续缩放导致小尺寸波纹模糊。
let root = URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
// 默认读取发布版图标。设计构建可额外传入同一几何标志的其他配色。
let source = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "Resources/Islet.svg"
guard let mark = NSImage(contentsOfFile:source) else {
    fatalError("无法加载 \(source)")
}
func draw(_ size:Int, inset:CGFloat, file:URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,
                               samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
                               bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let margin = CGFloat(size) * inset
    let bounds = NSRect(x:0,y:0,width:size,height:size).insetBy(dx:margin,dy:margin)
    mark.draw(in:bounds)
    try rep.representation(using:.png,properties:[:])!.write(to:file)
}
for dimension in [16,32,128,256,512] {
    for scale in [1,2] {
        let name = "icon_\(dimension)x\(dimension)" + (scale == 2 ? "@2x" : "") + ".png"
        try draw(dimension*scale,inset:0.09,file:root.appendingPathComponent(name))
    }
}
if CommandLine.arguments.count > 2 {
    try draw(1024,inset:0,file:URL(fileURLWithPath:CommandLine.arguments[2]))
}
