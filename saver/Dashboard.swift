import Foundation

// The dashboard: a control-room style system monitor. Redrawn from scratch every frame into a
// `Canvas`. Layout is in design units (1000 tall, `Geometry.w` wide); see `draw`.
//
// Interface design reference: EVA-UI, https://www.ff.bio/ui/evangelion (Original theme). The
// palette in `P` uses that theme's colour tokens; the panels are modelled on its components.

enum P {
    static let surface = Color(hex: 0x0b0607)
    static let surface2 = Color(hex: 0x12090a)
    static let accent = Color(hex: 0xf08724)
    static let ink = Color(hex: 0xf4e8dc)
    static let muted = ink.a(0.62)
    static let mint = Color(hex: 0x5ee39b)
    static let alert = Color(hex: 0xe31c18)
    static let hot = Color(hex: 0xff2a1c)            // lit segments of the clock
    static let blue = Color(hex: 0x4c96ff)
    static let sky = Color(hex: 0x7db8ff)
    static let yellow = Color(hex: 0xf2b01e)
    static let dark = Color(hex: 0x060405)
    static let border = accent.a(0.5)
    static let borderSoft = accent.a(0.26)
    static let unlit = Color(hex: 0x1d0b0a)

    static func level(_ l: Level) -> Color { l == .critical ? alert : l == .caution ? yellow : mint }
}

/// Colour themes. `mono` is the same picture turned black and white by the compositor
/// (see `composite_fs`), so the palette above is shared.
enum Theme: String, CaseIterable {
    case original, mono

    var title: String { self == .mono ? "Mono (black and white)" : "Original" }
}

final class Dashboard {
    var theme = Theme.original
    /// Text on an alarm plate: light on red, but dark once the red has become a mid grey.
    private var onAlert: Color { theme == .mono ? P.dark : P.ink }
    private var lastT = -1.0
    private var cores: [Double] = []
    private var cpu = 0.0
    private var parts = [0.0, 0.0, 0.0, 0.0]          // app, wired, compressed, cached as fractions
    private var hexCells: [(x: Double, y: Double)] = []
    private var hexKey = ""
    private var wavePhase = 0.0                       // advances faster the busier the CPU is
    private var calendar = Calendar(identifier: .gregorian)
    /// 0...1 strength of the red alarm wash for the compositor.
    private(set) var flash = 0.0
    /// The emergency card stays up until this time; `cardSince` is when it last came up.
    private var cardUntil = -1.0
    private var cardSince = -1.0
    /// Seconds the card stays after the last frame with every node critical, so a reading that
    /// hovers around its limit does not make the card come and go.
    private static let cardHold = 5.0
    /// Opacity of the card's black ground: the board stays visible, dimmed, behind the card.
    private static let cardVeil = 0.8
    /// End of the power-on sequence; the card waits for it.
    private static let powerOn = 2.3

    init() { calendar.timeZone = .current }

    // MARK: frame

    func draw(_ c: Canvas, t: Double, tel: Telemetry, now: Date) {
        let prevT = lastT
        ease(t, tel)
        c.begin()
        let card = cardUp(t, tel, since: prevT)
        let W = c.geo.w
        let m = 24.0, g = 14.0
        let full = W - 2 * m
        let level = tel.valid ? tel.level : .nominal
        let beat = t.truncatingRemainder(dividingBy: 1) < 0.5
        flash = level == .critical ? (beat ? 1 : 0.25) : 0

        appear(c, t, 0)
        header(c, R(m, 20, full, 52), tel, level, beat)

        // row 1: clock, four stat tiles
        let y1 = 86.0, h1 = 262.0
        let leftW = ((full - g) * 0.47).rounded()
        let rightX = m + leftW + g, rightW = full - leftW - g
        appear(c, t, 1)
        clock(c, R(m, y1, leftW, h1), tel, t, now, level)
        let tw = (rightW - g) / 2, th = (h1 - g) / 2
        let cpuCol = tel.cpuLevel == .critical ? P.alert : P.mint
        let memCol = tel.memLevel == .critical ? P.alert : P.accent
        appear(c, t, 2)
        tile(c, R(rightX, y1, tw, th), "CPU LOAD", "負荷率", tel.valid ? pct(tel.cpu) : "--.-", "%", cpuCol,
             tel.valid ? "USER \(pct(tel.user)) · SYS \(pct(tel.system)) · IDLE \(pct(1 - tel.cpu))" : "AWAITING SIGNAL")
        appear(c, t, 3)
        tile(c, R(rightX + tw + g, y1, tw, th), "MEMORY USED", "使用率", pct(tel.memFrac), "%", memCol,
             "\(gb(tel.memUsed)) / \(gb(tel.memTotal)) GB")
        appear(c, t, 4)
        tile(c, R(rightX, y1 + th + g, tw, th), "LOAD AVERAGE", "平均負荷", String(format: "%.2f", tel.load[0]), "", P.ink,
             String(format: "5 MIN %.2f · 15 MIN %.2f", tel.load[1], tel.load[2]),
             plate: "\(max(1, tel.cores.count)) CORE")
        appear(c, t, 5)
        let up = uptime(tel, now)
        tile(c, R(rightX + tw + g, y1 + th + g, tw, th), "UPTIME", "稼働時間", up.0, "", P.sky, up.1)

        // row 2: cores, memory, network
        let y2 = y1 + h1 + g, h2 = 312.0
        let w2 = full - 2 * g
        let c2a = (w2 * 0.31).rounded(), c2c = (w2 * 0.27).rounded(), c2b = w2 - c2a - c2c
        appear(c, t, 6)
        coresPanel(c, R(m, y2, c2a, h2), tel, t)
        appear(c, t, 7)
        memoryPanel(c, R(m + c2a + g, y2, c2b, h2), tel, t)
        appear(c, t, 8)
        networkPanel(c, R(m + c2a + g + c2b + g, y2, c2c, h2), tel, t)

        // row 3: field, harmonics, triad
        let y3 = y2 + h2 + g, h3 = 976 - y3
        let w3 = full - 2 * g
        let wa = (w3 * 0.31).rounded(), wb = (w3 * 0.35).rounded(), wc = w3 - wa - wb
        appear(c, t, 9)
        fieldPanel(c, R(m, y3, wa, h3), tel, t)
        appear(c, t, 10)
        harmonicsPanel(c, R(m + wa + g, y3, wb, h3), tel)
        appear(c, t, 11)
        triadPanel(c, R(m + wa + g + wb + g, y3, wc, h3), tel)
        c.alpha = 1
        if card { emergencyCard(c, t) }
    }

    /// Panels switch on one after another with a short flicker.
    private func appear(_ c: Canvas, _ t: Double, _ i: Int) {
        let s = (t - 0.3 - Double(i) * 0.13) / 0.45
        if s >= 1 { c.alpha = 1 } else if s <= 0 { c.alpha = 0 } else if s < 0.55 {
            c.alpha = h01(Int(t * 30), i * 31 + 7) > 0.45 ? 0.85 : 0.12
        } else {
            c.alpha = Float(0.7 + 0.3 * s)
        }
    }

    private func ease(_ t: Double, _ tel: Telemetry) {
        let dt = lastT < 0 ? 1 : clamp(t - lastT, 0, 1)
        lastT = t
        let a = 1 - exp(-dt * 5)
        if cores.count != tel.cores.count { cores = tel.cores }
        for i in cores.indices { cores[i] += (tel.cores[i] - cores[i]) * a }
        cpu += (tel.cpu - cpu) * a
        wavePhase += dt * (0.35 + 2.4 * cpu)
        let total = max(1, tel.memTotal)
        let target = [tel.app / total, tel.wired / total, tel.compressed / total, tel.cached / total]
        for i in 0..<4 { parts[i] += (target[i] - parts[i]) * a }
    }

    // MARK: formatting

    private func pct(_ x: Double) -> String { String(format: "%.1f", clamp(x, 0, 1) * 100) }
    private func gb(_ bytes: Double) -> String { String(format: "%.2f", bytes / 1_073_741_824) }

    private func uptime(_ tel: Telemetry, _ now: Date) -> (String, String) {
        guard tel.boot > 0 else { return ("--:--", "BOOT TIME UNKNOWN") }
        let s = max(0, Int(now.timeIntervalSince1970 - tel.boot))
        let d = s / 86400, h = s % 86400 / 3600, mi = s % 3600 / 60
        let value = d > 0 ? String(format: "%dD %02d:%02d", d, h, mi) : String(format: "%02d:%02d:%02d", h, mi, s % 60)
        let thermal = ["NOMINAL", "FAIR", "SERIOUS", "CRITICAL"][min(3, max(0, tel.thermal))]
        return (value, "THERMAL \(thermal) · SWAP \(gb(tel.swapUsed)) GB")
    }

    // MARK: shared pieces

    /// Bordered panel with a title strip. Returns the body rectangle.
    private func panel(_ c: Canvas, _ r: R, _ title: String, right: String = "") -> R {
        let hh = 36.0
        c.fill(r, P.surface)
        c.fill(R(r.x, r.y, r.w, hh), P.surface2)
        c.frame(r, P.border)
        c.hline(r.x, r.maxX, r.y + hh - 1, P.border)
        c.text(title, r.x + 16, r.y + 23.5, .label, 13.5, P.accent, track: 0.12)
        if !right.isEmpty { c.text(right, r.maxX - 16, r.y + 23, .mono, 11.5, P.accent.a(0.8), align: .right, track: 0.06) }
        return R(r.x, r.y + hh, r.w, r.h - hh)
    }

    /// Bordered track with a fill, like the reference's progress bars.
    private func bar(_ c: Canvas, _ r: R, _ frac: Double, _ col: Color) {
        c.frame(r, P.border)
        let inner = r.inset(2.5)
        let w = inner.w * clamp(frac, 0, 1)
        if w * c.k >= 1 { c.fill(R(inner.x, inner.y, w, inner.h), col) }
    }

    /// Small status plate. Filled plates carry dark text.
    private func plate(_ c: Canvas, _ r: R, _ text: String, _ col: Color, filled: Bool, size: Double = 12) {
        if filled {
            c.fill(r, col)
            c.text(text, r.midX, r.midY + size * 0.36, .bold, size, P.dark, align: .center, track: 0.1)
        } else {
            c.fill(r, col.a(0.08))
            c.frame(r, col, 1.2)
            c.text(text, r.midX, r.midY + size * 0.36, .bold, size, col, align: .center, track: 0.1)
        }
    }

    /// Diagonal warning stripes inside `r`.
    private func hazard(_ c: Canvas, _ r: R, _ col: Color, phase: Double = 0, period: Double = 20) {
        c.fill(r, Color(hex: 0x140803))
        c.clipped(r) {
            var x = r.x - r.h - period + phase.truncatingRemainder(dividingBy: period)
            while x < r.maxX {
                c.quad(x, r.maxY, period / 2, 0, r.h, -r.h, col)
                x += period
            }
        }
    }

    private func labelValue(_ c: Canvas, _ x0: Double, _ x1: Double, _ y: Double, _ label: String, _ value: String,
                            _ valueCol: Color = P.ink) {
        c.text(label, x0, y, .label, 13.5, P.accent, track: 0.1)
        c.text(value, x1, y, .mono, 13, valueCol, align: .right, track: 0.02)
    }

    // MARK: header

    private func header(_ c: Canvas, _ r: R, _ tel: Telemetry, _ level: Level, _ beat: Bool) {
        c.fill(r, P.surface)
        c.frame(r, P.borderSoft)
        var x = r.x + 18
        x += c.text("統合戦術盤", x, r.midY + 7.5, .mincho, 21, P.accent, track: 0.05) + 26
        c.text("UNIT \(tel.chip) · ACTIVE", x, r.midY + 5, .bold, 14.5, P.ink, track: 0.1)

        // right to left: state plate, then the segmented level indicator
        var rx = r.maxX - 14
        let ph = 30.0, py = r.midY - ph / 2
        let (word, col): (String, Color) = level == .critical ? ("EMERGENCY", P.alert)
            : level == .caution ? ("CAUTION", P.yellow) : ("ALL GREEN", P.mint)
        let pw = c.measure(word, .bold, 13, track: 0.1) + 34
        let pr = R(rx - pw, py, pw, ph)
        if level == .critical {
            c.fill(pr, beat ? P.alert : P.alert.a(0.35))
            c.text(word, pr.midX, pr.midY + 4.7, .bold, 13, beat ? onAlert : P.alert, align: .center, track: 0.1)
        } else {
            plate(c, pr, word, col, filled: level == .caution, size: 13)
        }
        rx -= pw + 12

        let cells = ["STANDBY", "NOMINAL", "CAUTION", "CRITICAL"]
        let active = !tel.valid ? 0 : level.rawValue + 1
        let widths = cells.map { c.measure($0, .bold, 12, track: 0.08) + 26 }
        let total = widths.reduce(0, +)
        var cx = rx - total
        let seg = R(cx, py + 2, total, ph - 4)
        for (i, name) in cells.enumerated() {
            let cell = R(cx, seg.y, widths[i], seg.h)
            if i == active {
                let fillCol = i == 3 ? P.alert : i == 2 ? P.yellow : i == 1 ? P.mint : P.ink
                c.fill(cell, fillCol)
                c.text(name, cell.midX, cell.midY + 4.3, .bold, 12, P.dark, align: .center, track: 0.08)
            } else {
                c.text(name, cell.midX, cell.midY + 4.3, .bold, 12, P.ink, align: .center, track: 0.08)
            }
            if i > 0 { c.vline(cx, seg.y, seg.maxY, P.ink.a(0.5)) }
            cx += widths[i]
        }
        c.frame(seg, P.ink, 1.2)
    }

    // MARK: clock

    private static let masks = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]

    /// One slanted seven-segment digit with its top-left at (x, y).
    private func seg7(_ c: Canvas, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ digit: Int,
                      _ on: Color, _ off: Color, _ tag: String) {
        let T = w * 0.215, q = w * 0.03, ym = h / 2, shear = 0.115
        let b: [(Double, Double)] = [(w, q), (w, ym - T / 2 - q), (w - T / 2, ym - q), (w - T, ym - T / 2 - q), (w - T, T + q)]
        let a: [(Double, Double)] = [(q, 0), (w - q, 0), (w - q - T, T), (q + T, T)]
        let mid: [(Double, Double)] = [(T / 2 + q, ym), (T + q, ym - T / 2), (w - T - q, ym - T / 2),
                                       (w - T / 2 - q, ym), (w - T - q, ym + T / 2), (T + q, ym + T / 2)]
        let flipY = { (p: [(Double, Double)]) in p.map { ($0.0, h - $0.1) } }
        let flipX = { (p: [(Double, Double)]) in p.map { (w - $0.0, $0.1) } }
        let segs = [a, b, flipY(b), flipY(a), flipX(flipY(b)), flipX(b), mid]
        let mask = digit >= 0 && digit < 10 ? Dashboard.masks[digit] : 0
        for (i, s) in segs.enumerated() {
            let pts = s.map { (x + $0.0 + (h - $0.1) * shear, y + $0.1) }
            c.poly("\(tag)\(i)", pts, mask >> i & 1 == 1 ? on : off)
        }
    }

    /// Colours of the clock panel for one state: frame and text, lit segments, unlit segments, backdrop.
    private struct ClockTint {
        let base, lit, ghost, back: Color

        init(_ level: Level) {
            switch level {
            case .nominal:
                base = P.mint; lit = Color(hex: 0x74f7ad); ghost = Color(hex: 0x081a10); back = Color(hex: 0x030705)
            case .caution:
                base = P.yellow; lit = Color(hex: 0xffc21f); ghost = Color(hex: 0x1a1305); back = Color(hex: 0x070502)
            case .critical:
                base = P.alert; lit = P.hot; ghost = Color(hex: 0x1a0706); back = Color(hex: 0x070303)
            }
        }
    }

    /// The clock takes the colour of the overall state: mint, yellow, then red.
    private func clock(_ c: Canvas, _ r: R, _ tel: Telemetry, _ t: Double, _ now: Date, _ level: Level) {
        let tint = ClockTint(level)
        let red = tint.base, ghost = tint.ghost, hot = tint.lit
        c.fill(r, tint.back)
        c.frame(r, red, 2)
        c.fill(R(r.x, r.y, r.w, 12), red)

        let d = calendar.dateComponents([.year, .month, .day, .weekday, .hour, .minute, .second, .nanosecond], from: now)
        let pw = 170.0, px = r.maxX - 16 - pw
        let x0 = r.x + 18
        let jw = c.text("現在時刻", x0, r.y + 43, .mincho, 19, red, track: 0.04)
        c.text("LOCAL TIME", x0 + jw + 16, r.y + 41.5, .medium, 14, red, track: 0.12)
        let days = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
        let date = String(format: "%04d.%02d.%02d %@", d.year ?? 0, d.month ?? 0, d.day ?? 0,
                          days[((d.weekday ?? 1) - 1) % 7])
        c.text(date, px - 18, r.y + 41.5, .mono, 14, red, align: .right, track: 0.06)

        // HH:MM large, :SS smaller on the same baseline
        let room = px - 18 - x0
        let s = min(1, room / 486)
        let bw = 70 * s, bh = 126 * s, sw = 50 * s, sh = 90 * s
        let gap = 13 * s, colon = 34 * s
        let top = r.y + 60 + (126 - bh) / 2
        let h = d.hour ?? 0, mi = d.minute ?? 0, se = d.second ?? 0
        let blink = (d.nanosecond ?? 0) < 500_000_000
        var x = x0 + 2
        let dots = { (cx: Double, y: Double, hh: Double, rad: Double, lit: Bool) in
            for f in [0.3, 0.7] {
                let yy = y + hh * f
                c.disc(cx + (hh - hh * f) * 0.115, yy, rad, lit ? hot : ghost)
            }
        }
        seg7(c, x, top, bw, bh, h / 10, hot, ghost, "S7b"); x += bw + gap
        seg7(c, x, top, bw, bh, h % 10, hot, ghost, "S7b"); x += bw
        dots(x + colon / 2, top, bh, 7.5 * s, blink); x += colon
        seg7(c, x, top, bw, bh, mi / 10, hot, ghost, "S7b"); x += bw + gap
        seg7(c, x, top, bw, bh, mi % 10, hot, ghost, "S7b"); x += bw
        dots(x + colon * 0.45, top + bh - sh, sh, 5.5 * s, true); x += colon * 0.9
        let st = top + bh - sh
        seg7(c, x, st, sw, sh, se / 10, hot, ghost, "S7s"); x += sw + gap * 0.75
        seg7(c, x, st, sw, sh, se % 10, hot, ghost, "S7s")

        // load band strip
        let strip = R(x0, r.maxY - 16 - 42, room, 42)
        let names = ["IDLE", "LOW", "NORMAL", "HIGH", "DANGER"]
        let band = !tel.valid ? -1 : cpu < 0.05 ? 0 : cpu < 0.25 ? 1 : cpu < 0.6 ? 2 : cpu < 0.85 ? 3 : 4
        c.frame(strip, red, 3)
        let cw = (strip.w - 3) / 5
        for i in 0..<5 {
            let cell = R(strip.x + 3 + cw * Double(i), strip.y + 3, cw - 3, strip.h - 6)
            if i > 0 { c.fill(R(cell.x - 3, strip.y, 3, strip.h), red) }
            let on = i == band
            c.text(names[i], cell.midX, cell.y + 17, .bold, 12, on ? hot : red.a(0.5), align: .center, track: 0.06)
            c.fill(R(cell.x + 4, cell.maxY - 12, cell.w - 8, 8), on ? hot : red.a(0.13))
        }

        // power source plates
        let internalOn = tel.hasBattery && tel.onBattery
        var note = tel.hasBattery ? String(format: "%.0f%%", tel.battery * 100) : ""
        if internalOn, let mins = tel.minutesLeft { note += String(format: " · %d:%02d", mins / 60, mins % 60) }
        powerPlate(c, R(px, r.y + 30, pw, 76), "内部", "INTERNAL", active: internalOn, note: note, tint)
        let midR = R(px, r.y + 114, pw, 42)
        c.frame(midR, red, 1.5)
        c.text("主電源供給システム", midR.x + 11, midR.y + 20, .mincho, 13.5, red, track: 0.02)
        c.text("MAIN ENERGY SUPPLY SYSTEM", midR.x + 11, midR.y + 33, .medium, 9.2, red, track: 0.07)
        powerPlate(c, R(px, r.y + 164, pw, 76), "外部", "EXTERNAL", active: !internalOn, note: "", tint)
    }

    private func powerPlate(_ c: Canvas, _ r: R, _ jp: String, _ en: String, active: Bool, note: String, _ tint: ClockTint) {
        let col = active ? tint.base : tint.base.a(0.3)
        c.frame(r, col, active ? 2 : 1.5)
        c.text(jp, r.x + 12, r.y + 43, .mincho, 34, active ? tint.lit : col, track: 0.02)
        c.text(en, r.x + 13, r.y + 63, .medium, 13.5, col, track: 0.14)
        if active {
            let sw = 62.0
            let sr = R(r.maxX - sw - 2, r.y + 2, sw, r.h - 4)
            c.clipped(sr) {
                var x = sr.x - sr.h
                while x < sr.maxX {
                    c.quad(x, sr.maxY, 13, 0, sr.h, -sr.h, tint.lit)
                    x += 26
                }
            }
        }
        // battery charge (and time left while discharging), bottom right
        if !note.isEmpty {
            let nw = c.measure(note, .mono, 11) + 10
            if active { c.fill(R(r.maxX - nw - 5, r.maxY - 21, nw, 16), tint.back) }
            c.text(note, r.maxX - 10, r.maxY - 9, .mono, 11, active ? tint.lit : col, align: .right)
        }
    }

    // MARK: stat tiles

    private func tile(_ c: Canvas, _ r: R, _ label: String, _ jp: String, _ value: String, _ unit: String,
                      _ col: Color, _ sub: String, plate plateText: String? = nil) {
        c.fill(r, P.surface)
        c.frame(r, P.border)
        c.text(label, r.x + 18, r.y + 31, .label, 13.5, P.muted, track: 0.1)
        if let p = plateText {
            let w = c.measure(p, .bold, 12, track: 0.1) + 22
            let pr = R(r.maxX - 18 - w, r.y + 14, w, 24)
            c.fill(pr, P.blue.a(0.14))
            c.frame(pr, P.blue, 1.2)
            c.text(p, pr.midX, pr.midY + 4.4, .bold, 12, P.sky, align: .center, track: 0.1)
        } else {
            c.text(jp, r.maxX - 18, r.y + 32, .mincho, 15, P.accent, align: .right, track: 0.04)
        }
        let w = c.text(value, r.x + 17, r.y + 86, .bold, 52, col, track: 0.01)
        if !unit.isEmpty { c.text(unit, r.x + 17 + w + 3, r.y + 86, .bold, 52, col) }
        if plateText != nil {
            c.text(jp, r.maxX - 18, r.y + 84, .mincho, 15, P.accent, align: .right, track: 0.04)
        }
        c.text(sub, r.x + 18, r.y + 109, .mono, 12.5, P.muted, track: 0.03)
    }

    // MARK: cores

    private func coresPanel(_ c: Canvas, _ r: R, _ tel: Telemetry, _ t: Double) {
        let n = max(1, cores.count)
        let body = panel(c, r, "PROCESSOR CORES // 演算核", right: "\(n) LOGICAL · 1 HZ")
        let x0 = body.x + 18, x1 = body.maxX - 18
        let top = body.y + 18
        let gap = n > 24 ? 3.0 : n > 12 ? 7.0 : 12.0
        let bw = (x1 - x0 - gap * Double(n - 1)) / Double(n)
        let segs = 10, sh = 10.4, sg = 4.0
        let barsH = Double(segs) * sh + Double(segs - 1) * sg
        for i in 0..<n {
            let v = cores.isEmpty ? 0 : cores[i]
            let hotCore = v >= 0.85
            // any activity lights the first segment; otherwise round to the nearest tenth
            let lit = v <= 0.015 ? 0 : max(1, Int((v * Double(segs)).rounded()))
            let x = x0 + Double(i) * (bw + gap)
            for s in 0..<segs {
                let y = top + Double(segs - 1 - s) * (sh + sg)
                let col = s < lit ? (hotCore ? P.alert : P.mint) : (s >= 8 ? Color(hex: 0x180808) : P.unlit)
                c.fill(R(x, y, bw, sh), col)
            }
            if bw * c.k >= 9 || i.isMultiple(of: 2) {
                c.text(String(format: "%02d", i), x + bw / 2, top + barsH + 17, .bold, 12.5,
                       hotCore ? P.alert : P.muted, align: .center, track: 0.04)
            }
        }
        // limit line at 80 %
        let ly = top + 2 * (sh + sg) - sg / 2 - 1
        c.hline(x0 - 7, x1 + 7, ly, P.alert, 1.6)

        // load history strip: all cores (amber) and the system share (yellow), last 120 s
        let y = top + barsH + 46
        labelValue(c, x0, x1, y, "LOAD // 負荷履歴",
                   tel.valid ? "USER \(pct(tel.user)) · SYS \(pct(tel.system)) · 120 S" : "--")
        let strip = R(x0, y + 9, x1 - x0, body.maxY - 16 - y - 9)
        c.fill(strip, Color(hex: 0x0d0906))
        var gx = strip.x + 2
        while gx < strip.maxX - 2 {
            c.fill(R(gx, strip.midY, 2, 1), P.accent.a(0.25))
            c.fill(R(gx, strip.y + strip.h * 0.15, 2, 1), P.alert.a(0.5))
            gx += 6
        }
        let plot = strip.inset(1, 2)
        let load = series(tel.cpuHist, tel, t, plot, lo: 0, hi: 1)
        let sysLoad = series(tel.sysHist, tel, t, plot, lo: 0, hi: 1)
        c.clipped(strip) {
            c.area(load, plot.maxY, P.accent.a(0.28))
            c.polyline(sysLoad, Color(hex: 0xf5d76e), 1.2)
            c.polyline(load, P.accent, 1.7)
        }
        c.frame(strip, P.borderSoft)
        c.vline(strip.maxX - 1.5, strip.y - 3, strip.maxY + 3, P.accent, 1.5)
    }

    // MARK: memory

    private func memoryPanel(_ c: Canvas, _ r: R, _ tel: Telemetry, _ t: Double) {
        let body = panel(c, r, "MEMORY ALLOCATION // 主記憶配分", right: "\(Int((tel.memTotal / 1_073_741_824).rounded())) GB INSTALLED")
        let x0 = body.x + 18
        let split = (body.w * 0.6).rounded()
        let x1 = body.x + split
        let cols = [P.mint, P.accent, P.yellow, P.blue]

        // stacked composition bar
        var y = body.y + 30
        labelValue(c, x0, x1, y, "ALLOCATION // 配分", "\(gb(tel.memUsed)) / \(gb(tel.memTotal)) GB")
        let track = R(x0, y + 9, x1 - x0, 22)
        c.frame(track, P.border)
        let inner = track.inset(2.5)
        var sx = inner.x
        for i in 0..<4 {
            let w = inner.w * clamp(parts[i], 0, 1)
            if w * c.k >= 2 { c.fill(R(sx, inner.y, w - 1.2, inner.h), i == 3 ? cols[i].a(0.55) : cols[i]) }
            sx += w
        }

        // one bar per class
        let rows: [(String, Double, Int)] = [
            ("APP MEMORY // 応用領域", tel.app, 0), ("WIRED // 固定領域", tel.wired, 1),
            ("COMPRESSED // 圧縮領域", tel.compressed, 2), ("CACHED FILES // 保持領域", tel.cached, 3),
            ("FREE // 空き領域", max(0, tel.memTotal - tel.memUsed - tel.cached), 4),
        ]
        y += 60
        for row in rows {
            let col = row.2 < 4 ? cols[row.2] : P.ink.a(0.4)
            let frac = row.2 < 4 ? parts[row.2] : max(0, 1 - parts.reduce(0, +))
            c.fill(R(x0, y - 9.5, 9, 9), col)
            c.text(row.0, x0 + 16, y, .label, 13.5, P.accent, track: 0.1)
            c.text(gb(row.1) + " GB", x1, y, .mono, 13, P.ink, align: .right, track: 0.02)
            bar(c, R(x0, y + 7, x1 - x0, 10), frac, col)
            y += 37
        }

        // right column: pressure, swap, history strip
        let rx0 = x1 + 26, rx1 = body.maxX - 18
        c.vline(x1 + 13, body.y + 16, body.maxY - 16, P.borderSoft)
        var ry = body.y + 30
        c.text("PRESSURE // 記憶圧", rx0, ry, .label, 13.5, P.accent, track: 0.1)
        let lvl = tel.memLevel
        let word = tel.pressure == 0 ? (lvl == .nominal ? "NOMINAL" : lvl == .caution ? "WARNING" : "CRITICAL")
            : tel.pressure >= 4 ? "CRITICAL" : tel.pressure == 2 ? "WARNING" : "NOMINAL"
        let jp = lvl == .critical ? "限界" : lvl == .caution ? "警告" : "正常"
        let pr = R(rx0, ry + 10, rx1 - rx0, 34)
        if lvl == .nominal {
            c.fill(pr, P.mint.a(0.07))
            c.frame(pr, P.mint, 1.4)
        } else {
            c.fill(pr, P.level(lvl))
        }
        let tc = lvl == .nominal ? P.mint : P.dark
        c.text(word, pr.x + 13, pr.midY + 5.2, .bold, 15, tc, track: 0.1)
        c.text(jp, pr.maxX - 13, pr.midY + 5.6, .mincho, 15, tc, align: .right, track: 0.1)

        ry += 76
        c.text("SWAP USED // 退避領域", rx0, ry, .label, 13.5, P.accent, track: 0.1)
        let swapCol = tel.swapUsed > 0.5 * 1_073_741_824 ? P.yellow : P.sky
        let sw = c.text(gb(tel.swapUsed), rx0 - 1, ry + 42, .bold, 40, swapCol, track: 0.01)
        c.text("GB", rx0 + sw + 7, ry + 42, .bold, 20, swapCol, track: 0.06)
        c.text("OF \(gb(tel.swapTotal))", rx1, ry + 42, .mono, 12.5, P.muted, align: .right)

        ry += 72
        c.text("USED // 使用履歴", rx0, ry, .label, 13.5, P.accent, track: 0.1)
        c.text("120 S", rx1, ry, .mono, 11.5, P.muted, align: .right)
        let strip = R(rx0, ry + 9, rx1 - rx0, body.maxY - 18 - ry - 9)
        c.fill(strip, Color(hex: 0x0a0d0b))
        c.fill(R(strip.x, strip.y + strip.h * 0.33, strip.w, strip.h * 0.34), P.mint.a(0.07))
        c.hline(strip.x, strip.maxX, strip.midY, P.mint.a(0.22))
        c.frame(strip, P.borderSoft)
        c.vline(strip.maxX - 1.5, strip.y - 3, strip.maxY + 3, P.accent, 1.5)
        let pts = series(tel.memHist, tel, t, strip.inset(1, 4), lo: 0, hi: 1)
        c.clipped(strip) { c.polyline(pts, lvl == .critical ? P.alert : Color(hex: 0xf5d76e), 1.6) }
    }

    /// History samples as chart points that slide left smoothly between samples.
    private func series(_ hist: [Double], _ tel: Telemetry, _ t: Double, _ p: R, lo: Double, hi: Double) -> [(Double, Double)] {
        guard !hist.isEmpty else { return [] }
        let step = p.w / Double(Telemetry.historyCount - 1)
        let age = clamp(t - tel.sampleTime, 0, 1)
        let n = hist.count
        var pts: [(Double, Double)] = []
        pts.reserveCapacity(n + 1)
        for i in 0..<n {
            let x = p.maxX - (Double(n - 1 - i) + age) * step
            if x < p.x - step { continue }
            pts.append((x, p.maxY - clamp((hist[i] - lo) / (hi - lo), 0, 1) * p.h))
        }
        if let last = pts.last { pts.append((p.maxX, last.1)) }
        return pts
    }

    // MARK: network

    /// Bytes per second as a value and a unit.
    private func rate(_ bps: Double) -> (String, String) {
        if bps >= 1_048_576 * 100 { return (String(format: "%.0f", bps / 1_048_576), "MB/S") }
        if bps >= 1_048_576 { return (String(format: "%.1f", bps / 1_048_576), "MB/S") }
        if bps >= 1024 { return (String(format: "%.0f", bps / 1024), "KB/S") }
        return (String(format: "%.0f", bps), "B/S")
    }

    private func size(_ bytes: Double) -> String {
        bytes >= 1_073_741_824 ? String(format: "%.2f GB", bytes / 1_073_741_824)
            : bytes >= 1_048_576 ? String(format: "%.0f MB", bytes / 1_048_576) : String(format: "%.0f KB", bytes / 1024)
    }

    private func networkPanel(_ c: Canvas, _ r: R, _ tel: Telemetry, _ t: Double) {
        let body = panel(c, r, "NETWORK LINK // 通信回線", right: tel.netIface)
        let x0 = body.x + 18, x1 = body.maxX - 18, mid = body.midX + 4
        let down = rate(tel.netDown), up = rate(tel.netUp)
        c.text("DOWNLINK // 受信", x0, body.y + 30, .label, 13.5, P.accent, track: 0.1)
        var w = c.text(down.0, x0 - 1, body.y + 74, .bold, 42, P.sky, track: 0.01)
        c.text(down.1, x0 + w + 7, body.y + 74, .bold, 17, P.sky, track: 0.06)
        c.vline(mid - 13, body.y + 16, body.y + 82, P.borderSoft)
        c.text("UPLINK // 送信", mid, body.y + 30, .label, 13.5, P.accent, track: 0.1)
        w = c.text(up.0, mid - 1, body.y + 74, .bold, 42, P.accent, track: 0.01)
        c.text(up.1, mid + w + 7, body.y + 74, .bold, 17, P.accent, track: 0.06)

        // mirrored scope: downlink above the centre line, uplink below
        let p = R(x0, body.y + 96, x1 - x0, body.h - 96 - 40)
        let peakRaw = max(102_400, (tel.netDownHist + tel.netUpHist).max() ?? 0)
        // round the scale up to 1 / 2 / 5 x 10^n of the unit it will be shown in
        let unit = peakRaw >= 1_048_576 ? 1_048_576.0 : 1024.0
        let mag = pow(10, floor(log10(peakRaw / unit)))
        let peak = [1, 2, 5, 10].map { $0 * mag * unit }.first { $0 >= peakRaw } ?? peakRaw
        c.fill(p, Color(hex: 0x07090d))
        for f in [0.25, 0.75] {
            var x = p.x + 2
            while x < p.maxX - 2 {
                c.fill(R(x, p.y + p.h * f, 2, 1), P.accent.a(0.22))
                x += 6
            }
        }
        c.hline(p.x, p.maxX, p.midY, P.ink.a(0.45))
        let upper = R(p.x, p.y + 4, p.w, p.h / 2 - 4)
        let dn = series(tel.netDownHist, tel, t, upper, lo: 0, hi: peak)
        let upPts = series(tel.netUpHist, tel, t, upper, lo: 0, hi: peak).map { ($0.0, 2 * p.midY - $0.1) }
        c.clipped(p) {
            c.area(dn, p.midY, P.blue.a(0.26))
            c.polyline(dn, P.sky, 1.6)
            // the area helper fills down to a baseline, so the lower half is filled from the centre line
            for i in 1..<max(1, upPts.count) {
                let a = upPts[i - 1], b = upPts[i]
                c.fill(R(a.0, p.midY, max(b.0 - a.0, 1 / c.k), max(0, (a.1 + b.1) / 2 - p.midY)), P.accent.a(0.26))
            }
            c.polyline(upPts, P.accent, 1.6)
        }
        c.frame(p, P.borderSoft)
        c.vline(p.maxX - 1.5, p.y - 3, p.maxY + 3, P.accent, 1.5)
        let pk = rate(peak)
        c.text("RX", p.x + 7, p.y + 15, .bold, 11, P.sky, track: 0.1)
        c.text("TX", p.x + 7, p.maxY - 7, .bold, 11, P.accent, track: 0.1)
        c.text("SCALE \(pk.0) \(pk.1)", p.maxX - 9, p.y + 15, .mono, 10.5, P.muted, align: .right)

        let fy = body.maxY - 15
        c.text("LAST 120 S", x0, fy, .mono, 11.5, P.muted, track: 0.04)
        c.text("RX \(size(tel.netRx)) · TX \(size(tel.netTx))", x1, fy, .mono, 11.5, P.muted, align: .right, track: 0.02)
    }

    // MARK: phase harmonics

    /// One wave per logical core: amplitude is the core's load, and the waves fan out in phase the
    /// more unevenly the cores are loaded.
    private func harmonicsPanel(_ c: Canvas, _ r: R, _ tel: Telemetry) {
        let n = max(1, cores.count)
        let mean = cores.reduce(0, +) / Double(n)
        let sd = (cores.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(n)).squareRoot()
        let sync = clamp(1 - sd / 0.5, 0, 1)
        let body = panel(c, r, "PHASE HARMONICS // 同調波形",
                         right: tel.valid ? String(format: "%d WAVES · SYNC %.1f%%", n, sync * 100) : "NO SIGNAL")
        let p = R(body.x, body.y + 14, body.w, body.h - 14 - 36)
        c.fill(p, Color(hex: 0x050304))
        c.hline(p.x, p.maxX, p.y, P.ink, 2)
        c.hline(p.x, p.maxX, p.maxY - 2, P.ink, 2)
        for fy in [0.11, 0.5, 0.89] {
            for col in 0..<4 {
                let x = p.x + p.w * (Double(col) + 0.9) / 4.8, y = p.y + p.h * fy
                c.hline(x - 5.5, x + 5.5, y, P.ink.a(0.6))
                c.vline(x, y - 5.5, y + 5.5, P.ink.a(0.6))
            }
        }

        let span = 2.5 * Double.pi                    // phase shown across the panel
        let spread = 0.55 + 2.6 * (1 - sync)          // phase fan of the whole bundle
        let amp = p.h / 2 - 20
        let steps = 80
        let norm = tanh(1.7)
        let curve = { (phi: Double, a: Double) -> [(Double, Double)] in
            (0...steps).map { s in
                let u = Double(s) / Double(steps)
                let th = (u - 0.5) * span - self.wavePhase - phi
                return (p.x + u * p.w, p.midY - a * tanh(1.7 * sin(th)) / norm)
            }
        }
        let pink = Color(hex: 0xe8468a), violet = Color(hex: 0x4c7dff)
        c.clipped(p.inset(0, 4)) {
            // faint echoes outside the bundle
            for g in 1...5 {
                let off = spread / 2 + Double(g) * 0.2
                let a = (0.22 + 0.78 * mean) * amp
                c.polyline(curve(off, a), P.alert.a(0.34 - Double(g) * 0.045), 1)
                c.polyline(curve(-off, a), P.alert.a(0.34 - Double(g) * 0.045), 1)
            }
            for i in 0..<n {
                let f = n > 1 ? Double(i) / Double(n - 1) : 0.5
                let phi = (f - 0.5) * spread
                let v = cores.isEmpty ? 0 : cores[i]
                let a = (0.22 + 0.78 * v) * amp          // an idle core still draws a shallow wave
                let hot = v >= 0.85
                let col = hot ? P.hot : f < 0.5 ? P.accent.mix(pink, f * 2) : pink.mix(violet, f * 2 - 1)
                c.polyline(curve(phi, a), col.a(0.92), hot ? 2 : 1.3)
                // a ring where every third wave crosses the centre line
                if i % 2 == 1 {
                    for kk in -2...2 {
                        let u = 0.5 + (self.wavePhase + phi + Double(kk) * 2 * Double.pi).truncatingRemainder(dividingBy: 4 * Double.pi) / span
                        guard u > -0.05, u < 1.05 else { continue }
                        let ry = ((6 + a * 0.55) / 5).rounded() * 5
                        c.ellipse(p.x + u * p.w, p.midY, 5, ry, pink.a(0.8), stroke: 1)
                    }
                }
            }
        }

        // phase axis
        let ay = p.maxY + 1
        for d in stride(from: -180, through: 180, by: 45) {
            let x = p.x + p.w * (0.5 + Double(d) / 360 * (2 * Double.pi / span))
            let major = d.isMultiple(of: 90)
            c.vline(x, ay, ay + (major ? 7 : 4), P.ink)
            if major {
                c.text(d == 0 ? "0°" : String(format: "%+d°", d), x, ay + 21, .bold, 11.5, P.ink, align: .center, track: 0.04)
            }
        }
    }

    // MARK: hex field

    private func fieldPanel(_ c: Canvas, _ r: R, _ tel: Telemetry, _ t: Double) {
        let body = panel(c, r, "LOAD FIELD // 六角場", right: tel.valid ? "LOAD \(pct(tel.cpu))%" : "NO SIGNAL")
        let f = body.inset(13, 12)
        let lvl = tel.valid ? tel.cpuLevel : .nominal
        let hazCol = lvl == .critical ? P.alert : P.yellow
        let topH = 24.0, botH = 12.0
        let scroll = lvl == .critical ? t * 24 : 0
        hazard(c, R(f.x, f.y, f.w, topH), hazCol, phase: scroll)
        hazard(c, R(f.x, f.maxY - botH, f.w, botH), hazCol, phase: -scroll, period: 16)
        let word = lvl == .critical ? "負荷限界" : lvl == .caution ? "高負荷" : "稼働中"
        let pw = 118.0
        let pr = R(f.x + f.w * 0.36 - pw / 2, f.y, pw, topH)
        c.fill(pr, Color(hex: 0x2a0d05))
        c.frame(pr, hazCol, 1.5)
        c.text(word, pr.midX, pr.midY + 5.2, .mincho, 14, hazCol, align: .center, track: 0.16)

        let area = R(f.x, f.y + topH, f.w, f.h - topH - botH)
        c.fill(area, Color(hex: 0x060a16))
        c.frame(R(f.x, f.y, f.w, f.h), hazCol.a(0.6))

        // honeycomb, ordered outwards from the focus so the lit region grows as a blob
        let rad = 14.0, cw = rad * 1.7320508, pitch = rad * 1.5
        let fxc = area.x + area.w * 0.36, fyc = area.midY
        let key = "\(area.x)/\(area.y)/\(area.w)/\(area.h)"
        if key != hexKey {
            hexKey = key
            var cells: [(x: Double, y: Double)] = []
            let rows = Int(area.h / pitch) + 3, colsN = Int(area.w / cw) + 3
            for row in -1..<rows {
                for col in -1..<colsN {
                    let x = area.x + Double(col) * cw + (row & 1 == 0 ? 0 : cw / 2)
                    let y = area.y + Double(row) * pitch + 4
                    if x < area.x - cw || x > area.maxX + cw || y < area.y - rad || y > area.maxY + rad { continue }
                    cells.append((x, y))
                }
            }
            hexCells = cells.sorted {
                let a = ($0.x - fxc) * ($0.x - fxc) + ($0.y - fyc) * ($0.y - fyc) * 1.6
                let b = ($1.x - fxc) * ($1.x - fxc) + ($1.y - fyc) * ($1.y - fyc) * 1.6
                return a < b
            }
        }
        let litF = cpu * Double(hexCells.count) * 0.82
        let lit = Int(litF)
        c.clipped(area) {
            for cell in hexCells { c.hexagon(cell.x, cell.y, rad, P.blue.a(0.2), stroke: 1) }
            for (j, cell) in hexCells.enumerated() where j <= lit {
                let edge = j == lit ? litF - Double(lit) : 1
                let depth = lit > 0 ? Double(j) / Double(lit + 1) : 0
                let shimmer = 0.78 + 0.22 * sin(t * 2.6 + Double(hash2(j, 17) % 628) / 100)
                let base = lvl == .critical ? Color(hex: 0xff5a3c).mix(P.alert, depth)
                    : Color(hex: 0xffc266).mix(Color(hex: 0xd9560f), depth)
                c.hexagon(cell.x, cell.y, rad - 1.6, base.a(edge * shimmer * (0.95 - 0.35 * depth)))
                c.hexagon(cell.x, cell.y, rad - 1.6, Color(hex: 0xffe2a8).a(edge * 0.5 * (1 - depth)), stroke: 1)
            }
            // rulers
            var y = area.y + 6
            while y < area.maxY {
                let long = Int((y - area.y) / 8).isMultiple(of: 5)
                c.hline(area.x + 5, area.x + (long ? 15 : 10), y, P.mint.a(0.55))
                c.hline(area.maxX - (long ? 15 : 10), area.maxX - 5, y, P.mint.a(0.55))
                y += 8
            }
            c.vline(area.x + 5, area.y + 6, area.maxY - 6, P.mint.a(0.55))
            c.vline(area.maxX - 6, area.y + 6, area.maxY - 6, P.mint.a(0.55))
        }

        // callout
        let bw = min(196.0, area.w * 0.46), bh = 84.0
        let box = R(area.maxX - bw - 26, area.midY - bh / 2 + 6, bw, bh)
        let bc = lvl == .critical ? P.hot : P.accent
        c.round("callF", box, 9, Color(hex: 0x0a0504).a(0.94))
        c.round("callO", box, 9, bc, stroke: 1.6)
        c.round("callI", box.inset(4.5), 6, bc.a(0.85), stroke: 1.2)
        c.text(tel.chip, box.x + 16, box.y + 31, .bold, 23, bc, track: 0.03)
        c.text(lvl == .critical ? "FIELD AT ABSOLUTE LIMIT" : "FIELD IN OPERATION", box.x + 16, box.y + 50, .medium, 14.5, bc, track: 0.03)
        c.hline(box.x + 16, box.maxX - 16, box.y + 57, bc, 1.2)
        c.text("\(max(1, tel.cores.count)) CORES · \(Int((tel.memTotal / 1_073_741_824).rounded())) GB", box.x + 16, box.y + 72, .medium, 11.5, bc, track: 0.05)
    }

    // MARK: triad

    private func triadPanel(_ c: Canvas, _ r: R, _ tel: Telemetry) {
        let body = panel(c, r, "TRIAD CONSENSUS // 三層決議", right: "CPU · MEM · THERMAL")
        let cx = body.midX + 6
        let levels: [Level] = tel.valid ? [tel.cpuLevel, tel.memLevel, tel.thermalLevel] : [.nominal, .nominal, .nominal]
        let approvals = levels.filter { $0 != .critical }.count

        // info block
        let ix = body.x + 18
        c.text("CODE : \(approvals == 3 ? "000" : approvals == 2 ? "201" : "601")", ix, body.y + 34, .bold, 15, P.accent, track: 0.06)
        let info = ["FILE : HOST_STAT", "SAMPLE : 1.0 HZ", "CORES : \(max(1, tel.cores.count))", "PRIORITY : AAA"]
        for (i, s) in info.enumerated() {
            c.text(s, ix, body.y + 52 + Double(i) * 12.5, .mono, 9.6, P.accent.a(0.85), track: 0.1)
        }

        // geometry
        let tw = min(196.0, body.w * 0.37), tx0 = cx - tw / 2, tx1 = cx + tw / 2
        let ty0 = body.y + 16, ty1 = ty0 + 84
        let plateR = R(cx - 54, ty1 + 14, 108, 28)
        let by0 = plateR.maxY - 6, by1 = body.maxY - 16
        let lx0 = body.x + 52, lx1 = cx - 66
        let rx0 = cx + 66, rx1 = body.maxX - 52

        // struts
        let strut = Color(hex: 0x6b3508)
        let link = { (x0: Double, y0: Double, x1: Double, y1: Double) in
            c.line(x0, y0, x1, y1, P.accent, 17)
            c.line(x0, y0, x1, y1, strut, 13)
        }
        link(cx, ty1 - 4, cx, plateR.y + 4)
        link(plateR.x + 8, plateR.midY + 2, lx1 - 18, by0 + 22)
        link(plateR.maxX - 8, plateR.midY + 2, rx0 + 18, by0 + 22)
        c.fill(R((plateR.x + lx1 - 18) / 2 - 5, (plateR.midY + by0 + 24) / 2 - 5, 10, 10), P.mint)
        c.fill(R((plateR.maxX + rx0 + 18) / 2 - 5, (plateR.midY + by0 + 24) / 2 - 5, 10, 10), P.mint)

        // nodes
        let top: [(Double, Double)] = [(tx0, ty0), (tx1, ty0), (tx1, ty0 + 50), (tx1 - 34, ty1), (tx0 + 34, ty1), (tx0, ty0 + 50)]
        let left: [(Double, Double)] = [(lx0, by0), (lx1 - 30, by0), (lx1, by0 + 30), (lx1, by1), (lx0, by1)]
        let right: [(Double, Double)] = [(rx0 + 30, by0), (rx1, by0), (rx1, by1), (rx0, by1), (rx0, by0 + 30)]
        let thermalWord = ["NOMINAL", "FAIR", "SERIOUS", "CRITICAL"][min(3, max(0, tel.thermal))]
        let nodes: [(String, [(Double, Double)], String, String, Double, Double)] = [
            ("triT", top, "CPU·1", tel.valid ? "LOAD \(Int((tel.cpu * 100).rounded()))%" : "LOAD --", cx, ty0 + 40),
            ("triL", left, "MEMORY·2", "LOAD \(Int((tel.memFrac * 100).rounded()))%", (lx0 + lx1) / 2, (by0 + by1) / 2 + 3),
            ("triR", right, "THERMAL·3", thermalWord, (rx0 + rx1) / 2, (by0 + by1) / 2 + 3),
        ]
        for (i, node) in nodes.enumerated() {
            let lvl = levels[i]
            c.poly(node.0, node.1, P.level(lvl))
            c.poly(node.0 + "s", node.1, P.accent, stroke: 2.5)
            let tc = lvl == .critical ? onAlert : P.dark
            c.text(node.2, node.4, node.5, .bold, 20, tc, align: .center, track: 0.04)
            c.text(node.3, node.4, node.5 + 17, .mono, 11, tc.a(0.85), align: .center, track: 0.1)
        }

        // vote tags
        let tag = { (x: Double, y: Double, lvl: Level) in
            let ok = lvl != .critical
            let col = ok ? P.mint : P.alert
            let tr = R(x, y, 24, 44)
            c.fill(tr, P.surface)
            c.frame(tr, P.accent, 1.5)
            c.text(ok ? "可" : "否", tr.midX, tr.y + 19, .mincho, 14, col, align: .center)
            c.text("決", tr.midX, tr.y + 36, .mincho, 14, col, align: .center)
        }
        tag(tx1 + 8, ty0, levels[0])
        tag(lx0 - 32, by0 - 4, levels[1])
        tag(rx1 + 8, by0 - 4, levels[2])

        // centre plate
        c.fill(plateR, P.surface)
        c.frame(plateR, P.accent, 2)
        c.text("TRIAD", plateR.midX, plateR.midY + 5.5, .mincho, 15, P.accent, align: .center, track: 0.12)

        // resolution
        let passed = approvals >= 2
        let ex = body.maxX - 18
        c.text("決議", ex, body.y + 46, .mincho, 28, P.accent, align: .right, track: 0.14)
        let vr = R(ex - 76, body.y + 58, 76, 22)
        let vc = passed ? P.mint : P.alert
        c.fill(vr, vc.a(0.08))
        c.frame(vr, vc, 1.4)
        c.text("\(passed ? "可決" : "否決") \(approvals)/3", vr.midX, vr.midY + 4.6, .mincho, 12.5, vc, align: .center, track: 0.08)
    }

    // MARK: emergency card

    /// True while the emergency card lies over the board: from the frame all three triad nodes are
    /// critical (否決 0/3) until `cardHold` seconds after the last such frame. `prev` is the time
    /// of the previous frame, negative on the first one.
    private func cardUp(_ t: Double, _ tel: Telemetry, since prev: Double) -> Bool {
        if t < prev { cardUntil = -1 }                 // the clock went back: the power-on sequence replays
        if tel.valid && tel.allCritical {
            if t >= cardUntil { cardSince = prev < 0 ? -1 : t }
            cardUntil = t + Dashboard.cardHold
        }
        guard t < cardUntil, t >= Dashboard.powerOn else { return false }
        // it cuts in with a short flicker, like the panels
        let age = t - max(cardSince, Dashboard.powerOn)
        return age >= 0.4 || h01(Int(t * 30), 977) > 0.4
    }

    /// Full-screen alarm card, modelled on the emergency look of EVA-UI's Alert Flash: blinking
    /// chevron tapes carrying 非常事態 plates, above and below a ruled band that the word scrolls through.
    /// Its ground is a translucent veil over the board; the tapes, plates and word are opaque.
    private func emergencyCard(_ c: Canvas, _ t: Double) {
        let red = Color(hex: 0xe3241b), deep = Color(hex: 0x6f0d08), orange = Color(hex: 0xff7a22)
        let ground = Color(hex: 0x000000)
        // the whole view, including the bars beside a design that is narrower or shorter than the screen
        let g = c.geo
        let x0 = -g.ox / g.k, x1 = (g.pxW - g.ox) / g.k
        let y0 = -g.oy / g.k, y1 = (g.pxH - g.oy) / g.k
        c.fill(R(x0, y0, x1 - x0, y1 - y0), ground.a(Dashboard.cardVeil))

        // three rows: tape, band, tape
        let rowH = 1000 / 3.1
        let scroll = 2.5                               // seconds for the word to move on by one copy
        let lit = (t * 2).truncatingRemainder(dividingBy: 1) < 0.5

        // chevron tapes: a 160 x 80 tile repeated along the row, peaks up above the band and down below it
        let th = rowH * 0.62, tw = th * 2, u = th / 80
        let tile: [(Double, Double)] = [(0, 80), (80, 8), (160, 80), (128, 80), (80, 36), (32, 80)]
        let first = g.w / 2 - tw / 2 - ((g.w / 2 - tw / 2 - x0) / tw).rounded(.up) * tw
        // plates drift left by two of their own widths while the word passes four times
        let size = 60.0
        let pw = c.measure("非常事態", .mincho, size, track: 0.08) + 46, ph = 83.0, step = pw + 32
        let drift = (t / (scroll * 2)).truncatingRemainder(dividingBy: 1) * step
        for down in [false, true] {
            let top = down ? 1000 - rowH : 0
            let ty = top + (rowH - th) / 2
            var x = first
            while x < x1 {
                let pts = tile.map { (x + $0.0 * u, down ? ty + th - $0.1 * u : ty + $0.1 * u) }
                c.poly(down ? "cardTapeD" : "cardTapeU", pts, red.a(lit ? 1 : 0.06))
                x += tw
            }
            var px = x0 - drift
            while px < x1 {
                let pr = R(px, top + (rowH - ph) / 2, pw, ph)
                c.fill(pr, ground)
                c.frame(pr, deep, 4.5)
                c.frame(pr.inset(8), deep, 1.5)
                c.text("非常事態", pr.midX + size * 0.04, pr.midY + 21.5, .mincho, size, red, align: .center, track: 0.08)
                px += step
            }
        }

        // the band, with the word passing through it right to left
        c.hline(x0, x1, rowH, orange, 7)
        c.hline(x0, x1, 1000 - rowH - 7, orange, 7)
        let ws = 310.0
        let period = c.measure("EMERGENCY", .bold, ws, track: -0.01) + ws * 0.28
        var wx = x0 - (t / scroll).truncatingRemainder(dividingBy: 1) * period
        while wx < x1 {
            c.text("EMERGENCY", wx, 500 + ws * 0.35 + 8, .bold, ws, orange, track: -0.01)
            wx += period
        }
    }
}
