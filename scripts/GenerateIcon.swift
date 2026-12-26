import AppKit

// Design in a 1024-point square, with the origin at the lower left.
func render(pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                           bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    canvas.scaleBy(x: scale, y: scale)

    func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
        let components = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
        return CGColor(colorSpace: space, components: components + [alpha])!
    }

    func paint(_ path: CGPath, _ colors: [Int], from: CGPoint, to: CGPoint, base: Int? = nil) {
        canvas.saveGState()
        if base != nil { canvas.translateBy(x: 0, y: -10) }
        canvas.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale,
                         color: color(0x00081c, 0.55))
        canvas.addPath(path)
        canvas.setFillColor(color(base ?? colors.last!))
        canvas.fillPath(using: .evenOdd)
        canvas.restoreGState()

        canvas.saveGState()
        canvas.addPath(path)
        canvas.clip(using: .evenOdd)
        let gradient = CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!
        canvas.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        canvas.addPath(path)
        canvas.setStrokeColor(color(0xffffff, 0.33))
        canvas.setLineWidth(5)
        canvas.strokePath()
        canvas.restoreGState()
    }

    // Repeat one continuous corner. Open the margins slightly less for tiny icons.
    let tile = CGMutablePath()
    let extent: CGFloat = pixels <= 32 ? 448 : 412
    tile.move(to: CGPoint(x: 512, y: 512 + extent))
    for corner in 0..<4 {
        let transform = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: -.pi / 2 * CGFloat(corner)).scaledBy(x: extent / 412, y: extent / 412)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(transform) }
        tile.addLine(to: point(134, 412))
        tile.addCurve(to: point(348, 348), control1: point(258, 412), control2: point(303, 393))
        tile.addCurve(to: point(412, 134), control1: point(393, 303), control2: point(412, 258))
        tile.addLine(to: point(412, 0))
    }
    tile.closeSubpath()
    paint(tile, [0x355076, 0x142746, 0x09142c, 0x0d1e3a], from: CGPoint(x: 475, y: 924),
          to: CGPoint(x: 549, y: 100))

    let light = CGGradient(colorsSpace: space, colors: [color(0x19dccf, 0.22), color(0x19dccf, 0)] as CFArray,
                           locations: nil)!
    let source = CGPoint(x: 604, y: 685)
    canvas.saveGState()
    canvas.addPath(tile)
    canvas.clip()
    canvas.drawRadialGradient(light, startCenter: source, startRadius: 0, endCenter: source, endRadius: 325, options: [])
    canvas.restoreGState()

    let pivot = CGPoint(x: 512, y: 478)
    let compact = pixels <= 32
    let radius: CGFloat = compact ? 278 : 260
    func arc(_ start: CGFloat, _ end: CGFloat) -> CGPath {
        let curve = CGMutablePath()
        curve.addArc(center: pivot, radius: radius, startAngle: start * .pi / 180,
                     endAngle: end * .pi / 180, clockwise: true)
        return curve.copy(strokingWithWidth: compact ? 106 : 88, lineCap: .round, lineJoin: .round, miterLimit: 0)
    }
    paint(arc(222, compact ? 69 : 63), [0x2780ff, 0x14d4ff, 0x77ffca],
          from: CGPoint(x: 303, y: 282), to: CGPoint(x: 580, y: 758), base: 0x136cba)
    paint(arc(compact ? 5 : 11, -42), [0x46b4d7, 0x2262ac],
          from: CGPoint(x: 795, y: 570), to: CGPoint(x: 701, y: 262), base: 0x133f7a)

    // A single tapered pointer with a cut-out bearing.
    let pointer = CGMutablePath()
    let hub: CGFloat = compact ? 101 : 89
    let tip: CGFloat = compact ? 370 : 356
    let angle = acos(hub / tip)
    pointer.addArc(center: .zero, radius: hub, startAngle: angle, endAngle: 2 * .pi - angle, clockwise: false)
    pointer.addLine(to: CGPoint(x: tip, y: -8))
    pointer.addQuadCurve(to: CGPoint(x: tip, y: 8), control: CGPoint(x: tip + 22, y: 0))
    pointer.closeSubpath()
    let hole: CGFloat = compact ? 44 : 35
    pointer.addEllipse(in: CGRect(x: -hole, y: -hole, width: 2 * hole, height: 2 * hole))
    var rotation = CGAffineTransform(translationX: pivot.x, y: pivot.y).rotated(by: 37 * .pi / 180)
    paint(pointer.copy(using: &rotation)!, [0xe4fff7, 0x69ffcf, 0x0bc5de],
          from: CGPoint(x: 663, y: 681), to: CGPoint(x: 550, y: 391), base: 0x0888a7)

    let image = NSBitmapImageRep(cgImage: canvas.makeImage()!)
    return image.representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count == 2 else {
    fatalError("Usage: GenerateIcon.swift <output.iconset>")
}
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try render(pixels: size * scale).write(to: output.appendingPathComponent(name))
    }
}
