import AppKit

// Draw directly at the ten standard macOS icon resolutions.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    let rgba = [CGFloat((hex >> 16) & 255)/255, CGFloat((hex >> 8) & 255)/255,
                CGFloat(hex & 255)/255, alpha]
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: rgba)!
}

func icon(_ pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: pixels * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels)/128, y: CGFloat(pixels)/128)
    let rect = CGRect(x: 8, y: 8, width: 112, height: 112)
    let tile = CGPath(roundedRect: rect, cornerWidth: 26, cornerHeight: 26, transform: nil)
    context.setShadow(offset: CGSize(width: 0, height: -1.4), blur: 3, color: color(0x10101e, alpha: 0.45))
    context.addPath(tile); context.setFillColor(color(0x201936)); context.fillPath()
    context.setShadow(offset: .zero, blur: 0, color: nil)
    context.addPath(tile); context.clip()
    func gradient(_ shades: [UInt32], from: CGPoint, to: CGPoint) {
        let g = CGGradient(colorsSpace: space, colors: shades.map { color($0) } as CFArray, locations: nil)!
        context.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    gradient([0x34234e, 0x1b1730, 0x343961], from: CGPoint(x: 25,y: 120), to: CGPoint(x: 92,y: 9))
    // Two faces of one folded band, plus the pale highlight along its leading edge.
    let front = CGMutablePath()
    front.move(to: CGPoint(x: 23, y: 42))
    front.addCurve(to: CGPoint(x: 59,y: 86), control1: CGPoint(x: 36,y: 41), control2: CGPoint(x: 43,y: 65))
    front.addCurve(to: CGPoint(x: 90,y: 84), control1: CGPoint(x: 74,y: 105), control2: CGPoint(x: 89,y: 99))
    front.addCurve(to: CGPoint(x: 68,y: 69), control1: CGPoint(x: 83,y: 94), control2: CGPoint(x: 76,y: 84))
    front.addCurve(to: CGPoint(x: 23,y: 42), control1: CGPoint(x: 54,y: 47), control2: CGPoint(x: 40,y: 31))
    context.saveGState(); context.addPath(front); context.clip()
    gradient([0xfec3b8,0xc69bfe,0x777bfe,0xa9f6ed], from: CGPoint(x: 29,y: 30), to: CGPoint(x: 90,y: 95))
    context.restoreGState()
    let back = CGMutablePath()
    back.move(to: CGPoint(x: 29,y: 41))
    back.addCurve(to: CGPoint(x: 71,y: 47),control1: CGPoint(x: 42,y: 30),control2: CGPoint(x: 56,y: 32))
    back.addCurve(to: CGPoint(x: 104,y: 77),control1: CGPoint(x: 87,y: 64),control2: CGPoint(x: 94,y: 76))
    back.addCurve(to: CGPoint(x: 63,y: 57),control1: CGPoint(x: 92,y: 83),control2: CGPoint(x: 79,y: 75))
    back.addCurve(to: CGPoint(x: 29,y: 41),control1: CGPoint(x: 48,y: 40),control2: CGPoint(x: 40,y: 37))
    context.saveGState();context.addPath(back);context.clip()
    gradient([0x9495ec,0xece3ff,0xaceee6],from: CGPoint(x: 34,y: 35),to: CGPoint(x: 99,y: 82))
    context.restoreGState()
    let spark = CGMutablePath()
    spark.move(to: CGPoint(x:36,y:87));spark.addQuadCurve(to: CGPoint(x:42,y:80),control: CGPoint(x:37,y:81))
    spark.addQuadCurve(to: CGPoint(x:36,y:74),control: CGPoint(x:37,y:79))
    spark.addQuadCurve(to: CGPoint(x:30,y:80),control: CGPoint(x:35,y:79))
    spark.addQuadCurve(to: CGPoint(x:36,y:87),control: CGPoint(x:35,y:81))
    context.addPath(spark);context.setFillColor(color(0xf3d5f8));context.fillPath()
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}
for base in [16,32,128,256,512] {
    for density in [1,2] {
        let suffix = density == 2 ? "@2x" : ""
        let file = "icon_\(base)x\(base)\(suffix).png"
        try icon(base*density).write(to: output.appendingPathComponent(file))
    }
}
