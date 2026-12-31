import AppKit

// Draw the same mark at each native icon size, without raster upscaling.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ hex: Int) -> CGColor {
    CGColor(colorSpace: space, components: [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 } + [1])!
}
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let pixels = size * scale
        let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let factor = CGFloat(pixels) / 1024
        c.scaleBy(x: factor, y: factor)
        func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
            CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        func gradient(_ first: Int, _ last: Int) {
            let colors = [rgb(first), rgb(last)] as CFArray
            let g = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
            c.drawLinearGradient(g, start: CGPoint(x: 170, y: 930), end: CGPoint(x: 820, y: 90),
                                 options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        let tile = rounded(CGRect(x: 100,y: 100,width: 824,height: 824), 195)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0,height: -14 * factor), blur: 27 * factor,
                    color: rgb(0x1e1848).copy(alpha: 0.32))
        c.addPath(tile)
        c.setFillColor(rgb(0x3926AC))
        c.fillPath()
        c.restoreGState()
        c.addPath(tile)
        c.clip()
        gradient(0x968BFF, 0x3620C0)
        c.addPath(tile)
        c.setLineWidth(10)
        c.setStrokeColor(rgb(0xFFFFFF).copy(alpha: 0.24)!)
        c.strokePath()
        // Offset speech bubbles, one for each side of the conversation.
        c.setFillColor(rgb(0x61F2D5))
        c.addPath(rounded(CGRect(x: 352,y: 290,width: 462,height: 357),108))
        c.move(to: CGPoint(x: 590,y: 310))
        c.addLine(to: CGPoint(x: 727,y: 218))
        c.addLine(to: CGPoint(x: 727,y: 310))
        c.closePath()
        c.fillPath(using: .winding)
        c.setFillColor(rgb(0xFFFFFF))
        c.addPath(rounded(CGRect(x: 211,y: 382,width: 533,height: 379),124))
        c.move(to: CGPoint(x: 301,y: 400))
        c.addLine(to: CGPoint(x: 301,y: 301))
        c.addLine(to: CGPoint(x: 449,y: 400))
        c.closePath()
        c.fillPath(using: .winding)
        for (i, height) in [92,201,130,238,95].enumerated() {
            let width: CGFloat = pixels < 48 ? 52 : 45
            c.addPath(rounded(CGRect(x: 477 + CGFloat(i - 2) * 78 - width / 2,
                                     y: 571 - CGFloat(height)/2, width: width, height: CGFloat(height)),width / 2))
        }
        c.setFillColor(rgb(0x5235D9))
        c.fillPath()
        let bitmap = NSBitmapImageRep(cgImage: c.makeImage()!)
        let file = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(file))
    }
}
