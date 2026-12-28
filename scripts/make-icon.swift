// Draws the app icon: two corner pieces that close into a frame. Usage: swift scripts/make-icon.swift <appiconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func corner(_ size: CGFloat, thickness: CGFloat, radius: CGFloat) -> CGPath {
    // An L with its outer corner at the top left (bottom-left origin).
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: thickness * 0.35))
    path.addLine(to: CGPoint(x: 0, y: size - radius))
    path.addQuadCurve(to: CGPoint(x: radius, y: size), control: CGPoint(x: 0, y: size))
    path.addLine(to: CGPoint(x: size - thickness * 0.35, y: size))
    path.addArc(tangent1End: CGPoint(x: size, y: size), tangent2End: CGPoint(x: size, y: size - thickness / 2), radius: thickness * 0.35)
    path.addLine(to: CGPoint(x: size, y: size - thickness * 0.65))
    path.addArc(tangent1End: CGPoint(x: size, y: size - thickness), tangent2End: CGPoint(x: size - thickness, y: size - thickness), radius: thickness * 0.35)
    path.addLine(to: CGPoint(x: thickness + radius * 0.35, y: size - thickness))
    path.addQuadCurve(to: CGPoint(x: thickness, y: size - thickness - radius * 0.35), control: CGPoint(x: thickness, y: size - thickness))
    path.addLine(to: CGPoint(x: thickness, y: thickness * 0.35))
    path.addArc(tangent1End: CGPoint(x: thickness, y: 0), tangent2End: CGPoint(x: thickness / 2, y: 0), radius: thickness * 0.35)
    path.addLine(to: CGPoint(x: thickness * 0.35, y: 0))
    path.addArc(tangent1End: .zero, tangent2End: CGPoint(x: 0, y: thickness), radius: thickness * 0.35)
    path.closeSubpath()
    return path
}

func draw(_ pixels: Int) -> CGImage? {
    let s = CGFloat(pixels), space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let plate = CGRect(x: s * 0.0977, y: s * 0.0977, width: s * 0.8046, height: s * 0.8046)
    let shape = CGPath(roundedRect: plate, cornerWidth: s * 0.185, cornerHeight: s * 0.185, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.024, color: CGColor(gray: 0, alpha: 0.35))
    c.addPath(shape); c.setFillColor(color(0x16181D)); c.fillPath()
    c.restoreGState()
    c.saveGState()
    c.addPath(shape); c.clip()
    let base = CGGradient(colorsSpace: space, colors: [color(0x343946), color(0x14161B)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(base, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [color(0x3B82F6).copy(alpha: 0.38)!, color(0x3B82F6).copy(alpha: 0)!] as CFArray, locations: [0, 1])!
    c.drawRadialGradient(glow, startCenter: CGPoint(x: s * 0.6, y: s * 0.4), startRadius: 0, endCenter: CGPoint(x: s * 0.6, y: s * 0.4), endRadius: s * 0.42, options: [])
    c.restoreGState()

    let size = s * 0.36, thickness = s * 0.088, radius = s * 0.075
    let path = corner(size, thickness: thickness, radius: radius)
    func piece(_ transform: CGAffineTransform, _ top: UInt32, _ bottom: UInt32) {
        var t = transform
        guard let placed = path.copy(using: &t) else { return }
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: CGColor(gray: 0, alpha: 0.45))
        c.addPath(placed); c.setFillColor(color(bottom)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(placed); c.clip()
        let box = placed.boundingBox
        let gradient = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
        c.restoreGState()
    }
    piece(CGAffineTransform(translationX: s * 0.245, y: s * 0.395), 0xFFFBF4, 0xE9E0D3)
    piece(CGAffineTransform(translationX: s * 0.755, y: s * 0.605).rotated(by: .pi), 0x2563EB, 0x6BA6FF)
    return c.makeImage()
}

var entries: [String] = []
for point in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(point)@\(scale)x.png"
        guard let image = draw(point * scale), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fatalError("render") }
        try data.write(to: folder.appending(path: name))
        entries.append("    { \"filename\" : \"\(name)\", \"idiom\" : \"mac\", \"scale\" : \"\(scale)x\", \"size\" : \"\(point)x\(point)\" }")
    }
}
try "{\n  \"images\" : [\n\(entries.joined(separator: ",\n"))\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n".write(to: folder.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
