import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `Ember --snapshot out.png [schedule]` renders the menu to an image and exits,
        // without touching the display. Used to check the design.
        let args = CommandLine.arguments
        if let flag = args.firstIndex(of: "--snapshot"), args.count > flag + 1 {
            snapshot(to: args[flag + 1], mode: args.contains("schedule") ? .schedule : .manual)
            exit(0)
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
        Engine.shared.start()
    }

    private var signalSources: [DispatchSourceSignal] = []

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
}

@main
struct EmberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var engine = Engine.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView(engine: engine)
        } label: {
            Image(systemName: engine.enabled ? "sun.haze.fill" : "sun.haze")
        }
        .menuBarExtraStyle(.window)
    }
}
