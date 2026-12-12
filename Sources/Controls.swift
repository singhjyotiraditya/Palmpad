import AppKit
import CoreAudio
import CoreBluetooth
import CoreWLAN
import IOKit.pwr_mgt

/// The Controls tab: switches, sound and screens on the Mac.
/// Several of these use parts of macOS that Apple doesn't document (built-in brightness,
/// Bluetooth power, Night Shift and locking). Each one is looked up when it is first needed,
/// so if a macOS update removes one, only that control stops working.
final class Controls {
    private let dryRun: Bool
    private var fake: [String: Any] = ["wifi": true, "bluetooth": true, "dark": false, "night": false,
                                       "volume": 0.5, "muted": false, "output": "1", "built-in": 0.8, "dell": 1.0]
    private var awake: IOPMAssertionID?
    private var dims: [CGDirectDisplayID: Double] = [:]   // screens Palmpad darkens itself, and how far
    private var bluetoothAsk: CBCentralManager?
    private let scripts = DispatchQueue(label: "controls", qos: .userInitiated)

    init(dryRun: Bool) {
        self.dryRun = dryRun
        // macOS puts each screen's colours back after it sleeps or changes, so dim it again.
        let center = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.redim() }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.redim() }
    }

    // MARK: What the phone sees

    /// `wifiInUse`: a phone reaches the Mac over its Wi-Fi, so turning Wi-Fi off would cut it off.
    func state(wifiInUse: Bool) -> [String: Any] {
        if dryRun { return fakeState(wifiInUse: wifiInUse) }
        var state: [String: Any] = ["t": "controls", "dark": isDark, "awake": awake != nil]
        if let wifi = CWWiFiClient.shared().interface() {
            state["wifi"] = ["on": wifi.powerOn(), "canOff": !wifiInUse]
        }
        state["bluetooth"] = bluetoothState
        if let night = nightShift { state["night"] = night }
        let output = Audio.defaultOutput
        if output != 0 {
            let level = Audio.volume(output)
            state["volume"] = ["name": Audio.name(output), "level": level ?? 0, "muted": Audio.muted(output),
                               "settable": level != nil && Audio.volumeSettable(output)]
        }
        state["outputs"] = Audio.outputs().map { ["id": String($0), "name": Audio.name($0), "on": $0 == output] }
        state["displays"] = displays()
        return state
    }

    private func fakeState(wifiInUse: Bool) -> [String: Any] {
        let output = fake["output"] as! String
        let names = ["1": "MacBook Air Speakers", "2": "DELL SE2726D", "3": "AirPods Pro"]
        return ["t": "controls", "wifi": ["on": fake["wifi"]!, "canOff": !wifiInUse],
                "bluetooth": ["on": fake["bluetooth"]!, "allowed": true], "dark": fake["dark"]!, "night": fake["night"]!,
                "awake": awake != nil || fake["awake"] as? Bool == true,
                "volume": ["name": names[output]!, "level": fake["volume"]!, "muted": fake["muted"]!, "settable": output != "2"],
                "outputs": ["1", "2", "3"].map { ["id": $0, "name": names[$0]!, "on": $0 == output] },
                "displays": [["id": 1, "name": "Built-in display", "builtin": true, "level": fake["built-in"]!, "how": "hardware"],
                             ["id": 2, "name": "DELL SE2726D", "builtin": false, "level": fake["dell"]!, "how": "dim"]]]
    }

    // MARK: Changing things

    /// Returns false when the change is refused or fails. `done` runs on the main queue.
    func set(_ key: String, _ value: Any?, id: Any?, wifiInUse: Bool, done: @escaping (Bool) -> Void) {
        let on = value as? Bool
        let level = (value as? NSNumber).map { min(max($0.doubleValue, 0), 1) }
        if key == "wifi", on == false, wifiInUse { return done(false) }
        if dryRun {
            print("event: set \(key) \(value ?? "") \(id ?? "")"); fflush(stdout)
            switch key {
            case "bright": fake[(id as? NSNumber)?.intValue == 1 ? "built-in" : "dell"] = level ?? 1
            case "output": fake["output"] = value as? String ?? "1"
            case "awake": fake["awake"] = on ?? false
            default: fake[key == "mute" ? "muted" : key] = value
            }
            return done(true)
        }
        switch key {
        case "wifi":
            guard let on, let wifi = CWWiFiClient.shared().interface() else { return done(false) }
            scripts.async {
                var worked = (try? wifi.setPower(on)) != nil
                if !worked, let name = wifi.interfaceName {
                    worked = Controls.run("/usr/sbin/networksetup", ["-setairportpower", name, on ? "on" : "off"])
                }
                DispatchQueue.main.async { done(worked) }
            }
        case "bluetooth":
            guard let on else { return done(false) }
            switch CBManager.authorization {
            case .allowedAlways: done(Bluetooth.setPower(on))
            case .notDetermined: askForBluetooth(); done(false)
            default:
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                done(false)
            }
        case "dark":
            guard let on else { return done(false) }
            scripts.async {
                let worked = Controls.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to tell appearance preferences to set dark mode to \(on)"])
                DispatchQueue.main.async { done(worked) }
            }
        case "night":
            guard let on else { return done(false) }
            done(NightShift.set(on))
        case "awake":
            guard let on else { return done(false) }
            done(keepAwake(on))
        case "volume":
            guard let level else { return done(false) }
            let output = Audio.defaultOutput
            if level > 0, Audio.muted(output) { Audio.setMuted(output, false) }
            done(Audio.setVolume(output, level))
        case "mute":
            guard let on else { return done(false) }
            done(Audio.setMuted(Audio.defaultOutput, on))
        case "output":
            guard let text = value as? String, let device = AudioDeviceID(text), Audio.outputs().contains(device) else { return done(false) }
            done(Audio.setDefaultOutput(device))
        case "bright":
            guard let level, let number = id as? NSNumber else { return done(false) }
            done(setBrightness(CGDirectDisplayID(number.uint32Value), level))
        default: done(false)
        }
    }

    func system(_ action: String) {
        if dryRun { print("event: sys \(action)"); fflush(stdout); return }
        switch action {
        case "sleep": scripts.async { _ = Controls.run("/usr/bin/pmset", ["displaysleepnow"]) }
        case "lock": Lock.now()
        default: break
        }
    }

    // MARK: Pieces

    private var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private var bluetoothState: [String: Any] {
        switch CBManager.authorization {
        case .allowedAlways:
            if let on = Bluetooth.power { return ["on": on, "allowed": true] }
            return ["allowed": true]
        default: return ["on": false, "allowed": false]
        }
    }

    /// Asks macOS to show its Bluetooth permission prompt.
    private func askForBluetooth() {
        guard bluetoothAsk == nil else { return }
        bluetoothAsk = CBCentralManager(delegate: nil, queue: .main)
    }

    private var nightShift: Bool? { NightShift.isOn }

    private func keepAwake(_ on: Bool) -> Bool {
        if on {
            guard awake == nil else { return true }
            var id = IOPMAssertionID(0)
            let made = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                   IOPMAssertionLevel(kIOPMAssertionLevelOn), "Palmpad: Keep awake" as CFString, &id)
            guard made == kIOReturnSuccess else { return false }
            awake = id
        } else if let id = awake {
            IOPMAssertionRelease(id)
            awake = nil
        }
        return true
    }

    private func displays() -> [[String: Any]] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(number.uint32Value), builtin = CGDisplayIsBuiltin(id) != 0
            let name = builtin ? "Built-in display" : screen.localizedName
            if let level = Brightness.get(id) {
                return ["id": Int(id), "name": name, "builtin": builtin, "level": level, "how": "hardware"]
            }
            return ["id": Int(id), "name": name, "builtin": builtin, "level": dims[id] ?? 1, "how": "dim"]
        }
    }

    private func setBrightness(_ id: CGDirectDisplayID, _ level: Double) -> Bool {
        guard NSScreen.screens.contains(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }) else { return false }
        if Brightness.get(id) != nil { return Brightness.set(id, level) }
        // No way to reach the screen's own brightness: darken what the Mac sends it instead.
        // It never goes fully black, and macOS undoes it if Palmpad quits.
        if level >= 0.999 { dims[id] = nil } else { dims[id] = level }
        redim()
        return true
    }

    private var dimmedBefore = false

    private func redim() {
        // Leave the screens' colours alone until Palmpad has dimmed one.
        guard dimmedBefore || !dims.isEmpty else { return }
        dimmedBefore = true
        CGDisplayRestoreColorSyncSettings()
        for (id, level) in dims {
            let top = CGGammaValue(0.2 + 0.8 * level)
            CGSetDisplayTransferByFormula(id, 0, top, 1, 0, top, 1, 0, top, 1)
        }
    }

    @discardableResult
    private static func run(_ path: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

// MARK: - Sound

private enum Audio {
    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// Only for plain numbers, never objects.
    private static func read<T: Numeric>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T) -> T? {
        var address = address, value = initial, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        let status = withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) }
        return status == noErr ? value : nil
    }

    @discardableResult
    private static func put<T: Numeric>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T) -> Bool {
        var address = address, value = value
        return withUnsafeBytes(of: &value) { AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), $0.baseAddress!) } == noErr
    }

    private static func settable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address, allowed: DarwinBoolean = false
        return AudioObjectHasProperty(object, &address) && AudioObjectIsPropertySettable(object, &address, &allowed) == noErr && allowed.boolValue
    }

    static var defaultOutput: AudioDeviceID {
        read(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice), AudioDeviceID(0)) ?? 0
    }

    static func setDefaultOutput(_ device: AudioDeviceID) -> Bool {
        put(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice), device)
    }

    /// Every device that can play sound, as System Settings lists them.
    static func outputs() -> [AudioDeviceID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var devices = address(kAudioHardwarePropertyDevices), size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &devices, 0, nil, &size) == noErr else { return [] }
        var list = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &devices, 0, nil, &size, &list) == noErr else { return [] }
        return list.filter { device in
            var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput), size = UInt32(0)
            let hidden = read(device, address(kAudioDevicePropertyIsHidden), UInt32(0)) ?? 0
            return hidden == 0 && AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr && size > 0
        }
    }

    static func name(_ device: AudioDeviceID) -> String {
        var address = address(kAudioObjectPropertyName), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var name: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr, let name else { return "Sound" }
        return name.takeRetainedValue() as String
    }

    /// Some devices have one volume, others one per side; those are averaged.
    private static func volumeElements(_ device: AudioDeviceID) -> [AudioObjectPropertyElement] {
        var main = address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput)
        if AudioObjectHasProperty(device, &main) { return [kAudioObjectPropertyElementMain] }
        return [1, 2].filter { var side = address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, $0); return AudioObjectHasProperty(device, &side) }
    }

    static func volume(_ device: AudioDeviceID) -> Double? {
        let levels = volumeElements(device).compactMap { read(device, address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, $0), Float32(0)) }
        return levels.isEmpty ? nil : Double(levels.reduce(0, +)) / Double(levels.count)
    }

    static func volumeSettable(_ device: AudioDeviceID) -> Bool {
        volumeElements(device).contains { settable(device, address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, $0)) }
    }

    static func setVolume(_ device: AudioDeviceID, _ level: Double) -> Bool {
        let elements = volumeElements(device)
        return !elements.isEmpty && elements.map { put(device, address(kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeOutput, $0), Float32(level)) }.allSatisfy { $0 }
    }

    static func muted(_ device: AudioDeviceID) -> Bool {
        (read(device, address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput), UInt32(0)) ?? 0) != 0
    }

    @discardableResult
    static func setMuted(_ device: AudioDeviceID, _ on: Bool) -> Bool {
        let mute = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        return settable(device, mute) && put(device, mute, UInt32(on ? 1 : 0))
    }
}

// MARK: - Undocumented parts of macOS

private func symbol<T>(_ library: String, _ name: String, as type: T.Type) -> T? {
    guard let handle = dlopen(library, RTLD_NOW), let pointer = dlsym(handle, name) else { return nil }
    return unsafeBitCast(pointer, to: type)
}

/// Built-in screens (and Apple's own displays), the way the brightness keys change them.
private enum Brightness {
    private static let library = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let getter = symbol(library, "DisplayServicesGetBrightness", as: Get.self)
    private static let setter = symbol(library, "DisplayServicesSetBrightness", as: Set.self)

    static func get(_ id: CGDirectDisplayID) -> Double? {
        var level = Float(0)
        guard let getter, getter(id, &level) == 0 else { return nil }
        return Double(level)
    }

    static func set(_ id: CGDirectDisplayID, _ level: Double) -> Bool {
        setter?(id, Float(level)) == 0
    }
}

private enum Bluetooth {
    private static let library = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
    private static let getter = symbol(library, "IOBluetoothPreferenceGetControllerPowerState", as: (@convention(c) () -> Int32).self)
    private static let setter = symbol(library, "IOBluetoothPreferenceSetControllerPowerState", as: (@convention(c) (Int32) -> Void).self)

    static var power: Bool? { getter.map { $0() != 0 } }

    static func setPower(_ on: Bool) -> Bool {
        guard let setter else { return false }
        setter(on ? 1 : 0)
        return true
    }
}

private enum NightShift {
    private static let client: NSObject? = {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let type = NSClassFromString("CBBlueLightClient") as? NSObject.Type,
              (type as AnyObject).responds(to: NSSelectorFromString("supportsBlueLightReduction")) else { return nil }
        return type.init()
    }()

    /// The status starts with three flags; the second says whether Night Shift is on now.
    static var isOn: Bool? {
        guard let client else { return nil }
        let selector = NSSelectorFromString("getBlueLightStatus:")
        guard let method = class_getInstanceMethod(type(of: client), selector) else { return nil }
        typealias Status = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let status = unsafeBitCast(method_getImplementation(method), to: Status.self)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 8)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: 128)
        guard status(client, selector, buffer) else { return nil }
        return buffer.load(fromByteOffset: 1, as: UInt8.self) != 0
    }

    static func set(_ on: Bool) -> Bool {
        guard let client else { return false }
        let selector = NSSelectorFromString("setEnabled:")
        guard let method = class_getInstanceMethod(type(of: client), selector) else { return false }
        typealias Enable = @convention(c) (AnyObject, Selector, Bool) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: Enable.self)(client, selector, on)
    }
}

private enum Lock {
    private static let lock = symbol("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login",
                                     "SACLockScreenImmediate", as: (@convention(c) () -> Int32).self)

    static func now() {
        if let lock { _ = lock(); return }
        // The same as pressing Control-Command-Q.
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 12, keyDown: down)
            event?.flags = [.maskCommand, .maskControl]
            event?.post(tap: .cghidEventTap)
        }
    }
}
