import AppKit
import Combine
import SwiftUI

/// Hosts the menu and paints the popover's own frame (including its arrow)
/// in the menu's background colour.
final class MenuHostingController: NSHostingController<MenuView> {
    private final class Backdrop: NSView {
        override var wantsUpdateLayer: Bool { true }
        override func updateLayer() { layer?.backgroundColor = Theme.backdrop.cgColor }
    }

    private var backdrop: NSView?
    /// Only a tint for glass, where the popover's own material shows through.
    var glass = false { didSet { applyGlass() } }

    private func applyGlass() {
        backdrop?.alphaValue = glass ? Theme.glassTint : 1
        view.window?.contentView?.superview?.subviews.forEach { GlassBackground.clear($0, glass) }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        defer { applyGlass() }
        guard backdrop == nil, let frameView = view.window?.contentView?.superview else { return }
        let fill = Backdrop(frame: frameView.bounds)
        fill.wantsLayer = true
        fill.autoresizingMask = [.width, .height]
        // Above the glass that newer systems put here, and below the menu itself.
        let content = frameView.subviews.first { view.isDescendant(of: $0) }
        frameView.addSubview(fill, positioned: .below, relativeTo: content ?? frameView.subviews.first)
        backdrop = fill
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// The menu bar icon and its popover. A popover follows the size of its content,
/// so switching between Manual and Schedule resizes it instead of clipping.
@MainActor
final class StatusController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let popover = NSPopover()
    let host: MenuHostingController
    private let engine: Engine
    private lazy var guide = GuideWindow(engine: engine) { [weak self] in self?.show() }
    private var cancellables: Set<AnyCancellable> = []

    init(engine: Engine) {
        self.engine = engine
        host = MenuHostingController(rootView: MenuView(engine: engine))
        host.sizingOptions = [.preferredContentSize]
        super.init()
        host.rootView.showOptions = { [weak self] in self?.showOptions() }
        host.rootView.openGuide = { [weak self] in self?.showGuide() }
        host.rootView.forgetHabits = { [weak self] in self?.confirmForget() }

        popover.contentViewController = host
        popover.behavior = .transient
        // The popover would otherwise take after the menu bar, which follows the wallpaper.
        engine.$look
            .combineLatest(NSApp.publisher(for: \.effectiveAppearance))
            .sink { [weak self] look, _ in self?.apply(look) }
            .store(in: &cancellables)

        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        engine.$enabled
            .sink { [weak self] enabled in
                self?.item.button?.image = NSImage(
                    systemSymbolName: enabled ? "sun.haze.fill" : "sun.haze",
                    accessibilityDescription: "Ember")
            }
            .store(in: &cancellables)
    }

    private func apply(_ look: Look) {
        // Setting this republishes effectiveAppearance, so only do it when it changes.
        if NSApp.appearance?.name != look.appearance?.name { NSApp.appearance = look.appearance }
        popover.appearance = look.appearance ?? NSApp.effectiveAppearance
        host.glass = look == .glass
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showOptions()
        } else {
            engine.settingsOpen = false
            toggle()
        }
    }

    func showGuide() {
        popover.performClose(nil)
        guide.show()
    }

    /// Quick options, from a right-click on the icon or the "Pause…" button.
    private func showOptions() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, checked: Bool = false, key: String = "", _ action: @escaping () -> Void) {
            let entry = ActionItem(title: title, handler: action)
            entry.state = checked ? .on : .off
            if !key.isEmpty, engine.shortcutsEnabled {
                entry.keyEquivalent = key
                entry.keyEquivalentModifierMask = [.control, .option, .command]
            }
            menu.addItem(entry)
        }
        let engine = engine
        add(engine.enabled ? "Turn Ember Off" : "Turn Ember On", key: "e") { engine.enabled.toggle() }
        menu.addItem(.separator())
        if engine.pausedUntil != nil {
            add("Resume Warmth", key: "p") { engine.pause(until: nil) }
        } else {
            add("Pause Warmth for 1 Hour", key: "p") { engine.togglePause() }
            add("Pause Warmth Until Morning") { engine.pauseUntilMorning() }
        }
        if engine.frontApp?.bundleIdentifier != nil, let name = engine.frontApp?.localizedName {
            add("Normal Colours in \(name)", checked: engine.frontAppExcluded) { engine.toggleFrontAppExcluded() }
        }
        if engine.activeChoice != nil {
            add("Resume Automatic Brightness") { engine.resumeAutomaticBrightness() }
        }
        menu.addItem(.separator())
        add("Settings…") { [weak self] in
            engine.settingsOpen = true
            if self?.popover.isShown == false { self?.show() }
        }
        add("Quit Ember") { NSApp.terminate(nil) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func confirmForget() {
        let alert = NSAlert()
        alert.messageText = "Forget learned brightness?"
        alert.informativeText = "This deletes the \(engine.habits.choices.count) brightness choices "
            + "Ember has noted. It can't be undone."
        alert.addButton(withTitle: "Forget").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { engine.forgetHabits() }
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
        engine.askForLocationOnce()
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
        if Engine.shared.guidePending { status?.showGuide() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        GuideWindow.quitting = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        Engine.shared.stop()
    }

    @MainActor
    private func snapshot(to path: String, mode: Mode) {
        let engine = Engine.shared
        // "learned" fills in a week of made-up choices.
        var habits = Habits()
        if CommandLine.arguments.contains("learned") {
            for day in (0..<9).reversed() {
                for (minute, level) in [(540.0, 0.7), (840, 0.85), (1200, 0.45), (1380, 0.25)] {
                    let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(-day) * 86400 + minute * 60)
                    habits.record(level, at: date, minute: minute)
                }
            }
        }
        engine.loadPreview(mode: mode, habits: habits)
        let args = CommandLine.arguments
        // "guide 2" draws that page of the setup guide instead of the menu.
        let page = args.firstIndex(of: "guide").flatMap { args.count > $0 + 1 ? Int(args[$0 + 1]) : nil }
        let content = page.flatMap(Guide.Step.init).map { AnyView(Guide(engine: engine, step: $0)) }
            ?? AnyView(MenuView(engine: engine))
        engine.settingsOpen = args.contains("settings")
        let scheme: ColorScheme = args.contains("light") ? .light : .dark
        engine.look = scheme == .light ? .light : .dark
        NSApp.appearance = engine.look.appearance
        let renderer = ImageRenderer(content: content.environment(\.colorScheme, scheme))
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
        if let look = CommandLine.arguments.compactMap(Look.init).first { engine.look = look }
        let controller = StatusController(engine: engine)
        engine.settingsOpen = CommandLine.arguments.contains("settings")
        // "menu" also opens the options menu, the way its button does.
        if CommandLine.arguments.contains("menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { controller.host.rootView.showOptions() }
        }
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

/// Started by hand rather than through a SwiftUI `App`, whose required scene
/// would open an empty window at launch.
@main
enum EmberApp {
    @MainActor private static let delegate = AppDelegate()

    @MainActor static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
