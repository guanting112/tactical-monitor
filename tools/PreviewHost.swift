import AppKit
import ScreenSaver

/// Opens the built .saver in a resizable window, for checking it without System Settings.
///   ./build.sh preview            (env: MONITOR_DEMO=0...1 shows synthetic readings, e.g. 1 for the alarm state;
///                                  MONITOR_THEME=mono forces a theme; press O for the saver's Options sheet)
@main
struct PreviewHost {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let path = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "dist/TacticalMonitor.saver"
        guard let bundle = Bundle(path: path), bundle.load(),
              let cls = bundle.principalClass as? ScreenSaverView.Type else {
            FileHandle.standardError.write("cannot load screen saver at \(path)\n".data(using: .utf8)!)
            exit(1)
        }
        let rect = NSRect(x: 0, y: 0, width: 1280, height: 800)
        let win = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                           backing: .buffered, defer: false)
        win.title = "Tactical Monitor — preview"
        guard let view = cls.init(frame: rect, isPreview: false) else { exit(1) }
        view.autoresizingMask = [.width, .height]
        win.contentView = view
        win.center()
        win.makeKeyAndOrderFront(nil)
        view.startAnimation()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: win, queue: .main) { _ in
            exit(0)
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.charactersIgnoringModifiers == "o", win.attachedSheet == nil, let sheet = view.configureSheet else { return event }
            win.beginSheet(sheet)
            return nil
        }
        app.activate(ignoringOtherApps: true)
        app.run()
    }
}
