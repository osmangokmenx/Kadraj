// Draws the picture behind the icons of the disk image. Usage: swift scripts/make-dmg-background.swift App/Resources/InstallerBackground.jpg
//
// It lies inside the app, so the disk image shows nothing but the app and the folder, even with hidden files visible.
// Finder writes the names in black or white, depending on the Mac's appearance, so the colours stay in the middle.
import AppKit

let size = NSSize(width: 640, height: 520)
// Centres of the two icons. The same numbers are in Config/DiskImage.DS_Store.
let app = CGPoint(x: 176, y: 200), folder = CGPoint(x: 464, y: 200)

func draw(_ context: CGContext) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
    }
    let base = CGGradient(colorsSpace: space, colors: [color(0x7C9CD4), color(0x5F84CC)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(base, start: .zero, end: CGPoint(x: size.width, y: 400), options: .drawsAfterEndLocation)
    func glow(_ hex: Int, _ alpha: CGFloat, _ centre: CGPoint, _ radius: CGFloat) {
        let gradient = CGGradient(colorsSpace: space, colors: [color(hex, alpha), color(hex, 0)] as CFArray, locations: [0, 1])!
        context.drawRadialGradient(gradient, startCenter: centre, startRadius: 0, endCenter: centre, endRadius: radius, options: [])
    }
    glow(0x86B7C9, 0.75, CGPoint(x: 40, y: 20), 380)
    glow(0x4A6FC6, 0.8, CGPoint(x: 620, y: 400), 380)

    context.setLineCap(.round)
    context.setLineJoin(.round)
    // The two corners of the app icon, around the place to drop it.
    let frame = CGRect(x: folder.x - 92, y: folder.y - 86, width: 184, height: 184), arm: CGFloat = 40, bend: CGFloat = 16
    context.setLineWidth(7)
    context.setStrokeColor(color(0xFFFFFF, 0.92))
    context.move(to: CGPoint(x: frame.minX, y: frame.minY + arm))
    context.addArc(tangent1End: CGPoint(x: frame.minX, y: frame.minY), tangent2End: CGPoint(x: frame.minX + arm, y: frame.minY), radius: bend)
    context.addLine(to: CGPoint(x: frame.minX + arm, y: frame.minY))
    context.move(to: CGPoint(x: frame.maxX, y: frame.maxY - arm))
    context.addArc(tangent1End: CGPoint(x: frame.maxX, y: frame.maxY), tangent2End: CGPoint(x: frame.maxX - arm, y: frame.maxY), radius: bend)
    context.addLine(to: CGPoint(x: frame.maxX - arm, y: frame.maxY))
    context.strokePath()

    // Arrow from the app to the folder.
    context.setLineWidth(5)
    context.setStrokeColor(color(0xFFFFFF, 0.92))
    let start = CGPoint(x: 268, y: app.y), tip = CGPoint(x: 342, y: app.y)
    context.move(to: start)
    context.addLine(to: tip)
    context.move(to: CGPoint(x: tip.x - 16, y: tip.y - 16))
    context.addLine(to: tip)
    context.addLine(to: CGPoint(x: tip.x - 16, y: tip.y + 16))
    context.strokePath()
}

// Twice the pixels at 144 dpi: sharp on Retina displays and still 640 points wide.
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
context.translateBy(x: 0, y: size.height * 2)
context.scaleBy(x: 2, y: -2)
draw(context)
bitmap.size = size
try bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
