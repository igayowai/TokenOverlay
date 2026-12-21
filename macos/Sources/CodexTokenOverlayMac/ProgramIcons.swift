import AppKit
import CodexTokenCore

/// Program images for the CPU lines. Only app paths have an open-ended key space.
enum ProgramIcons {
    private typealias Mark = CpuTop.ProgramIcon.Mark
    private static let apps: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()
    private static var marks: [Mark: NSImage] = [:]

    static func image(for icon: CpuTop.ProgramIcon) -> NSImage {
        switch icon {
        case .app(let path):
            if let image = apps.object(forKey: path as NSString) { return image }
            let image = NSWorkspace.shared.icon(forFile: path)
            apps.setObject(image, forKey: path as NSString)
            return image
        case .builtIn(let mark):
            if let image = marks[mark] { return image }
            let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { rect in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.saveGState()
                context.scaleBy(x: rect.width / 32, y: rect.height / 32)
                draw(mark, in: context)
                context.restoreGState()
                return true
            }
            marks[mark] = image
            return image
        }
    }

    // A 32-unit grid gives one unit per Retina pixel at 16 pt. Keep fine strokes at least two units wide.
    private static func draw(_ mark: Mark, in c: CGContext) {
        let white = 0xFFFFFF, ink = 0x172233
        func color(_ rgb: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        func disc(_ rgb: Int, _ x: CGFloat = 16, _ y: CGFloat = 16, _ r: CGFloat = 15) {
            c.setFillColor(color(rgb).cgColor)
            c.fillEllipse(in: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r))
        }
        func fill(_ rgb: Int) {
            c.setFillColor(color(rgb).cgColor)
            c.fillPath()
        }
        func polygon(_ rgb: Int, _ points: [(CGFloat, CGFloat)]) {
            c.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            fill(rgb)
        }
        func stroke(_ rgb: Int, _ width: CGFloat) {
            c.setStrokeColor(color(rgb).cgColor)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.setLineWidth(width)
            c.strokePath()
        }
        func letter(_ text: String, _ size: CGFloat, _ rgb: Int = 0xFFFFFF) {
            let font = NSFont.systemFont(ofSize: size, weight: .heavy)
            let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color(rgb)])
            label.draw(at: NSPoint(x: (32-label.size().width)/2, y: 16 + font.capHeight/2 - font.ascender))
        }
        func hexagon(_ rgb: Int) {
            polygon(rgb, [(16,0), (30,8), (30,24), (16,32), (2,24), (2,8)])
        }

        switch mark {
        case .python:
            c.saveGState()
            for rgb in [0x3079B4, 0xFFD342] {
                c.move(to: CGPoint(x: 8, y: 9))
                c.addLine(to: CGPoint(x: 16, y: 9))
                c.addLine(to: CGPoint(x: 16, y: 7))
                c.addLine(to: CGPoint(x: 8, y: 7))
                c.addCurve(to: CGPoint(x: 16, y: 1), control1: CGPoint(x: 8, y: 2), control2: CGPoint(x: 9, y: 1))
                c.addCurve(to: CGPoint(x: 23, y: 6), control1: CGPoint(x: 22, y: 1), control2: CGPoint(x: 23, y: 2))
                c.addLine(to: CGPoint(x: 23, y: 10))
                c.addQuadCurve(to: CGPoint(x: 18, y: 15), control: CGPoint(x: 23, y: 15))
                c.addLine(to: CGPoint(x: 13, y: 15))
                c.addQuadCurve(to: CGPoint(x: 7, y: 23), control: CGPoint(x: 7, y: 15))
                c.addCurve(to: CGPoint(x: 8, y: 9), control1: CGPoint(x: -1, y: 24), control2: CGPoint(x: -1, y: 8))
                fill(rgb)
                disc(white, 12, 4.5, 1.5)
                c.translateBy(x: 32, y: 32)
                c.rotate(by: .pi)
            }
            c.restoreGState()
        case .node:
            hexagon(0x399747)
            polygon(0x68C154, [(16,0), (30,8), (10,28), (2,24)])
            letter("N", 21)
        case .rust:
            let orange = 0xE35C22
            c.saveGState()
            c.translateBy(x: 16, y: 16)
            c.setFillColor(color(orange).cgColor)
            for _ in 0..<12 {
                c.fill(CGRect(x: -2, y: -16, width: 4, height: 5))
                c.rotate(by: .pi / 6)
            }
            c.restoreGState()
            disc(orange, 16, 16, 13.5)
            disc(white, 16, 16, 10.5)
            letter("R", 19, 0xB33E12)
        case .swift:
            c.addPath(CGPath(roundedRect: CGRect(x: 1, y: 1, width: 30, height: 30),
                             cornerWidth: 7, cornerHeight: 7, transform: nil))
            fill(0xFA5426)
            c.move(to: CGPoint(x: 5, y: 19))
            c.addQuadCurve(to: CGPoint(x: 17, y: 21), control: CGPoint(x: 11, y: 23))
            c.addQuadCurve(to: CGPoint(x: 6, y: 8), control: CGPoint(x: 10, y: 15))
            c.addLine(to: CGPoint(x: 16, y: 15))
            c.addLine(to: CGPoint(x: 10, y: 6))
            c.addLine(to: CGPoint(x: 22, y: 16))
            c.addQuadCurve(to: CGPoint(x: 19, y: 5), control: CGPoint(x: 24, y: 11))
            c.addQuadCurve(to: CGPoint(x: 26, y: 20), control: CGPoint(x: 28, y: 12))
            c.addQuadCurve(to: CGPoint(x: 28, y: 26), control: CGPoint(x: 28, y: 22))
            c.addCurve(to: CGPoint(x: 5, y: 19), control1: CGPoint(x: 22, y: 19), control2: CGPoint(x: 17, y: 33))
            fill(white)
        case .go:
            disc(0x25C5E7)
            letter("Go", 17, 0x033D57)
        case .clang:
            hexagon(0x376BB6)
            polygon(0x548ED3, [(2,8), (16,0), (30,8), (2,24)])
            letter("C", 23)
        case .java:
            disc(0x20689B)
            c.move(to: CGPoint(x: 10, y: 16))
            c.addLine(to: CGPoint(x: 21, y: 16))
            c.addQuadCurve(to: CGPoint(x: 10, y: 16), control: CGPoint(x: 16, y: 32))
            fill(white)
            c.move(to: CGPoint(x: 20, y: 16))
            c.addCurve(to: CGPoint(x: 19, y: 21), control1: CGPoint(x: 26, y: 15), control2: CGPoint(x: 25, y: 21))
            c.move(to: CGPoint(x: 9, y: 25))
            c.addLine(to: CGPoint(x: 22, y: 25))
            stroke(white, 2)
            c.move(to: CGPoint(x: 17, y: 5))
            c.addCurve(to: CGPoint(x: 15, y: 13), control1: CGPoint(x: 17, y: 8), control2: CGPoint(x: 10, y: 8))
            stroke(0xFF9D45, 3)
        case .bun:
            c.move(to: CGPoint(x: 16, y: 3))
            c.addCurve(to: CGPoint(x: 16, y: 29), control1: CGPoint(x: -5, y: 9), control2: CGPoint(x: -2, y: 29))
            c.addCurve(to: CGPoint(x: 16, y: 3), control1: CGPoint(x: 34, y: 29), control2: CGPoint(x: 37, y: 9))
            c.setFillColor(color(0xFFF1D9).cgColor)
            c.setStrokeColor(color(ink).cgColor)
            c.setLineWidth(2)
            c.drawPath(using: .fillStroke)
            for x: CGFloat in [10, 22] {
                disc(ink, x, 17, 2.5)
                disc(0xFF9AA0, x, 21, 1.5)
            }
            c.move(to: CGPoint(x: 14, y: 20))
            c.addQuadCurve(to: CGPoint(x: 18, y: 20), control: CGPoint(x: 16, y: 24))
            stroke(ink, 2)
        case .deno:
            disc(white)
            disc(ink, 16, 16, 13.5)
            c.move(to: CGPoint(x: 12, y: 29))
            c.addLine(to: CGPoint(x: 12, y: 16))
            c.addCurve(to: CGPoint(x: 26, y: 14), control1: CGPoint(x: 11, y: 6), control2: CGPoint(x: 25, y: 7))
            c.addQuadCurve(to: CGPoint(x: 18, y: 18), control: CGPoint(x: 28, y: 18))
            c.addLine(to: CGPoint(x: 21, y: 29))
            fill(white)
            disc(ink, 17, 13, 1.8)
        case .docker:
            let blue = 0x188DE7
            c.setFillColor(color(blue).cgColor)
            for (row, columns) in [2...2, 1...3, 0...4].enumerated() {
                for col in columns { c.fill(CGRect(x: 2 + col*5, y: 3 + row*5, width: 4, height: 4)) }
            }
            c.move(to: CGPoint(x: 1, y: 18))
            c.addLine(to: CGPoint(x: 26, y: 18))
            c.addQuadCurve(to: CGPoint(x: 26, y: 10), control: CGPoint(x: 23, y: 14))
            c.addLine(to: CGPoint(x: 29, y: 15))
            c.addLine(to: CGPoint(x: 32, y: 15))
            c.addLine(to: CGPoint(x: 27, y: 20))
            c.addCurve(to: CGPoint(x: 1, y: 18), control1: CGPoint(x: 22, y: 33), control2: CGPoint(x: 3, y: 33))
            fill(blue)
            disc(white, 7, 22, 1.5)
        case .git:
            polygon(0xEF5036, [(16,0), (32,16), (16,32), (0,16)])
            c.move(to: CGPoint(x: 10, y: 6))
            c.addLine(to: CGPoint(x: 22, y: 18))
            c.move(to: CGPoint(x: 15, y: 11))
            c.addLine(to: CGPoint(x: 15, y: 23))
            stroke(white, 2.5)
            disc(white, 15, 11, 3)
            disc(white, 22, 18, 3)
            disc(white, 15, 23, 3)
        case .ffmpeg:
            disc(0x188752)
            for x: CGFloat in [7, 15] {
                polygon(white, [(x,8), (x+4,8), (x+11,16), (x+4,24), (x,24), (x+7,16)])
            }
        case .spotlight:
            disc(0x197BF4)
            c.addEllipse(in: CGRect(x: 8, y: 8, width: 12, height: 12))
            c.move(to: CGPoint(x: 19, y: 19))
            c.addLine(to: CGPoint(x: 24, y: 24))
            stroke(white, 3)
        case .kotlin:
            polygon(0x8B52E2, [(2,2), (30,2), (16,16), (30,30), (2,30)])
            polygon(0xF36978, [(2,2), (17,2), (2,17)])
        case .ruby:
            polygon(0xB51B31, [(2,13), (11,3), (24,3), (30,13), (16,30)])
            polygon(0xF94959, [(2,13), (11,3), (24,3), (19,13)])
            polygon(0xE02738, [(9,13), (21,13), (16,30)])
        case .php:
            disc(0x676EAC)
            letter("php", 13)
        case .dotnet:
            disc(0x6332DC)
            letter(".N", 18)
        case .lua:
            disc(0x3747A0)
            disc(white, 22, 9, 4)
            disc(0x738AF4, 28, 4, 3)
            letter("L", 18)
        case .perl:
            disc(0x326789)
            letter("Pl", 18)
        case .julia:
            disc(0x42A632, 16, 9, 7.5)
            disc(0xD6463A, 8, 23, 7.5)
            disc(0x9962BD, 24, 23, 7.5)
        case .r:
            disc(0xD4D9E0)
            letter("R", 23, 0x2366B5)
        case .ripgrep:
            disc(0xA54B2C)
            letter("rg", 18)
        }
    }
}
