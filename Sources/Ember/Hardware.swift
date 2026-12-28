import CoreGraphics
import Darwin
import Foundation
import IOKit

/// Hardware backlight of the built-in display, through Apple's private
/// DisplayServices framework. There is no public call for this, so everything
/// here degrades to "unavailable" if the framework or its symbols go away.
enum Backlight {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)

    private static func symbol<T>(_ name: String) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    private static let getFn: GetFn? = symbol("DisplayServicesGetBrightness")
    private static let setFn: SetFn? = symbol("DisplayServicesSetBrightness")

    private typealias AutoGetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Bool>) -> Int32
    private typealias AutoSetFn = @convention(c) (CGDirectDisplayID, Bool) -> Int32
    private typealias ObserveFn = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback) -> Int32

    private static let autoGetFn: AutoGetFn? = symbol("DisplayServicesAmbientLightCompensationEnabled")
    private static let autoSetFn: AutoSetFn? = symbol("DisplayServicesEnableAmbientLightCompensation")
    private static let observeFn: ObserveFn? = symbol("DisplayServicesRegisterForBrightnessChangeNotifications")
    private static var observedDisplay: CGDirectDisplayID?

    /// Whether macOS is adjusting the backlight to the room, or nil if that can't be read.
    static func autoBrightness() -> Bool? {
        guard let autoGetFn, let id = builtinDisplay else { return nil }
        var on = false
        return autoGetFn(id, &on) == 0 ? on : nil
    }

    @discardableResult
    static func setAutoBrightness(_ on: Bool) -> Bool {
        guard let autoSetFn, let id = builtinDisplay else { return false }
        return autoSetFn(id, on) == 0
    }

    /// Reports every backlight change to the engine: brightness keys, Control Center, and our own.
    @MainActor
    static func observeChanges() {
        guard let observeFn, let id = builtinDisplay, id != observedDisplay else { return }
        let result = observeFn(id, UnsafeRawPointer(bitPattern: UInt(id)), { _, _, _, _, _ in
            // Delivered on a background thread.
            DispatchQueue.main.async { Engine.shared.backlightChanged() }
        })
        if result == 0 { observedDisplay = id }
    }

    private static var builtinDisplay: CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static var isAvailable: Bool { level() != nil && setFn != nil }

    /// Current backlight level, 0...1.
    static func level() -> Float? {
        guard let getFn, let id = builtinDisplay else { return nil }
        var value: Float = 0
        guard getFn(id, &value) == 0 else { return nil }
        return value
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard let setFn, let id = builtinDisplay else { return false }
        return setFn(id, min(max(value, 0), 1)) == 0
    }
}

/// Temporal dithering (rapid pixel flicker used to fake extra colour depth) on
/// Apple Silicon display pipelines, controlled through the framebuffer's
/// `enableDither` registry property. Undocumented; resets on reboot.
enum Dithering {
    struct State {
        let registryID: UInt64
        let enabled: Bool
    }

    private static let key = "enableDither" as CFString
    // Common ancestor of AppleCLCD2 and IOMobileFramebufferShim, so each
    // framebuffer is visited once whichever subclass the Mac uses.
    private static let classes = ["IOMobileFramebufferAP"]

    private static func forEachFramebuffer(_ body: (io_service_t) -> Void) {
        for name in classes {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator)
                    == KERN_SUCCESS else { continue }
            while true {
                let service = IOIteratorNext(iterator)
                if service == 0 { break }
                body(service)
                IOObjectRelease(service)
            }
            IOObjectRelease(iterator)
        }
    }

    private static func read(_ service: io_service_t) -> Bool? {
        IORegistryEntryCreateCFProperty(service, key, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    static var isSupported: Bool {
        var found = false
        forEachFramebuffer { if read($0) != nil { found = true } }
        return found
    }

    /// True if any framebuffer is currently dithering.
    static func isDithering() -> Bool {
        var dithering = false
        forEachFramebuffer { if read($0) == true { dithering = true } }
        return dithering
    }

    /// Captures each framebuffer separately so mixed initial states can be restored.
    static func snapshot() -> [State] {
        var states: [State] = []
        forEachFramebuffer { service in
            guard let enabled = read(service) else { return }
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS else { return }
            states.append(State(registryID: registryID, enabled: enabled))
        }
        return states
    }

    /// Restores only framebuffer entries that still exist.
    static func restore(_ states: [State]) {
        guard !states.isEmpty else { return }
        let saved = Dictionary(uniqueKeysWithValues: states.map { ($0.registryID, $0.enabled) })
        forEachFramebuffer { service in
            var registryID: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &registryID) == KERN_SUCCESS,
                  let enabled = saved[registryID] else { return }
            let value: CFBoolean = enabled ? kCFBooleanTrue : kCFBooleanFalse
            IORegistryEntrySetCFProperty(service, key, value)
        }
    }

    /// Returns true if every framebuffer accepted the change.
    @discardableResult
    static func setDithering(_ on: Bool) -> Bool {
        var ok = true
        forEachFramebuffer { service in
            guard read(service) != nil else { return }
            let value: CFBoolean = on ? kCFBooleanTrue : kCFBooleanFalse
            if IORegistryEntrySetCFProperty(service, key, value) != KERN_SUCCESS { ok = false }
        }
        return ok
    }
}
