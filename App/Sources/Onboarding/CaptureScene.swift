import KadrajCore
import SwiftUI

/// Shows what the app does instead of describing it: a pointer frames a window, the frame locks, and the picture flies into
/// the corner as a card. Drawn from the time alone, so it is the same on every display and stands still when asked to.
struct CaptureScene: View {
    static let size = CGSize(width: 600, height: 300)
    /// The moment shown to people who prefer less motion.
    private static let still = 2.35
    private static let length = 5.6
    @State private var start = Date()

    var body: some View {
        moment
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A window is framed, captured and kept as a card in the corner.")
    }

    @ViewBuilder private var moment: some View {
        if DS.Motion.reduced {
            SceneMoment(time: Self.still)
        } else {
            SwiftUI.TimelineView(.animation) { context in
                SceneMoment(time: context.date.timeIntervalSince(start).truncatingRemainder(dividingBy: Self.length))
            }
        }
    }
}

private struct SceneMoment: View {
    let time: Double

    private static let window = CGRect(x: 186, y: 64, width: 292, height: 178)
    private static let area = window.insetBy(dx: -16, dy: -14)
    private static let card = CGRect(x: 26, y: 178, width: 146, height: 96)

    /// 0 → 1 between two moments.
    private func part(_ from: Double, _ to: Double) -> Double { ((time - from) / (to - from)).clamped(to: 0...1) }
    private func smooth(_ value: Double) -> Double { value * value * (3 - 2 * value) }
    /// Leaves quickly and settles softly, like the real card.
    private func arrive(_ value: Double) -> Double { 1 - pow(1 - value, 4) }
    private func mix(_ from: CGPoint, _ to: CGPoint, _ value: Double) -> CGPoint { CGPoint(x: from.x + (to.x - from.x) * value, y: from.y + (to.y - from.y) * value) }

    private var draw: Double { smooth(part(0.9, 1.95)) }
    private var lock: Double { part(2.05, 2.3) }
    private var flight: Double { arrive(part(2.45, 3.15)) }
    private var leave: Double { smooth(part(5.0, 5.4)) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            wallpaper
            MiniWindow().frame(width: Self.window.width, height: Self.window.height).offset(x: Self.window.minX, y: Self.window.minY)
            if time > 0.9, time < 2.55 { selection }
            if time > 2.05 { picture }
            pointer
        }
        .frame(width: CaptureScene.size.width, height: CaptureScene.size.height, alignment: .topLeading)
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: [Color(RGBAColor(hex: 0x16264D)), Color(RGBAColor(hex: 0x2C57B8))], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Color(RGBAColor(hex: 0x6FA6FF)).opacity(0.75), .clear], center: UnitPoint(x: 0.9, y: 0.05), startRadius: 0, endRadius: 330)
            RadialGradient(colors: [Color(RGBAColor(hex: 0x5C4FD6)).opacity(0.6), .clear], center: UnitPoint(x: 0.1, y: 1), startRadius: 0, endRadius: 300)
        }
    }

    private var frame: CGRect {
        let area = Self.area
        return CGRect(x: area.minX, y: area.minY, width: max(1, area.width * draw), height: max(1, area.height * draw))
    }

    private var selection: some View {
        // The corners step outside for a moment and lock onto the edge.
        let gap = time < 2.05 ? 2 : 2 + 9 * (1 - arrive(lock)), fade = 1 - part(2.42, 2.55), hole = frame, marks = hole.insetBy(dx: -gap, dy: -gap)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: CaptureScene.size))
                path.addRect(hole)
            }
            .fill(.black.opacity(0.42 * part(0.9, 1.05) * (1 - part(2.05, 2.35))), style: FillStyle(eoFill: true))
            Group {
                FrameCorners(arm: 20, radius: 5).stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                FrameCorners(arm: 20, radius: 5, isSecond: true).stroke(Color(nsColor: DS.Palette.bright), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
            .frame(width: marks.width, height: marks.height).offset(x: marks.minX, y: marks.minY)
            .shadow(color: .black.opacity(0.35), radius: 2)
            .opacity(fade)
        }
    }

    private var picture: some View {
        let from = Self.area, to = Self.card, size = CGSize(width: from.width + (to.width - from.width) * flight, height: from.height + (to.height - from.height) * flight)
        let center = mix(from.center, to.center, flight), shape = RoundedRectangle(cornerRadius: 13 * flight, style: .continuous), scale = max(size.width / from.width, size.height / from.height)
        return ZStack(alignment: .topLeading) {
            wallpaper.frame(width: CaptureScene.size.width, height: CaptureScene.size.height).offset(x: -from.minX, y: -from.minY)
            MiniWindow().frame(width: Self.window.width, height: Self.window.height).offset(x: Self.window.minX - from.minX, y: Self.window.minY - from.minY)
        }
        .frame(width: from.width, height: from.height, alignment: .topLeading)
        .scaleEffect(scale)
        .frame(width: size.width, height: size.height)
        .overlay(Color.white.opacity(0.4 * (1 - part(2.05, 2.4))))
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.5 * flight)))
        .overlay { check }
        .shadow(color: .black.opacity(0.45 * min(1, flight * 3)), radius: 14, y: 8)
        .position(center)
        .offset(x: -190 * leave)
        .opacity(1 - leave)
    }

    /// The card says that it was copied.
    private var check: some View {
        let shown = arrive(part(3.75, 4.05))
        return ZStack {
            Color.black.opacity(0.4 * shown).clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .frame(width: 36, height: 36).background(DS.signature, in: Circle()).scaleEffect(0.5 + 0.5 * shown).opacity(shown)
        }
    }

    private var pointer: some View {
        let area = Self.area, begin = CGPoint(x: area.minX, y: area.minY), end = CGPoint(x: area.maxX, y: area.maxY), rest = CGPoint(x: 96, y: 60), over = CGPoint(x: Self.card.midX + 12, y: Self.card.midY + 8)
        let place = if time < 0.9 { mix(rest, begin, smooth(part(0.25, 0.85))) } else if time < 2.6 { mix(begin, end, draw) } else if time < 4.7 { mix(end, over, smooth(part(2.85, 3.5))) } else { mix(over, rest, smooth(part(4.75, 5.55))) }
        let isDown = time > 0.9 && time < 2.05 || time > 3.62 && time < 3.78
        return Image(systemName: "cursorarrow").font(.system(size: 21, weight: .semibold)).foregroundStyle(.black)
            .background(Image(systemName: "cursorarrow").font(.system(size: 25, weight: .bold)).foregroundStyle(.white))
            .shadow(color: .black.opacity(0.35), radius: 3, y: 2)
            .scaleEffect(isDown ? 0.88 : 1, anchor: .topLeading)
            .position(x: place.x + 8, y: place.y + 11)
    }
}

/// A small window with a chart, drawn in place.
private struct MiniWindow: View {
    private static let bars: [CGFloat] = [0.42, 0.6, 0.5, 0.78, 0.66, 1, 0.84]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ForEach([0xF0605A, 0xF5BE4F, 0x5FC454] as [UInt32], id: \.self) { Circle().fill(Color(RGBAColor(hex: $0))).frame(width: 8, height: 8) }
                Spacer()
            }
            .padding(.horizontal, 10).frame(height: 24).background(Color(white: 0.95))
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(Color(white: 0.2)).frame(width: 74, height: 8)
                Capsule().fill(Color(white: 0.82)).frame(width: 128, height: 6)
                HStack(alignment: .bottom, spacing: 9) {
                    ForEach(Self.bars.indices, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(index == 5 ? AnyShapeStyle(DS.signature) : AnyShapeStyle(Color(RGBAColor(hex: 0xC9D8F7))))
                            .frame(maxWidth: .infinity).frame(height: 88 * Self.bars[index])
                    }
                }
                .frame(height: 90, alignment: .bottom).padding(.top, 4)
            }
            .padding(14)
            Spacer(minLength: 0)
        }
        .background(.white)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
    }
}
