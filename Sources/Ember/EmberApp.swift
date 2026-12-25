import AppKit
import Combine
import SwiftUI

/// Hosts the menu and paints the popover's own frame (including its arrow)
/// in the menu's background colour.
final class MenuHostingController: NSHostingController<MenuView> {
    private var backdrop: NSView?

    override func viewDidAppear() {
        super.viewDidAppear()
        guard backdrop == nil, let frameView = view.window?.contentView?.superview else { return }
        let fill = NSView(frame: frameView.bounds)
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor(Theme.background).cgColor
        fill.autoresizingMask = [.width, .height]
        frameView.addSubview(fill, positioned: .below, relativeTo: frameView.subviews.first)
        backdrop = fill
    }
}

/// The menu bar icon and its popover. A popover follows the size of its content,
/// so switching between Manual and Schedule resizes it instead of clipping.
@MainActor
final class StatusController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let popover = NSPopover()
    let host: MenuHostingController
    private var cancellables: Set<AnyCancellable> = []

    init(engine: Engine) {
        host = MenuHostingController(rootView: MenuView(engine: engine))
        host.sizingOptions = [.preferredContentSize]
        super.init()

        popover.contentViewController = host
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)

        item.button?.target = self
        item.button?.action = #selector(toggle)
        engine.$enabled
            .sink { [weak self] enabled in
                self?.item.button?.image = NSImage(
                    systemSymbolName: enabled ? "sun.haze.fill" : "sun.haze",
                    accessibilityDescription: "Ember")
            }
            .store(in: &cancellables)
    }

    @objc func toggle() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            show()
        }
    }

    func show() {
        guard let button = item.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        host.view.window?.makeKey()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var status: StatusController?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        // `Ember --snapshot out.png [schedule]` renders the menu to an image and exits.
        if let flag = args.firstIndex(of: "--snapshot"), args.count > flag + 1 {
            snapshot(to: args[flag + 1], mode: args.contains("schedule") ? .schedule : .manual)
            exit(0)
        }
        // `Ember --layout-test` opens the real popover, switches modes and reports its size.
        // Neither option touches the display or the saved settings.
        if args.contains("--layout-test") {
            layoutTest()
            return
        }

        // Being killed politely (logout, `kill`) should still hand the backlight
        // and dithering back, so route those signals through a normal quit.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApplication.shared.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
        status = StatusController(engine: Engine.shared)
        Engine.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Engine.shared.stop()
    }

    @MainActor
    private func snapshot(to path: String, mode: Mode) {
        let engine = Engine.shared
        engine.loadPreview(mode: mode)
        let renderer = ImageRenderer(content: MenuView(engine: engine))
        renderer.scale = 2
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("snapshot failed\n".utf8))
            exit(1)
        }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    @MainActor
    private func layoutTest() {
        let engine = Engine.shared
        engine.loadPreview(mode: .manual)
        let controller = StatusController(engine: engine)
        status = controller

        func report(_ label: String) {
            let window = controller.host.view.window
            let visible = window?.screen?.visibleFrame ?? .zero
            let frame = window?.frame ?? .zero
            let needed = controller.host.view.fittingSize.height
            let shown = controller.host.view.frame.height
            let onScreen = frame.minY >= visible.minY
            print("\(label): content needs \(Int(needed))pt, popover shows \(Int(shown))pt, "
                + "fits content: \(shown >= needed - 1), bottom edge on screen: \(onScreen) "
                + "(screen has \(Int(visible.height))pt)")
        }

        let steps: [(Double, () -> Void)] = [
            (0.8, { controller.show() }),
            (1.8, { report("manual") }),
            (2.0, { engine.mode = .schedule }),
            (3.2, { report("schedule") }),
            (3.4, { engine.mode = .manual }),
            (4.6, { report("manual again") }),
            (4.8, { exit(0) }),
        ]
        for (delay, step) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { step() }
        }
    }
}

@main
struct EmberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The interface lives in the menu bar popover; this scene only satisfies SwiftUI.
        Settings { EmptyView() }
    }
}
