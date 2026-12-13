import Metal
import QuartzCore
import ScreenSaver

/// macOS screen saver: a control-room style system monitor (CPU, memory, clock), drawn with
/// native Swift + Metal (no web view).
///
/// Frames are driven by our own 30 Hz timer: legacyScreenSaver can treat the hosted view as hidden,
/// so nothing here depends on display links or occlusion state. System statistics are sampled
/// once a second on the main thread (a handful of host / sysctl calls).
@objc(TacticalMonitorView)
final class TacticalMonitorView: ScreenSaverView {
    private let metalLayer = CAMetalLayer()
    private let dashboard = Dashboard()
    private let sampler = Sampler()
    private var canvas: Canvas?
    private var renderer: Renderer?
    private var geo: Geometry?
    private var ticker: Timer?
    private var lastSample = -10.0
    /// MONITOR_DEMO=0...1 replaces the real readings with synthetic ones (preview and testing).
    private let demo = ProcessInfo.processInfo.environment["MONITOR_DEMO"].flatMap(Double.init)
    private var t0 = CACurrentMediaTime()
    private var needsRestart = true
    private var willStopObserver: NSObjectProtocol?
    private var stopGeneration = 0
    private var drift = CGPoint.zero
    private var driftSlot = Int.min
    private var scale: CGFloat = 2

    private static let bg = CGColor(srgbRed: 6 / 255, green: 4 / 255, blue: 5 / 255, alpha: 1)

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    deinit {
        ticker?.invalidate()
        if let o = willStopObserver { DistributedNotificationCenter.default().removeObserver(o) }
    }

    private func setUp() {
        animationTimeInterval = 1.0 / 30
        wantsLayer = true
        guard let root = layer else { return }
        root.backgroundColor = TacticalMonitorView.bg

        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.backgroundColor = TacticalMonitorView.bg
        root.addSublayer(metalLayer)

        relayout()
        startTicker()

        // Since macOS 14 the host keeps saver instances alive after the saver is dismissed.
        // When that happens, stop rendering and release the GPU resources.
        if !isPreview {
            willStopObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("com.apple.screensaver.willstop"), object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.halt(releaseAfter: 2.0) } }
        }
    }

    // MARK: layout

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        relayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        relayout()
    }

    private func relayout() {
        let size = bounds.size
        guard size.width >= 1, size.height >= 1 else { return }
        scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        metalLayer.contentsScale = scale
        let g = Geometry(width: size.width, height: size.height, scale: scale)
        metalLayer.drawableSize = CGSize(width: g.pxW, height: g.pxH)
        CATransaction.commit()

        guard g != geo else { return }
        geo = g
        canvas = Canvas(g)          // a new size needs a new glyph and shape atlas
        renderer?.resize(g)
    }

    // MARK: frames

    private func ensureRenderer() -> Renderer? {
        if renderer == nil, let g = geo, let r = Renderer() {
            r.resize(g)
            metalLayer.device = r.device
            renderer = r
        }
        return renderer
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        if geo == nil { relayout() }
        guard geo != nil, let canvas, let rd = ensureRenderer() else { return }
        let now = CACurrentMediaTime()
        if needsRestart {
            needsRestart = false
            t0 = now                 // replays the power-on sequence
        }
        let t = now - t0
        if now - lastSample >= 1 {
            lastSample = now
            sampler.sample(at: now)
        }
        var tel = sampler.tel
        var sampleAt = tel.sampleTime - t0
        if let demo {
            tel = Telemetry.demo(stress: demo, t: t.rounded(.down), cores: max(1, tel.cores.count))
            sampleAt = t.rounded(.down)
        }
        tel.sampleTime = sampleAt
        dashboard.draw(canvas, t: t, tel: tel, now: Date())
        // slow drift of a few points to avoid burn-in
        let slot = Int((t / 90).rounded(.down))
        if slot != driftSlot {
            driftSlot = slot
            drift = CGPoint(x: (sin(Double(slot) * 1.7) * 3).rounded(), y: (cos(Double(slot) * 2.3) * 2).rounded())
        }
        rd.present(on: metalLayer, canvas: canvas, drift: drift, flash: dashboard.flash)
    }

    private func halt(releaseAfter delay: TimeInterval?) {
        ticker?.invalidate()
        ticker = nil
        guard let delay else { return }
        stopGeneration += 1
        let gen = stopGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.stopGeneration == gen, self.ticker == nil else { return }
            self.renderer = nil
        }
    }

    override func startAnimation() {
        super.startAnimation()
        stopGeneration += 1          // cancels a pending release
        if ticker == nil { needsRestart = true }
        startTicker()
    }

    override func stopAnimation() {
        super.stopAnimation()
        halt(releaseAfter: nil)
    }

    override func animateOneFrame() {}

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }
}
