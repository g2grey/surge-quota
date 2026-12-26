// Generate the complete iconset from vector paths. No external assets or fonts.
import AppKit
import Foundation

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

func draw(size: Int, url: URL) throws {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.coderInvalidValue) }
    ctx.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
    func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8) & 255)/255,
                blue: CGFloat(hex & 255)/255, alpha: alpha)
    }
    let tile = CGPath(roundedRect: CGRect(x: 92, y: 92, width: 840, height: 840),
                      cornerWidth: 200, cornerHeight: 200, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 32, color: color(0x04132B, 0.35))
    ctx.addPath(tile)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.clip()
    if let gradient = CGGradient(colorsSpace: space,
        colors: [color(0x1D81A0), color(0x103E69), color(0x111D39)] as CFArray, locations: [0,0.48,1]) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 210,y: 920), end: CGPoint(x: 710,y: 108), options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
    }
    ctx.setLineCap(.round)
    func stroke(_ x: CGFloat, _ y: CGFloat, _ xx: CGFloat, _ yy: CGFloat, _ width: CGFloat, _ c: CGColor) {
        ctx.setLineWidth(width)
        ctx.setStrokeColor(c)
        ctx.move(to: CGPoint(x:x,y:y))
        ctx.addLine(to: CGPoint(x:xx,y:yy))
        ctx.strokePath()
    }
    for (i, end) in [692.0, 408.0, 592.0].enumerated() {
        let y = 690.0 - CGFloat(i) * 178
        stroke(273,y,751,y,89,color(0xAEDDF4,0.24))
        stroke(273,y,end,y,89,color(i == 1 ? 0xFFBC63 : 0x62F1CD))
    }
    let w: CGFloat = size < 64 ? 48 : 32
    stroke(524,233,524,791,w+24,color(0x102E4C,0.55))
    stroke(524,233,524,791,w,color(0xFFFFFF))
    guard let image = ctx.makeImage(),
          let png = NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])
    else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: url)
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1,2] {
        let name = "icon_\(points)x\(points)" + (scale == 2 ? "@2x.png" : ".png")
        try draw(size: points*scale, url: folder.appendingPathComponent(name))
    }
}
