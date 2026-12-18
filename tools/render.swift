import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Offscreen renderer: writes frames of the dashboard to PNG with the same Metal pipeline as the saver.
///   monitor-render [--w 1512 --h 982 --scale 2] [--t 30] [--stress 0.3 --cores 16 | --live 10] [--theme mono] [--frames 3 --step 0.5] --out /path/frame
/// `--stress` (0 idle ... 1 overloaded, above 1 for the emergency card) draws synthetic readings; `--live [seconds]` samples this Mac
/// instead, once a second for that long (default 1).
/// `--stress-to 1 --ramp-at 3 --ramp-over 4` moves the synthetic stress from `--stress` to that value,
/// starting 3 s after `--t` and taking 4 s, for a sequence of frames that shows a change of state.
/// `--then-to 1.1 --then-at 11` moves it on to a third value 11 s after `--t` (`--then-over`, default 0.1 s).
@main
struct RenderCLI {
    static func main() {
        var opts: [String: String] = [:]
        let a = CommandLine.arguments
        var i = 1
        while i < a.count {
            guard a[i].hasPrefix("--") else { i += 1; continue }
            let key = String(a[i].dropFirst(2))
            if i + 1 < a.count && !a[i + 1].hasPrefix("--") { opts[key] = a[i + 1]; i += 2 } else { opts[key] = "1"; i += 1 }
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
        Assets.extraDirs = [root.appendingPathComponent("assets/fonts")]

        let w = Double(opts["w"] ?? "") ?? 1512, h = Double(opts["h"] ?? "") ?? 982, scale = Double(opts["scale"] ?? "") ?? 2
        let t0 = Double(opts["t"] ?? "") ?? 30
        let stress = Double(opts["stress"] ?? "") ?? 0.3
        let frames = Int(opts["frames"] ?? "") ?? 1, step = Double(opts["step"] ?? "") ?? 1
        let out = opts["out"] ?? "frame"
        let cores = Int(opts["cores"] ?? "") ?? 16
        let stressTo = Double(opts["stress-to"] ?? "") ?? stress
        let rampAt = t0 + (Double(opts["ramp-at"] ?? "") ?? 0), rampOver = max(0.001, Double(opts["ramp-over"] ?? "") ?? 1)
        let thenTo = Double(opts["then-to"] ?? "") ?? stressTo
        let thenAt = t0 + (Double(opts["then-at"] ?? "") ?? 0), thenOver = max(0.001, Double(opts["then-over"] ?? "") ?? 0.1)
        let stressAt = { (time: Double) -> Double in
            stress + (stressTo - stress) * min(1, max(0, (time - rampAt) / rampOver))
                + (thenTo - stressTo) * min(1, max(0, (time - thenAt) / thenOver))
        }

        let geo = Geometry(width: w, height: h, scale: scale)
        let canvas = Canvas(geo)
        let dashboard = Dashboard()
        guard let renderer = Renderer() else { fatalError("no Metal device") }
        renderer.resize(geo)
        if let name = opts["theme"] {
            guard let theme = Theme(rawValue: name) else { fatalError("unknown theme \(name): use original or mono") }
            renderer.theme = theme
            dashboard.theme = theme
        }

        var live: Sampler?
        if let secs = opts["live"] {
            // sample once a second for the given number of seconds, so the history charts have data
            let s = Sampler()
            let n = max(1, Int(secs) ?? 1)
            for i in 1...n {
                Thread.sleep(forTimeInterval: 1)
                s.sample(at: t0 - Double(n - i))
            }
            live = s
        }
        // a fixed wall-clock time keeps the output reproducible
        var date = Date(timeIntervalSince1970: 1_797_165_127)
        if live != nil { date = Date() }

        var drawMs = 0.0
        for f in 0..<frames {
            let t = t0 + Double(f) * step
            var tel = live?.tel ?? Telemetry.demo(stressAt: stressAt, t: t.rounded(.down), cores: cores)
            tel.sampleTime = live != nil ? t0 : t.rounded(.down)
            let c0 = Date()
            dashboard.draw(canvas, t: t, tel: tel, now: date.addingTimeInterval(Double(f) * step))
            drawMs += Date().timeIntervalSince(c0) * 1000
            guard let img = renderer.snapshot(canvas: canvas, flash: dashboard.flash) else { fatalError("render failed") }
            let path = frames == 1 ? "\(out).png" : String(format: "%@-%03d.png", out, f)
            let url = URL(fileURLWithPath: path) as CFURL
            guard let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { fatalError("cannot write \(path)") }
            CGImageDestinationAddImage(dest, img, nil)
            CGImageDestinationFinalize(dest)
            print("t=\(t) quads=\(canvas.quads.count) atlas=\(canvas.atlas.width)x\(canvas.atlas.height) -> \(path)")
        }
        print(String(format: "draw avg %.2f ms over %d frames (the first frame fills the atlas)", drawMs / Double(frames), frames))
    }
}
