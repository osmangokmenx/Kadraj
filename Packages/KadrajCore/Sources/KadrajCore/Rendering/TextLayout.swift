import AppKit

/// Text attributes shared by the renderer and the inline editor so both lay out identically.
public enum TextLayout {
    public static func font(_ style: TextStyle, size: CGFloat) -> NSFont {
        func system(_ design: NSFontDescriptor.SystemDesign, _ weight: NSFont.Weight) -> NSFont {
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        }
        switch style {
        case .plain: return system(.default, .semibold)
        case .label: return system(.default, .semibold)
        case .outlined: return system(.rounded, .heavy)
        case .serif: return system(.serif, .medium)
        case .mono: return system(.monospaced, .medium)
        }
    }

    public static func padding(_ style: AnnotationStyle) -> CGSize {
        switch style.text {
        case .label, .mono: CGSize(width: style.fontSize * 0.45, height: style.fontSize * 0.22)
        default: CGSize(width: style.fontSize * 0.08, height: style.fontSize * 0.04)
        }
    }

    public static func textColor(_ style: AnnotationStyle) -> RGBAColor {
        style.text == .label || style.text == .mono ? style.color.contrasting : style.color
    }

    public static func attributes(_ style: AnnotationStyle) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch style.alignment {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: font(style.text, size: style.fontSize), .paragraphStyle: paragraph,
            .foregroundColor: NSColor(cgColor: textColor(style).cgColor) ?? .black
        ]
    }

    /// Box size including padding. `width` limits the box when the text wraps.
    public static func measure(_ string: String, style: AnnotationStyle, width: CGFloat?) -> CGSize {
        let pad = padding(style)
        // A trailing newline has no height of its own, so measure it with a placeholder.
        let text = string.isEmpty || string.hasSuffix("\n") ? string + " " : string
        let limit = width.map { max(1, $0 - pad.width * 2) } ?? .greatestFiniteMagnitude
        let bounds = NSAttributedString(string: text, attributes: attributes(style)).boundingRect(
            with: CGSize(width: limit, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return CGSize(width: width ?? (ceil(bounds.width) + 2 + pad.width * 2), height: ceil(bounds.height) + pad.height * 2)
    }

    /// Re-measures a text item after its string, style or width changed. The top-left corner stays put.
    public static func fit(_ annotation: inout Annotation) {
        guard case .text(var content) = annotation.shape else { return }
        let old = content.rect
        let size = measure(content.string, style: annotation.style, width: content.wraps ? old.width : nil)
        var origin = old.origin
        if !content.wraps, old.width > 0 {
            switch annotation.style.alignment {
            case .leading: break
            case .center: origin.x = old.midX - size.width / 2
            case .trailing: origin.x = old.maxX - size.width
            }
        }
        content.rect = CGRect(origin: origin, size: size)
        if annotation.rotation != 0 {
            let before = old.origin.rotated(by: annotation.rotation, around: old.center)
            let after = content.rect.origin.rotated(by: annotation.rotation, around: content.rect.center)
            content.rect = content.rect.offsetBy(dx: before.x - after.x, dy: before.y - after.y)
        }
        annotation.shape = .text(content)
    }
}
