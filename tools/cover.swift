import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws the repository cover (GitHub social preview, 1280 x 640) at 2x: a title card with the
/// dashboard, in its nominal state with synthetic readings, set into it. `./build.sh cover` runs
/// this and scales the result down to docs/cover.png.
///   monitor-cover <out.png>
@main
struct Cover {
    static func hazard(_ c: Canvas, _ r: R, _ col: Color) {
        c.fill(r, Color(hex: 0x140803))
        c.clipped(r) {
            var x = r.x - r.h - 20
            while x < r.maxX {
                c.quad(x, r.maxY, 12, 0, r.h, -r.h, col)
                x += 24
            }
        }
    }

    static func plate(_ c: Canvas, _ x: Double, _ y: Double, _ text: String, _ col: Color, filled: Bool = false) -> Double {
        let size = 25.0, h = 46.0
        let w = c.measure(text, .bold, size, track: 0.1) + 36
        let r = R(x, y, w, h)
        if filled {
            c.fill(r, col)
            c.text(text, r.midX, r.midY + size * 0.36, .bold, size, P.dark, align: .center, track: 0.1)
        } else {
            c.fill(r, col.a(0.09))
            c.frame(r, col, 2)
            c.text(text, r.midX, r.midY + size * 0.36, .bold, size, col, align: .center, track: 0.1)
        }
        return w
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count > 1 else { fatalError("usage: monitor-cover <out.png>") }
        let root = URL(fileURLWithPath: args[0]).deletingLastPathComponent().deletingLastPathComponent()
        Assets.extraDirs = [root.appendingPathComponent("assets/fonts")]
        guard let renderer = Renderer() else { fatalError("no Metal device") }

        // title card
        let geo = Geometry(width: 1280, height: 640, scale: 2)
        let c = Canvas(geo)
        c.begin()
        c.frame(R(-30, 20, 1960, 960), P.border, 1.6)
        let x0 = 14.0, bw = 652.0
        hazard(c, R(x0, 104, bw, 24), P.yellow)
        c.text("統合監視盤", x0, 196, .mincho, 48, P.accent, track: 0.06)
        _ = plate(c, x0 + bw - c.measure("ALL GREEN", .bold, 25, track: 0.1) - 36, 154, "ALL GREEN", P.mint)

        var size = 190.0
        for word in ["TACTICAL", "MONITOR"] {
            size = min(size, 190 * bw / c.measure(word, .bold, 190, track: 0.015))
        }
        c.text("TACTICAL", x0 - 3, 372, .bold, size, P.ink, track: 0.015)
        c.text("MONITOR", x0 - 3, 372 + size * 0.84, .bold, size, P.accent, track: 0.015)
        let ruleY = 372 + size * 0.84 + 34
        c.hline(x0, x0 + bw, ruleY, P.accent, 3)

        let tag = "EVANGELION-INSPIRED SYSTEM MONITOR"
        let ts = min(38, 38 * bw / c.measure(tag, .label, 38, track: 0.08))
        c.text(tag, x0, ruleY + 58, .label, ts, P.ink, track: 0.08)
        c.text("SCREEN SAVER FOR MACOS", x0, ruleY + 58 + ts * 1.3, .label, ts, P.muted, track: 0.08)

        var px = x0
        let py = ruleY + 58 + ts * 1.3 + 36
        px += plate(c, px, py, "SWIFT + METAL", P.accent, filled: true) + 14
        px += plate(c, px, py, "CPU", P.mint) + 14
        px += plate(c, px, py, "MEMORY", P.mint) + 14
        px += plate(c, px, py, "NETWORK", P.sky) + 14
        hazard(c, R(x0, 872, bw, 24), P.yellow)

        // frame for the dashboard picture (composited below)
        let aspect = 1512.0 / 982.0
        let iw = 1208.0, ih = (iw / aspect).rounded()
        let img = R(1950 - 38 - iw, 124, iw, ih)
        c.text("SYSTEM TELEMETRY // 実況監視", img.x, img.y - 18, .label, 24, P.accent, track: 0.12)
        c.text("LIVE · 1 HZ", img.maxX, img.y - 18, .mono, 20, P.accent.a(0.85), align: .right, track: 0.06)
        c.fill(R(img.x - 4, img.y - 4, img.w + 8, img.h + 8), P.accent)
        c.text("CPU · MEMORY · NETWORK · THERMAL · POWER", img.x, img.maxY + 38, .mono, 20, P.muted, track: 0.06)
        c.text("MIT LICENSED", img.maxX, img.maxY + 38, .mono, 20, P.muted, align: .right, track: 0.06)
        renderer.resize(geo)
        guard let card = renderer.snapshot(canvas: c) else { fatalError("card failed") }

        // the dashboard itself, rendered at exactly the size it occupies on the cover
        let ix = CGFloat(c.sx(img.x)), iy = CGFloat(c.sy(img.y))
        let iwPx = CGFloat(c.sx(img.maxX)) - ix, ihPx = CGFloat(c.sy(img.maxY)) - iy
        let dgeo = Geometry(width: Double(iwPx), height: Double(ihPx), scale: 1)
        let dc = Canvas(dgeo)
        let dash = Dashboard()
        var tel = Telemetry.demo(stress: 0.36, t: 30)
        tel.sampleTime = 30
        dash.draw(dc, t: 30, tel: tel, now: Date(timeIntervalSince1970: 1_797_165_127))
        renderer.resize(dgeo)
        guard let shot = renderer.snapshot(canvas: dc) else { fatalError("dashboard failed") }

        let W = card.width, H = card.height
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("no context") }
        ctx.draw(card, in: CGRect(x: 0, y: 0, width: W, height: H))
        ctx.interpolationQuality = .none
        ctx.draw(shot, in: CGRect(x: ix, y: CGFloat(H) - iy - ihPx, width: iwPx, height: ihPx))
        guard let out = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fatalError("cannot write") }
        CGImageDestinationAddImage(dest, out, nil)
        CGImageDestinationFinalize(dest)
        print("wrote \(args[1]) \(W)x\(H)")
    }
}
