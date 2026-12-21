import AppKit
import CodexTokenCore

/// Draws the limit pills (LimitPillsLayout, Windows DockPillsMath.Render) as one picture for the menu bar's status
/// item. One item holding the whole strip, like Windows' one window: the pills keep their order and their divider
/// lines, and the menu bar slot does not move when a source has no reading.
enum LimitPillsImage {
    /// The menu bar's height decides the size: Windows' picture is 27.5 units tall (28 at scale 1).
    static func scale(barThickness: CGFloat) -> CGFloat { max(barThickness, 16) / 28 }

    private static func color(_ c: PillRGBA) -> NSColor {
        NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: CGFloat(c.a) / 255)
    }

    private static func font(_ style: LimitPillsLayout.TextStyle, scale: CGFloat) -> NSFont {
        let sizes = LimitPillsLayout.fontSizes(scale: scale)
        switch style {
        case .value: return .systemFont(ofSize: sizes.value, weight: .semibold)
        case .tag, .name: return .systemFont(ofSize: sizes.tag, weight: .semibold)
        case .tagKorean: return .systemFont(ofSize: sizes.tagKorean, weight: .bold)
        }
    }

    static func layout(_ pills: [LimitPill], scale: CGFloat, logo: (PillService) -> NSImage?) -> LimitPillsLayout {
        LimitPillsLayout.make(pills, scale: scale, hasLogo: { logo($0) != nil }) { text, style in
            (text as NSString).size(withAttributes: [.font: font(style, scale: scale)])
        }
    }

    /// The picture at this scale; `logo` gives each service's icon (nil → its name is drawn; default AppIcons.pillLogo).
    static func make(_ pills: [LimitPill], scale: CGFloat, dark: Bool, logo given: ((PillService) -> NSImage?)? = nil) -> NSImage {
        let logo = given ?? { AppIcons.pillLogo($0, dark: dark) }
        let layout = layout(pills, scale: scale, logo: logo)
        let logos = Dictionary(uniqueKeysWithValues: Set(pills.map(\.service)).compactMap { service in logo(service).map { (service, $0) } })
        let image = NSImage(size: NSSize(width: layout.width, height: layout.height), flipped: true) { _ in
            draw(pills, layout: layout, scale: scale, palette: .of(dark: dark), logos: logos)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func draw(_ pills: [LimitPill], layout: LimitPillsLayout, scale: CGFloat, palette: LimitPillPalette, logos: [PillService: NSImage]) {
        for (pill, item) in zip(pills, layout.items) {
            if let divider = item.divider {
                color(palette.divider).setFill()
                divider.fill()
            }
            if let rect = item.logo, let logo = logos[pill.service] {
                logo.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            } else if let at = item.name {
                (pill.name as NSString).draw(at: at, withAttributes: [.font: font(.name, scale: scale), .foregroundColor: color(palette.tag)])
            }

            let shape = NSBezierPath(roundedRect: item.outer, xRadius: layout.radius, yRadius: layout.radius)
            color(palette.track).setFill()
            shape.fill()
            if let fill = item.fill, let used = pill.used {
                NSGraphicsContext.saveGraphicsState()
                shape.addClip()
                NSBezierPath(rect: fill).addClip()
                color(palette.fill(LimitPills.level(used))).setFill()
                shape.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            color(palette.outline).setStroke()
            shape.lineWidth = layout.stroke
            shape.stroke()

            if let tag = pill.tag, let at = item.tag {
                (tag as NSString).draw(at: at, withAttributes: [.font: font(item.tagStyle, scale: scale), .foregroundColor: color(palette.tag)])
            }
            (pill.displayText as NSString).draw(at: item.value, withAttributes: [
                .font: font(.value, scale: scale), .foregroundColor: color(pill.isUnknown ? palette.unknown : palette.value)])

            if let bar = item.bar {
                color(palette.timeTrack).setFill()
                NSBezierPath(roundedRect: bar, xRadius: layout.barRadius, yRadius: layout.barRadius).fill()
                if let gone = item.barFill {
                    color(palette.timeFill).setFill()
                    NSBezierPath(roundedRect: gone, xRadius: layout.barRadius, yRadius: layout.barRadius).fill()
                }
            }
        }
    }

    /// Draft: pills on menu-bar-coloured bands (live-ish readings above, the Windows sample states below), drawn at 2×
    /// like a Retina screen, written to `<prefix>-dark.png` and `<prefix>-light.png`.
    static func renderDraft(rows: [[LimitPill]], barThickness: CGFloat, to prefix: URL) {
        let scale = scale(barThickness: barThickness)
        let margin: CGFloat = 12, split: CGFloat = 6
        for (dark, name) in [(true, "dark"), (false, "light")] {
            let images = rows.map { make($0, scale: scale, dark: dark) }
            let width = (images.map(\.size.width).max() ?? 1) + 2 * margin
            let height = CGFloat(rows.count) * barThickness + CGFloat(max(rows.count - 1, 0)) * split
            let pixels = 2
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * pixels, pixelsHigh: Int(height) * pixels,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = NSSize(width: Int(width), height: Int(height))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(calibratedWhite: 0.47, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            // macOS menu bar colours, dark and light.
            let band = dark ? NSColor(srgbRed: 30 / 255, green: 30 / 255, blue: 32 / 255, alpha: 1)
                : NSColor(srgbRed: 236 / 255, green: 236 / 255, blue: 238 / 255, alpha: 1)
            for (index, image) in images.enumerated() {
                let top = height - CGFloat(index) * (barThickness + split) - barThickness
                band.setFill()
                NSRect(x: 0, y: top, width: width, height: barThickness).fill()
                image.draw(in: NSRect(x: margin, y: top + (barThickness - image.size.height) / 2, width: image.size.width, height: image.size.height))
            }
            NSGraphicsContext.restoreGraphicsState()
            let file = prefix.deletingLastPathComponent().appendingPathComponent(prefix.lastPathComponent + "-\(name).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: file)
        }
    }
}
