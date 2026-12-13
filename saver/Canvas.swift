import CoreGraphics
import CoreText
import Foundation

// Immediate-mode drawing for the dashboard. Every frame the dashboard is redrawn into a list of
// quads (solid rectangles, lines, and sprites from a coverage atlas); the Metal renderer draws
// that list in one instanced call. Text glyphs and vector shapes are rasterised with Core Graphics
// the first time they are needed and cached in the atlas at the exact pixel size.
//
// Coordinates are design units: the dashboard is 1000 units tall and `Geometry.w` units wide.

// MARK: - Math

@inline(__always) func clamp(_ x: Double, _ a: Double, _ b: Double) -> Double { x < a ? a : (x > b ? b : x) }

@inline(__always) func hash2(_ x: Int, _ y: Int) -> UInt32 {
    var n = UInt32(truncatingIfNeeded: x) &* 374_761_393 &+ UInt32(truncatingIfNeeded: y) &* 668_265_263
    n = (n ^ (n >> 13)) &* 1_274_126_177
    return n ^ (n >> 16)
}
@inline(__always) func h01(_ x: Int, _ y: Int) -> Double { Double(hash2(x, y)) / 4_294_967_296 }

// MARK: - Geometry

/// Maps the design space onto a view. The design is 1000 units tall; its width follows the
/// screen's aspect ratio within limits, and is centred when the screen is narrower or wider.
struct Geometry: Equatable {
    let width, height, scale: Double      // view size in points, backing scale
    let pxW, pxH: Double                  // view size in pixels
    let w: Double                         // design width (design height is 1000)
    let k: Double                         // pixels per design unit
    let ox, oy: Double                    // pixel position of the design origin

    init(width: Double, height: Double, scale: Double) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.scale = scale
        pxW = max(1, (self.width * scale).rounded())
        pxH = max(1, (self.height * scale).rounded())
        w = clamp(pxW / pxH * 1000, 1380, 1900)
        k = min(pxW / w, pxH / 1000)
        ox = ((pxW - w * k) / 2).rounded()
        oy = ((pxH - 1000 * k) / 2).rounded()
    }
}

struct R {
    var x, y, w, h: Double
    init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
    func inset(_ d: Double) -> R { R(x + d, y + d, w - 2 * d, h - 2 * d) }
    func inset(_ dx: Double, _ dy: Double) -> R { R(x + dx, y + dy, w - 2 * dx, h - 2 * dy) }
}

struct Color {
    var r, g, b, a: Float
    init(_ r: Float, _ g: Float, _ b: Float, _ a: Float = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    init(hex: UInt32, _ a: Float = 1) {
        r = Float((hex >> 16) & 255) / 255; g = Float((hex >> 8) & 255) / 255; b = Float(hex & 255) / 255
        self.a = a
    }
    /// The same colour with its alpha multiplied by `x`.
    func a(_ x: Double) -> Color { Color(r, g, b, a * Float(x)) }
    func mix(_ o: Color, _ t: Double) -> Color {
        let f = Float(t)
        return Color(r + (o.r - r) * f, g + (o.g - g) * f, b + (o.b - b) * f, a + (o.a - a) * f)
    }
}

/// One instance for the GPU. Layout matches `Quad` in Shaders.swift (64 bytes).
struct Quad {
    var ox, oy: Float                 // origin, pixels
    var ax, ay: Float                 // first edge
    var bx, by: Float                 // second edge
    var u, v, uw, vh: Float           // atlas rectangle in texels; uw == 0 means a solid quad
    var c0, c1, c2, c3: Float         // clip rectangle (min x, min y, max x, max y), pixels
    var color: UInt32                 // r | g << 8 | b << 16 | a << 24, straight alpha
    var pad: UInt32 = 0
}

// MARK: - Assets and fonts

enum Assets {
    /// Extra lookup directories (used by the command-line renderer; the saver uses its bundle).
    nonisolated(unsafe) static var extraDirs: [URL] = []

    static func url(_ name: String, _ ext: String) -> URL? {
        if let u = Bundle(for: Canvas.self).url(forResource: name, withExtension: ext) { return u }
        for d in extraDirs {
            let u = d.appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }
}

enum Face: Int, CaseIterable {
    case label      // Barlow Condensed SemiBold: tracked capitals
    case bold       // Barlow Condensed Bold: values and emphasised labels
    case medium     // Barlow Condensed Medium
    case mono       // Share Tech Mono: readouts
    case mincho     // Hiragino Mincho W6 (ships with macOS): kanji

    /// Bundled font file; nil for faces taken from the system.
    fileprivate var file: String? {
        switch self {
        case .label: return "BarlowCondensed-SemiBold"
        case .bold: return "BarlowCondensed-Bold"
        case .medium: return "BarlowCondensed-Medium"
        case .mono: return "ShareTechMono-Regular"
        case .mincho: return nil
        }
    }
    /// System font used when the bundled file is missing.
    fileprivate var systemName: String {
        switch self {
        case .label, .bold, .medium: return "DINCondensed-Bold"
        case .mono: return "Menlo-Regular"
        case .mincho: return "HiraMinProN-W6"
        }
    }
}

enum Fonts {
    private static let descriptors: [CTFontDescriptor?] = Face.allCases.map { face in
        guard let file = face.file, let url = Assets.url(file, "ttf"), let data = try? Data(contentsOf: url) else { return nil }
        return CTFontManagerCreateFontDescriptorFromData(data as CFData)
    }

    static func make(_ face: Face, _ px: CGFloat) -> CTFont {
        if let d = descriptors[face.rawValue] { return CTFontCreateWithFontDescriptor(d, px, nil) }
        return CTFontCreateWithName(face.systemName as CFString, px, nil)
    }
}

// MARK: - Atlas

/// 8-bit coverage atlas with a shelf packer. Grows downwards in steps; the renderer uploads the
/// rows that changed.
final class Atlas {
    let width = 2048
    private(set) var height = 1024
    private(set) var pixels: [UInt8]
    private var penX = 1, penY = 1, rowH = 0
    /// Rows changed since the renderer last uploaded (`dirtyMin >= dirtyMax` means clean).
    var dirtyMin = Int.max, dirtyMax = 0
    static let maxHeight = 8192

    init() { pixels = .init(repeating: 0, count: width * height) }

    /// Reserves a `w` x `h` slot, draws into it with Core Graphics (white = covered, origin at the
    /// bottom left) and returns the slot's top-left texel. Nil when the atlas is full.
    func add(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> (x: Int, y: Int)? {
        guard w > 0, h > 0, w + 2 <= width else { return nil }
        if penX + w + 1 > width { penX = 1; penY += rowH + 1; rowH = 0 }
        while penY + h + 1 > height {
            guard height < Atlas.maxHeight else { return nil }
            pixels.append(contentsOf: [UInt8](repeating: 0, count: width * 1024))
            height += 1024
        }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = ctx.data else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.setStrokeColor(gray: 1, alpha: 1)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)
        draw(ctx)
        let src = data.assumingMemoryBound(to: UInt8.self)
        let stride = ctx.bytesPerRow
        let x = penX, y = penY
        pixels.withUnsafeMutableBufferPointer { dst in
            for row in 0..<h {
                (dst.baseAddress! + (y + row) * width + x).update(from: src + row * stride, count: w)
            }
        }
        penX += w + 1
        rowH = max(rowH, h)
        dirtyMin = min(dirtyMin, y)
        dirtyMax = max(dirtyMax, y + h)
        return (x, y)
    }
}

// MARK: - Canvas

enum Align { case left, center, right }

final class Canvas {
    let geo: Geometry
    let k: Double
    let atlas = Atlas()
    private(set) var quads: [Quad] = []
    /// Multiplies the alpha of everything drawn (used for the power-on sequence).
    var alpha: Float = 1

    private struct Sprite { var u, v, w, h: Float; var dx, dy: Float }
    private struct Glyph { var sprite: Sprite?; var adv: Float }
    private struct Slot { let font: CTFont; let px: CGFloat; let face: Face }

    private static let noClip = SIMD4<Float>(-1e6, -1e6, 1e6, 1e6)
    private var clip = Canvas.noClip
    private var slots: [Slot] = []
    private var slotIndex: [UInt32: Int] = [:]
    private var glyphs: [UInt32: Glyph] = [:]
    private var shapes: [String: Sprite?] = [:]
    private var run: [Glyph] = []

    init(_ geo: Geometry) {
        self.geo = geo
        k = geo.k
        quads.reserveCapacity(8192)
    }

    func begin() {
        quads.removeAll(keepingCapacity: true)
        alpha = 1
        clip = Canvas.noClip
    }

    // MARK: coordinates

    /// Design x / y to a pixel boundary.
    @inline(__always) func sx(_ x: Double) -> Float { Float((x * k + geo.ox).rounded()) }
    @inline(__always) func sy(_ y: Double) -> Float { Float((y * k + geo.oy).rounded()) }
    /// Design x / y to an unsnapped pixel position.
    @inline(__always) func fx(_ x: Double) -> Float { Float(x * k + geo.ox) }
    @inline(__always) func fy(_ y: Double) -> Float { Float(y * k + geo.oy) }
    /// A line width in whole pixels, at least one.
    @inline(__always) func lw(_ w: Double) -> Float { Float(max(1, (w * k).rounded())) }

    @inline(__always) private func pack(_ c: Color) -> UInt32 {
        let a = min(max(c.a * alpha, 0), 1)
        let r = UInt32(min(max(c.r, 0), 1) * 255 + 0.5), g = UInt32(min(max(c.g, 0), 1) * 255 + 0.5)
        let b = UInt32(min(max(c.b, 0), 1) * 255 + 0.5)
        return r | g << 8 | b << 16 | UInt32(a * 255 + 0.5) << 24
    }

    @inline(__always) private func push(_ ox: Float, _ oy: Float, _ ax: Float, _ ay: Float, _ bx: Float, _ by: Float,
                                        _ c: Color, _ s: Sprite? = nil) {
        let col = pack(c)
        if col >> 24 == 0 { return }
        quads.append(Quad(ox: ox, oy: oy, ax: ax, ay: ay, bx: bx, by: by,
                          u: s?.u ?? 0, v: s?.v ?? 0, uw: s?.w ?? 0, vh: s?.h ?? 0,
                          c0: clip.x, c1: clip.y, c2: clip.z, c3: clip.w, color: col))
    }

    // MARK: clipping

    func clipped(_ r: R, _ body: () -> Void) {
        let old = clip
        clip = SIMD4(max(old.x, sx(r.x)), max(old.y, sy(r.y)), min(old.z, sx(r.maxX)), min(old.w, sy(r.maxY)))
        body()
        clip = old
    }

    // MARK: rectangles and lines

    /// Filled rectangle with edges on pixel boundaries (at least one pixel in each direction).
    func fill(_ r: R, _ c: Color) {
        let x0 = sx(r.x), y0 = sy(r.y)
        let x1 = max(x0 + 1, sx(r.maxX)), y1 = max(y0 + 1, sy(r.maxY))
        push(x0, y0, x1 - x0, 0, 0, y1 - y0, c)
    }

    /// Axis-aligned rectangle given directly in pixels.
    func fillPx(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ c: Color) { push(x, y, w, 0, 0, h, c) }

    /// Border drawn inside `r`.
    func frame(_ r: R, _ c: Color, _ w: Double = 1) {
        let t = lw(w)
        let x0 = sx(r.x), y0 = sy(r.y), x1 = sx(r.maxX), y1 = sy(r.maxY)
        guard x1 - x0 > 2 * t, y1 - y0 > 2 * t else { fill(r, c); return }
        push(x0, y0, x1 - x0, 0, 0, t, c)
        push(x0, y1 - t, x1 - x0, 0, 0, t, c)
        push(x0, y0 + t, t, 0, 0, y1 - y0 - 2 * t, c)
        push(x1 - t, y0 + t, t, 0, 0, y1 - y0 - 2 * t, c)
    }

    /// Horizontal rule with its top edge at `y`.
    func hline(_ x0: Double, _ x1: Double, _ y: Double, _ c: Color, _ w: Double = 1) {
        let a = sx(x0), b = sx(x1)
        push(a, sy(y), max(1, b - a), 0, 0, lw(w), c)
    }

    /// Vertical rule with its left edge at `x`.
    func vline(_ x: Double, _ y0: Double, _ y1: Double, _ c: Color, _ w: Double = 1) {
        let a = sy(y0), b = sy(y1)
        push(sx(x), a, lw(w), 0, 0, max(1, b - a), c)
    }

    /// Anti-aliased line of width `w` (design units) between two points, with square caps of half the width.
    func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ c: Color, _ w: Double = 1) {
        let p0x = fx(x0), p0y = fy(y0), p1x = fx(x1), p1y = fy(y1)
        var dx = p1x - p0x, dy = p1y - p0y
        let len = (dx * dx + dy * dy).squareRoot()
        guard len > 0.001 else { return }
        dx /= len; dy /= len
        let t = Float(max(1, w * k)), cap = t * 0.5
        let nx = -dy * t, ny = dx * t
        push(p0x - dx * cap - nx / 2, p0y - dy * cap - ny / 2, dx * (len + 2 * cap), dy * (len + 2 * cap), nx, ny, c)
    }

    /// Parallelogram: origin plus two edge vectors, design units.
    func quad(_ x: Double, _ y: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ c: Color) {
        push(fx(x), fy(y), Float(ax * k), Float(ay * k), Float(bx * k), Float(by * k), c)
    }

    // MARK: text

    private func slot(_ face: Face, _ size: Double) -> Int {
        let q = UInt32(max(1, (size * k * 4).rounded()))          // quarter-pixel size steps
        let key = UInt32(face.rawValue) << 24 | q
        if let i = slotIndex[key] { return i }
        let px = CGFloat(q) / 4
        slots.append(Slot(font: Fonts.make(face, px), px: px, face: face))
        slotIndex[key] = slots.count - 1
        return slots.count - 1
    }

    private func glyph(_ si: Int, _ ch: UInt16) -> Glyph {
        let key = UInt32(si) << 16 | UInt32(ch)
        if let g = glyphs[key] { return g }
        let s = slots[si]
        var uc = ch
        var gid: CGGlyph = 0
        var font = s.font
        // characters the face lacks (kanji in a Latin face) come from the mincho, then the system
        if !CTFontGetGlyphsForCharacters(font, &uc, &gid, 1) || gid == 0 {
            font = Fonts.make(.mincho, s.px * 0.96)
            if !CTFontGetGlyphsForCharacters(font, &uc, &gid, 1) || gid == 0 {
                let str = String(utf16CodeUnits: [ch], count: 1) as CFString
                font = CTFontCreateForString(s.font, str, CFRange(location: 0, length: 1))
                _ = CTFontGetGlyphsForCharacters(font, &uc, &gid, 1)
            }
        }
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &gid, &adv, 1)
        var box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &gid, &box, 1)
        var sprite: Sprite?
        if gid != 0, box.width > 0, box.height > 0 {
            let x0 = (box.minX).rounded(.down) - 1, y0 = (box.minY).rounded(.down) - 1
            let x1 = (box.maxX).rounded(.up) + 1, y1 = (box.maxY).rounded(.up) + 1
            let w = Int(x1 - x0), h = Int(y1 - y0)
            if let p = atlas.add(w, h, { ctx in
                var pos = CGPoint(x: -x0, y: -y0)
                var g = gid
                CTFontDrawGlyphs(font, &g, &pos, 1, ctx)
            }) {
                sprite = Sprite(u: Float(p.x), v: Float(p.y), w: Float(w), h: Float(h), dx: Float(x0), dy: Float(-y1))
            }
        }
        let g = Glyph(sprite: sprite, adv: Float(adv.width))
        glyphs[key] = g
        return g
    }

    /// Width of `s` in design units.
    func measure(_ s: String, _ face: Face, _ size: Double, track: Double = 0) -> Double {
        let si = slot(face, size)
        let tr = Float(track * size * k)
        var w: Float = 0
        var n = 0
        for ch in s.utf16 { w += glyph(si, ch).adv + tr; n += 1 }
        return n == 0 ? 0 : Double(w - tr) / k
    }

    /// Draws one line of text with its baseline at `y`. `track` is extra letter spacing in ems.
    /// Returns the width in design units.
    @discardableResult
    func text(_ s: String, _ x: Double, _ y: Double, _ face: Face, _ size: Double, _ c: Color,
              align: Align = .left, track: Double = 0) -> Double {
        let si = slot(face, size)
        let tr = Float(track * size * k)
        run.removeAll(keepingCapacity: true)
        var w: Float = 0
        for ch in s.utf16 {
            let g = glyph(si, ch)
            run.append(g)
            w += g.adv + tr
        }
        guard !run.isEmpty else { return 0 }
        w -= tr
        var pen = fx(x)
        switch align {
        case .left: break
        case .center: pen -= w / 2
        case .right: pen -= w
        }
        let base = sy(y)
        for g in run {
            if let sp = g.sprite {
                push(pen.rounded() + sp.dx, base + sp.dy, sp.w, 0, 0, sp.h, c, sp)
            }
            pen += g.adv + tr
        }
        return Double(w) / k
    }

    // MARK: shapes

    /// Draws a cached vector shape tinted with `c`. `draw` runs once per key and paints white
    /// coverage in pixels, origin at the top left of `r`; `k` converts design units to pixels.
    func shape(_ key: String, _ r: R, _ c: Color, _ draw: (CGContext, CGFloat) -> Void) {
        let x0 = sx(r.x), y0 = sy(r.y)
        let sprite: Sprite?
        if let cached = shapes[key] {
            sprite = cached
        } else {
            let w = Int((r.w * k).rounded(.up)) + 2, h = Int((r.h * k).rounded(.up)) + 2
            var made: Sprite?
            if let p = atlas.add(w, h, { ctx in
                ctx.translateBy(x: 1, y: CGFloat(h) - 1)
                ctx.scaleBy(x: 1, y: -1)
                draw(ctx, CGFloat(k))
            }) {
                made = Sprite(u: Float(p.x), v: Float(p.y), w: Float(w), h: Float(h), dx: -1, dy: -1)
            }
            shapes[key] = made
            sprite = made
        }
        guard let sp = sprite else { return }
        push(x0 + sp.dx, y0 + sp.dy, sp.w, 0, 0, sp.h, c, sp)
    }

    /// Filled (or stroked, when `stroke` is set) polygon; points in design units.
    func poly(_ key: String, _ pts: [(Double, Double)], _ c: Color, stroke: Double? = nil) {
        guard pts.count >= 3 else { return }
        let pad = (stroke ?? 0) + 1
        let minX = pts.map(\.0).min()! - pad, minY = pts.map(\.1).min()! - pad
        let maxX = pts.map(\.0).max()! + pad, maxY = pts.map(\.1).max()! + pad
        let r = R(minX, minY, maxX - minX, maxY - minY)
        // the sprite is positioned on a pixel boundary, so draw relative to the snapped origin
        let ox = Double(sx(r.x)), oy = Double(sy(r.y))
        shape(key, r, c) { ctx, k in
            ctx.beginPath()
            for (i, p) in pts.enumerated() {
                let q = CGPoint(x: p.0 * Double(k) + self.geo.ox - ox, y: p.1 * Double(k) + self.geo.oy - oy)
                if i == 0 { ctx.move(to: q) } else { ctx.addLine(to: q) }
            }
            ctx.closePath()
            if let s = stroke {
                ctx.setLineWidth(max(1, CGFloat(s) * k))
                ctx.setLineJoin(.miter)
                ctx.strokePath()
            } else {
                ctx.fillPath()
            }
        }
    }

    /// Rounded rectangle, filled or stroked (stroke drawn inside `r`).
    func round(_ key: String, _ r: R, _ radius: Double, _ c: Color, stroke: Double? = nil) {
        shape(key, r, c) { ctx, k in
            let w = (r.w * Double(k)).rounded(), h = (r.h * Double(k)).rounded()
            if let s = stroke {
                let t = max(1, (CGFloat(s) * k).rounded())
                let rect = CGRect(x: t / 2, y: t / 2, width: w - t, height: h - t)
                let rad = min(CGFloat(radius) * k, min(rect.width, rect.height) / 2)
                ctx.setLineWidth(t)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: rad, cornerHeight: rad, transform: nil))
                ctx.strokePath()
            } else {
                let rect = CGRect(x: 0, y: 0, width: w, height: h)
                let rad = min(CGFloat(radius) * k, min(w, h) / 2)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: rad, cornerHeight: rad, transform: nil))
                ctx.fillPath()
            }
        }
    }

    func disc(_ cx: Double, _ cy: Double, _ radius: Double, _ c: Color) {
        let d = max(2, (radius * 2 * k).rounded())
        let r = R(cx - radius, cy - radius, d / k, d / k)
        shape("disc\(Int(d))", r, c) { ctx, _ in
            ctx.fillEllipse(in: CGRect(x: 0, y: 0, width: d, height: d))
        }
    }

    /// Ellipse outline centred on (cx, cy); radii in design units.
    func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ c: Color, stroke: Double = 1) {
        let w = max(3, (rx * 2 * k).rounded()), h = max(3, (ry * 2 * k).rounded())
        let t = max(1, (stroke * k).rounded())
        shape("ell\(Int(w))x\(Int(h))s\(Int(t))", R(cx - rx, cy - ry, w / k, h / k), c) { ctx, _ in
            ctx.setLineWidth(CGFloat(t))
            ctx.strokeEllipse(in: CGRect(x: t / 2, y: t / 2, width: w - t, height: h - t))
        }
    }

    /// Pointy-top hexagon centred on (cx, cy); `radius` is centre to vertex.
    func hexagon(_ cx: Double, _ cy: Double, _ radius: Double, _ c: Color, stroke: Double? = nil) {
        let rp = (radius * k * 2).rounded() / 2
        let hw = rp * 0.8660254, key = "hex\(Int(rp * 2))\(stroke == nil ? "f" : "s\(Int((stroke! * k).rounded()))")"
        let r = R(cx - hw / k, cy - rp / k, 2 * hw / k, 2 * rp / k)
        shape(key, r, c) { ctx, k in
            ctx.beginPath()
            for i in 0..<6 {
                let a = Double(i) * .pi / 3 - .pi / 2
                let p = CGPoint(x: hw + rp * cos(a), y: rp + rp * sin(a))
                if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
            }
            ctx.closePath()
            if let s = stroke {
                ctx.setLineWidth(max(1, (CGFloat(s) * k).rounded()))
                ctx.strokePath()
            } else {
                ctx.fillPath()
            }
        }
    }
}

// MARK: - Charts

extension Canvas {
    /// Fills the region between a polyline (points sorted by x, design units) and `baseY`.
    func area(_ pts: [(Double, Double)], _ baseY: Double, _ c: Color) {
        guard pts.count >= 2 else { return }
        let step: Float = k > 1.5 ? 2 : 1
        let by = sy(baseY)
        let end = fx(pts[pts.count - 1].0)
        var j = 0
        var x = fx(pts[0].0).rounded()
        while x < end {
            let mx = x + step / 2
            while j < pts.count - 2 && fx(pts[j + 1].0) <= mx { j += 1 }
            let x0 = fx(pts[j].0), x1 = fx(pts[j + 1].0)
            let f = x1 > x0 ? min(max((mx - x0) / (x1 - x0), 0), 1) : 0
            let y = fy(pts[j].1) + (fy(pts[j + 1].1) - fy(pts[j].1)) * f
            if by > y { fillPx(x, y, step, by - y, c) }
            x += step
        }
    }

    func polyline(_ pts: [(Double, Double)], _ c: Color, _ w: Double) {
        guard pts.count >= 2 else { return }
        for i in 1..<pts.count { line(pts[i - 1].0, pts[i - 1].1, pts[i].0, pts[i].1, c, w) }
    }
}
