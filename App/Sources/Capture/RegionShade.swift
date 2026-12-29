import AppKit
import KadrajCore
import SwiftUI

/// Darkens everything around a region that is being captured. It ignores the mouse and is never part of the result.
final class RegionShade {
    private let panel = FloatingPanel(level: NSWindow.Level(NSWindow.Level.statusBar.rawValue - 1))
    private let shades = (0..<4).map { _ in CALayer() }
    private let outline = CALayer()
    /// The corner marks of the app, just outside the region.
    private let corners = [CAShapeLayer(), CAShapeLayer()]
    private var region: CGRect

    init(around rect: CGRect) {
        region = rect
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.allowsKey = false
        let view = NSView()
        view.wantsLayer = true
        for shade in shades {
            shade.backgroundColor = NSColor.black.withAlphaComponent(DS.highContrast ? 0.65 : 0.45).cgColor
            view.layer?.addSublayer(shade)
        }
        outline.borderWidth = 1
        view.layer?.addSublayer(outline)
        for corner in corners {
            corner.fillColor = nil
            corner.lineWidth = 4
            corner.lineCap = .round
            corner.lineJoin = .round
            // Shapes are described from the top.
            corner.isGeometryFlipped = true
            view.layer?.addSublayer(corner)
        }
        panel.contentView = view
        setPaused(false)
        layout()
    }

    private func layout() {
        let overlap = { (screen: NSScreen) in let part = screen.frame.intersection(self.region); return part.isNull ? 0 : part.width * part.height }
        guard let screen = NSScreen.screens.max(by: { overlap($0) < overlap($1) }) else { return }
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let local = region.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY), visible = local.intersection(bounds)
        let hole = visible.isNull ? .zero : visible
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shades[0].frame = CGRect(x: 0, y: hole.maxY, width: bounds.width, height: bounds.height - hole.maxY)
        shades[1].frame = CGRect(x: 0, y: 0, width: bounds.width, height: hole.minY)
        shades[2].frame = CGRect(x: 0, y: hole.minY, width: hole.minX, height: hole.height)
        shades[3].frame = CGRect(x: hole.maxX, y: hole.minY, width: bounds.width - hole.maxX, height: hole.height)
        outline.frame = local.insetBy(dx: -1, dy: -1)
        for (index, corner) in corners.enumerated() {
            corner.frame = local.insetBy(dx: -3, dy: -3)
            corner.path = FrameCorners(arm: 22, radius: 5, isSecond: index == 1).path(in: corner.bounds).cgPath
        }
        CATransaction.commit()
    }

    /// Follows a window that is being recorded.
    func move(to rect: CGRect) {
        guard rect != region else { return }
        region = rect
        layout()
    }

    func setPaused(_ paused: Bool) {
        outline.borderColor = (paused ? NSColor.systemYellow : NSColor.white).withAlphaComponent(0.35).cgColor
        corners[0].strokeColor = (paused ? NSColor.systemYellow : NSColor.white).cgColor
        corners[1].strokeColor = (paused ? NSColor.systemYellow : DS.Palette.bright).cgColor
    }
    func show() { panel.present() }
    func close() { panel.close() }
    /// The darkened parts in screen coordinates, for tests.
    var shaded: [CGRect] { shades.map { $0.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY) } }
}
