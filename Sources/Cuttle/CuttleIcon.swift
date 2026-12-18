import AppKit

/// Draws the cuttlefish outline from CuttleGlyph. Used as the menu bar icon (template image)
/// and in the panel header. The app icon itself is the finished Resources/AppIcon.icns.
enum CuttleIcon {
    private static let on = makeImage(active: true), off = makeImage(active: false)

    /// Active: solid. Paused: dimmed.
    static func image(active: Bool) -> NSImage { active ? on : off }

    private static func makeImage(active: Bool) -> NSImage {
        let img = NSImage(size: NSSize(width: 22, height: 18), flipped: true) { rect in
            draw(in: rect, active: active)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = active ? "Cuttle, masking on" : "Cuttle, paused"
        return img
    }

    /// The glyph as a CGPath in its own box (CuttleGlyph.size, y down).
    private static let path: CGPath = parse(CuttleGlyph.path)

    /// Draws into a flipped (y-down) context, fitted and centred in `rect`.
    private static func draw(in rect: NSRect, active: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let size = CuttleGlyph.size
        let k = min(rect.width / size.width, rect.height / size.height)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.midX - size.width * k / 2, y: rect.midY - size.height * k / 2)
        ctx.scaleBy(x: k, y: k)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(active ? 1 : 0.45).cgColor)
        ctx.fillPath(using: .evenOdd)
    }

    /// Minimal SVG path parser for the absolute M/L/C/Z commands used in CuttleGlyph.path.
    private static func parse(_ d: String) -> CGPath {
        let p = CGMutablePath()
        var nums: [CGFloat] = []
        var cmd: Character = "M"
        var token = ""
        func flushNumber() {
            if let v = Double(token) { nums.append(CGFloat(v)) }
            token = ""
        }
        func flushCommand() {
            flushNumber()
            switch cmd {
            case "M" where nums.count >= 2:
                p.move(to: CGPoint(x: nums[0], y: nums[1]))
            case "L":
                stride(from: 0, to: nums.count - 1, by: 2).forEach { p.addLine(to: CGPoint(x: nums[$0], y: nums[$0 + 1])) }
            case "C":
                stride(from: 0, to: nums.count - 5, by: 6).forEach {
                    p.addCurve(to: CGPoint(x: nums[$0 + 4], y: nums[$0 + 5]),
                               control1: CGPoint(x: nums[$0], y: nums[$0 + 1]),
                               control2: CGPoint(x: nums[$0 + 2], y: nums[$0 + 3]))
                }
            case "Z":
                p.closeSubpath()
            default: break
            }
            nums = []
        }
        for ch in d {
            if "MLCZ".contains(ch) {
                flushCommand()
                cmd = ch
            } else if ch == " " || ch == "," {
                flushNumber()
            } else if ch == "-" && !token.isEmpty {
                flushNumber(); token = "-"
            } else {
                token.append(ch)
            }
        }
        flushCommand()
        return p
    }
}
