// Drawing Claude's marks on a photo: numbered points, circles, boxes, arrows and labels.
//
// Claude says where (0...1 from the top-left corner of the photo) and the app draws, so every
// mark looks the same and stays readable on any picture.

import AppKit
import ImageIO
import UniformTypeIdentifiers

struct Mark {
    enum Kind: String { case circle, box, arrow, label, point }

    var kind: Kind
    var x, y, x2, y2, r: CGFloat
    var text: String
    var color: NSColor
    var number = 0          // points only: the number in the badge, matched by a line beside the photo
    /// A point given two corners frames a whole part; one given a center rings a spot.
    var isFrame: Bool { kind == .point && (x2 != x || y2 != y) }

    static let colors: [String: NSColor] = [
        "yellow": NSColor(srgbRed: 1.00, green: 0.84, blue: 0.04, alpha: 1),
        "red": NSColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1),
        "green": NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1),
        "blue": NSColor(srgbRed: 0.25, green: 0.61, blue: 1.00, alpha: 1),
        "white": NSColor.white,
    ]

    /// Black or white, whichever reads better on the color.
    static func ink(on color: NSColor) -> NSColor {
        guard let c = color.usingColorSpace(.sRGB) else { return .black }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.6 ? .black : .white
    }

    static func color(_ d: [String: Any]) -> NSColor {
        colors[(d["color"] as? String) ?? ""] ?? colors["yellow"]!
    }

    /// A numbered point: a ring around a spot or a frame around a part, with the number on its edge.
    init?(point d: [String: Any], number: Int) {
        guard d["x"] is NSNumber, d["y"] is NSNumber else { return nil }
        var d = d
        d["type"] = Kind.point.rawValue
        if d["r"] == nil { d["r"] = 0.04 }
        self.init(d)
        self.number = number
    }

    init?(_ d: [String: Any]) {
        guard let kind = (d["type"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
        func number(_ key: String, _ fallback: CGFloat) -> CGFloat {
            guard let v = d[key] as? NSNumber else { return fallback }
            return min(max(CGFloat(truncating: v), 0), 1)
        }
        self.kind = kind
        x = number("x", 0.5)
        y = number("y", 0.5)
        x2 = number("x2", x)
        y2 = number("y2", y)
        r = number("r", 0.05)
        text = (d["text"] as? String) ?? ""
        color = Mark.color(d)
    }
}

enum Marks {
    /// Draws the marks on the photo and saves the result as a JPEG.
    /// With `grid`, lines every tenth of the photo are drawn over it with their values: the copy
    /// Claude gets back, so it can read positions off the picture instead of guessing them.
    static func render(photo: URL, marks: [Mark], to out: URL, grid: Bool = false) -> Bool {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2000]
        guard let source = CGImageSourceCreateWithURL(photo as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return false }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        if grid { drawGrid(w, h) }
        var taken: [CGRect] = []     // where text and badges already sit, so the next one moves aside
        for mark in marks { draw(mark, w, h, &taken) }
        // Numbers go on last, so no ring of a neighbor runs through one.
        let unit = max(w, h), line = max(3, unit * 0.0045)
        for mark in marks where mark.kind == .point {
            let a = CGPoint(x: mark.x * w, y: (1 - mark.y) * h), b = CGPoint(x: mark.x2 * w, y: (1 - mark.y2) * h)
            var spots: [CGPoint]
            if mark.isFrame {
                let xs = [min(a.x, b.x), max(a.x, b.x)], ys = [max(a.y, b.y), min(a.y, b.y)]
                spots = [CGPoint(x: xs[0], y: ys[0]), CGPoint(x: xs[1], y: ys[0]), CGPoint(x: xs[0], y: ys[1]), CGPoint(x: xs[1], y: ys[1])]
            } else {
                let ring = max(mark.r * w, line * 3)
                spots = ([135, 45, 225, 315, 90, 270, 180, 0] as [CGFloat]).map { $0 * .pi / 180 }
                    .map { CGPoint(x: a.x + cos($0) * ring, y: a.y + sin($0) * ring) }
            }
            badge(mark, spots: spots, radius: max(13, unit * 0.017), line, w, h, &taken)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let result = ctx.makeImage(),
              let file = CGImageDestinationCreateWithURL(out as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(file, result, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(file)
    }

    private static func draw(_ m: Mark, _ w: CGFloat, _ h: CGFloat, _ taken: inout [CGRect]) {
        let unit = max(w, h), line = max(3, unit * 0.0045)
        // Marks count y from the top; the drawing context counts from the bottom.
        let a = CGPoint(x: m.x * w, y: (1 - m.y) * h), b = CGPoint(x: m.x2 * w, y: (1 - m.y2) * h)
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        let font = NSFont.boldSystemFont(ofSize: max(14, unit * 0.022))
        let string = NSAttributedString(string: m.text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let pad = font.pointSize * 0.45
        let size = string.size()
        var tag = CGRect(x: 0, y: 0, width: size.width + pad * 2, height: size.height + pad)

        switch m.kind {
        case .circle, .box, .point:
            var shape: CGRect
            if m.kind == .circle || (m.kind == .point && !m.isFrame) {
                let r = max(m.r * w, line * 3)
                shape = CGRect(x: a.x - r, y: a.y - r, width: r * 2, height: r * 2)
                path.appendOval(in: shape)
            } else {
                shape = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                path.appendRoundedRect(shape, xRadius: line * 2, yRadius: line * 2)
            }
            // The text sits over the shape, or under it when there is no room above.
            tag.origin = CGPoint(x: shape.midX - tag.width / 2, y: shape.maxY + line * 2)
            if tag.maxY > h - 4 { tag.origin.y = shape.minY - line * 2 - tag.height }
        case .arrow:
            let dx = b.x - a.x, dy = b.y - a.y, length = max(hypot(dx, dy), 1)
            let ux = dx / length, uy = dy / length, head = min(length * 0.5, unit * 0.03)
            path.move(to: a)
            path.line(to: b)
            path.move(to: CGPoint(x: b.x - head * (ux * 0.87 - uy * 0.5), y: b.y - head * (ux * 0.5 + uy * 0.87)))
            path.line(to: b)
            path.line(to: CGPoint(x: b.x - head * (ux * 0.87 + uy * 0.5), y: b.y - head * (uy * 0.87 - ux * 0.5)))
            // The text sits behind the tail.
            tag.origin = CGPoint(x: a.x - ux * (line * 2 + tag.width / 2) - tag.width / 2,
                                 y: a.y - uy * (line * 2 + tag.height / 2) - tag.height / 2)
        case .label:
            tag.origin = CGPoint(x: a.x - tag.width / 2, y: a.y - tag.height / 2)
        }

        // A dark edge under the colored line keeps it visible on bright and dark parts alike.
        path.lineWidth = line * 1.9
        NSColor(white: 0, alpha: 0.6).setStroke()
        path.stroke()
        path.lineWidth = line
        m.color.setStroke()
        path.stroke()

        guard !m.text.isEmpty, m.kind != .point else { return }
        tag.origin.x = min(max(tag.origin.x, 4), max(4, w - tag.width - 4))
        tag.origin.y = min(max(tag.origin.y, 4), max(4, h - tag.height - 4))
        // Out of the way of text that is already there: a line up or down.
        let home = tag.origin.y
        for shift in [0, 1, -1, 2, -2, 3, -3] as [CGFloat] {
            tag.origin.y = min(max(home + shift * (tag.height + line), 4), max(4, h - tag.height - 4))
            if !taken.contains(where: { $0.intersects(tag) }) { break }
        }
        taken.append(tag)
        let pill = NSBezierPath(roundedRect: tag, xRadius: tag.height * 0.3, yRadius: tag.height * 0.3)
        NSColor(white: 0, alpha: 0.82).setFill()
        pill.fill()
        pill.lineWidth = line * 0.5
        m.color.setStroke()
        pill.stroke()
        string.draw(at: CGPoint(x: tag.minX + pad, y: tag.minY + pad / 2))
    }

    private static func drawGrid(_ w: CGFloat, _ h: CGFloat) {
        let unit = max(w, h), font = NSFont.boldSystemFont(ofSize: max(11, unit * 0.013))
        for i in 1...9 {
            let f = CGFloat(i) / 10
            let path = NSBezierPath()
            path.move(to: CGPoint(x: f * w, y: 0)); path.line(to: CGPoint(x: f * w, y: h))
            path.move(to: CGPoint(x: 0, y: (1 - f) * h)); path.line(to: CGPoint(x: w, y: (1 - f) * h))
            path.lineWidth = max(2, unit * 0.002)
            NSColor(white: 0, alpha: 0.35).setStroke()
            path.stroke()
            path.lineWidth = max(1, unit * 0.001)
            NSColor(white: 1, alpha: 0.7).setStroke()
            path.stroke()
            // The value of each line, at the top for x and at the left for y.
            let label = NSAttributedString(string: String(format: "%.1f", f), attributes: [.font: font, .foregroundColor: NSColor.white])
            let size = label.size()
            for at in [CGPoint(x: f * w - size.width / 2, y: h - size.height - 4), CGPoint(x: 4, y: (1 - f) * h - size.height / 2)] {
                NSColor(white: 0, alpha: 0.75).setFill()
                NSBezierPath(roundedRect: CGRect(origin: at, size: size).insetBy(dx: -3, dy: -1), xRadius: 3, yRadius: 3).fill()
                label.draw(at: at)
            }
        }
    }

    /// The numbered disc of a point, at the first of the spots where nothing else sits yet.
    private static func badge(_ m: Mark, spots: [CGPoint], radius: CGFloat, _ line: CGFloat,
                              _ w: CGFloat, _ h: CGFloat, _ taken: inout [CGRect]) {
        var disc = CGRect.zero
        for spot in spots {
            let c = CGPoint(x: min(max(spot.x, radius + 4), w - radius - 4), y: min(max(spot.y, radius + 4), h - radius - 4))
            let candidate = CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2)
            if disc == .zero { disc = candidate }
            if !taken.contains(where: { $0.intersects(candidate.insetBy(dx: -line, dy: -line)) }) {
                disc = candidate
                break
            }
        }
        taken.append(disc)
        let oval = NSBezierPath(ovalIn: disc)
        m.color.setFill()
        oval.fill()
        oval.lineWidth = line * 0.7
        NSColor(white: 0, alpha: 0.75).setStroke()
        oval.stroke()
        let number = NSAttributedString(string: "\(m.number)", attributes: [
            .font: NSFont.boldSystemFont(ofSize: radius * 1.25), .foregroundColor: Mark.ink(on: m.color)])
        let size = number.size()
        number.draw(at: CGPoint(x: disc.midX - size.width / 2, y: disc.midY - size.height / 2))
    }
}
