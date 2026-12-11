import AppKit

/// Turns messages from the phone into mouse and keyboard events on the Mac.
final class Input {
    /// When true, events are printed instead of posted (used for testing).
    let dryRun: Bool

    private var buttonDown = false
    private var lastClickTime = Date.distantPast
    private var lastClickPoint = CGPoint.zero
    private var clickCount: Int64 = 1
    private var lastMoveTime = Date.distantPast
    private var lastMovePoint = CGPoint.zero
    private var testPointer = CGPoint(x: 700, y: 400)

    init(dryRun: Bool) { self.dryRun = dryRun }

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "z": 6, "x": 7, "c": 8, "v": 9, "w": 13, "t": 17, "f": 3, "j": 38, "k": 40,
        "l": 37, "n": 45, "comma": 43, "period": 47, "equal": 24, "minus": 27,
        "space": 49, "return": 36, "delete": 51, "tab": 48, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// NX_KEYTYPE_* values for the hardware media keys.
    private static let mediaCodes: [String: Int] = [
        "volup": 0, "voldown": 1, "mute": 7, "play": 16, "next": 17, "prev": 18,
    ]

    func handle(_ message: [String: Any]) {
        guard let type = message["t"] as? String else { return }
        switch type {
        case "move": move(dx: number(message["dx"]), dy: number(message["dy"]))
        case "scroll": scroll(dx: number(message["dx"]), dy: number(message["dy"]))
        case "click": click(right: message["b"] as? String == "right")
        case "down": press()
        case "up": release()
        case "key":
            if let name = message["k"] as? String {
                key(name, mods: message["mods"] as? [String] ?? [])
            }
        case "text":
            if let text = message["s"] as? String { type_(String(text.prefix(2000))) }
        case "media":
            if let name = message["k"] as? String { media(name) }
        case "mission": missionControl()
        default: break
        }
    }

    private func number(_ value: Any?) -> CGFloat {
        let n = (value as? NSNumber)?.doubleValue ?? 0
        return n.isFinite ? CGFloat(max(-2000, min(2000, n))) : 0
    }

    private func log(_ text: String) {
        print("event: \(text)")
        fflush(stdout)
    }

    // MARK: Mouse

    /// macOS reports a new position slightly late, so while the phone is moving the
    /// pointer we build on where we last put it. Otherwise movements get lost.
    var pointer: CGPoint {
        if dryRun { return testPointer }
        if Date().timeIntervalSince(lastMoveTime) < 0.1 { return lastMovePoint }
        return CGEvent(source: nil)?.location ?? .zero
    }

    /// Keeps the pointer on a screen, including with several monitors.
    private func clamp(_ p: CGPoint) -> CGPoint {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(16, &ids, &count)
        let screens = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        if screens.isEmpty || screens.contains(where: { $0.contains(p) }) { return p }
        let candidates = screens.map { r in
            CGPoint(x: min(max(p.x, r.minX), r.maxX - 1), y: min(max(p.y, r.minY), r.maxY - 1))
        }
        return candidates.min { hypot($0.x - p.x, $0.y - p.y) < hypot($1.x - p.x, $1.y - p.y) } ?? p
    }

    private func mouse(_ type: CGEventType, at point: CGPoint, button: CGMouseButton, clicks: Int64 = 1) {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
        event?.setIntegerValueField(.mouseEventClickState, value: clicks)
        event?.post(tap: .cghidEventTap)
    }

    private func move(dx: CGFloat, dy: CGFloat) {
        let from = pointer
        if dryRun {
            testPointer = CGPoint(x: from.x + dx, y: from.y + dy)
            return log("move \(Int(dx)) \(Int(dy))")
        }
        let to = clamp(CGPoint(x: from.x + dx, y: from.y + dy))
        lastMovePoint = to
        lastMoveTime = Date()
        mouse(buttonDown ? .leftMouseDragged : .mouseMoved, at: to, button: .left)
    }

    private func scroll(dx: CGFloat, dy: CGFloat) {
        if dryRun { return log("scroll \(Int(dx)) \(Int(dy))") }
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)?.post(tap: .cghidEventTap)
    }

    /// Clicks at the pointer, or moves to `target` first and clicks there.
    func click(right: Bool, at target: CGPoint? = nil) {
        if dryRun {
            let place = target.map { " at \(Int($0.x)) \(Int($0.y))" } ?? ""
            return log((right ? "right click" : "click") + place)
        }
        if target != nil { release() }
        let p = target.map(clamp) ?? pointer
        if target != nil {
            mouse(.mouseMoved, at: p, button: .left)
            lastMovePoint = p
            lastMoveTime = Date()
        }
        if right {
            mouse(.rightMouseDown, at: p, button: .right)
            mouse(.rightMouseUp, at: p, button: .right)
            return
        }
        // Two quick clicks in the same place count as a double click.
        let quick = Date().timeIntervalSince(lastClickTime) < NSEvent.doubleClickInterval
        let near = hypot(p.x - lastClickPoint.x, p.y - lastClickPoint.y) < 6
        clickCount = quick && near ? min(clickCount + 1, 3) : 1
        lastClickTime = Date()
        lastClickPoint = p
        mouse(.leftMouseDown, at: p, button: .left, clicks: clickCount)
        mouse(.leftMouseUp, at: p, button: .left, clicks: clickCount)
    }

    private func press() {
        if buttonDown { return }
        buttonDown = true
        if dryRun { return log("mouse down") }
        mouse(.leftMouseDown, at: pointer, button: .left)
    }

    /// Also called when the phone disconnects, so a drag never stays stuck.
    func release() {
        if !buttonDown { return }
        buttonDown = false
        if dryRun { return log("mouse up") }
        mouse(.leftMouseUp, at: pointer, button: .left)
    }

    // MARK: Keyboard

    private func key(_ name: String, mods: [String]) {
        guard let code = Input.keyCodes[name] else { return }
        if dryRun { return log("key \((mods + [name]).joined(separator: "+"))") }
        var flags: CGEventFlags = []
        if mods.contains("cmd") { flags.insert(.maskCommand) }
        if mods.contains("ctrl") { flags.insert(.maskControl) }
        if mods.contains("shift") { flags.insert(.maskShift) }
        if mods.contains("alt") { flags.insert(.maskAlternate) }
        // Real arrow keys carry these flags; switching desktops needs them.
        if (123...126).contains(code) { flags.insert([.maskSecondaryFn, .maskNumericPad]) }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    private func type_(_ text: String) {
        if dryRun { return log("text \(text.debugDescription)") }
        for character in text {
            if character == "\n" { key("return", mods: []); continue }
            let units = Array(String(character).utf16)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    private func media(_ name: String) {
        guard let code = Input.mediaCodes[name] else { return }
        if dryRun { return log("media \(name)") }
        for state in [0xA, 0xB] { // key down, key up
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                data1: (code << 16) | (state << 8), data2: -1
            )?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    private func missionControl() {
        if dryRun { return log("mission control") }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
    }
}
