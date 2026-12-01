import AppKit
import Carbon
import Combine

enum LauncherShortcut: Equatable {
    case combination(keyCode: UInt32, flags: UInt32)
    case doubleTap(LauncherModifier)

    init(keyCode: UInt32, modifiers: UInt32) {
        self = .combination(keyCode: keyCode, flags: modifiers)
    }

    var modifiers: UInt32 {
        switch self {
        case .combination(_, let flags): flags
        case .doubleTap(let modifier): modifier.carbonFlag
        }
    }

    fileprivate init?(stored: [String: Any]) {
        if let value = stored["doubleTap"] as? String, let modifier = LauncherModifier(rawValue: value) {
            self = .doubleTap(modifier)
        } else if let key = stored["keyCode"] as? UInt32, let flags = stored["modifiers"] as? UInt32 {
            self.init(keyCode: key, modifiers: flags)
        } else {
            return nil
        }
        guard isAssignable else { return nil }
    }

    fileprivate var stored: [String: Any] {
        switch self {
        case .combination(let key, let flags): ["keyCode": key, "modifiers": flags]
        case .doubleTap(let modifier): ["doubleTap": modifier.rawValue]
        }
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    var isAssignable: Bool {
        guard case let .combination(keyCode, modifiers) = self else { return true }
        let allowed = UInt32(controlKey | optionKey | cmdKey | shiftKey)
        guard keyCode < 128, modifiers & ~allowed == 0 else { return false }
        return modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 ||
            Self.functionKeys.contains(Int(keyCode))
    }

    @MainActor var title: String {
        var result = ""
        if modifiers & UInt32(controlKey) != 0 { result += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { result += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { result += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { result += "⌘" }
        return result + keyTitle
    }

    @MainActor var keyTitle: String {
        guard case let .combination(keyCode, _) = self else { return "轻点两次" }
        if let function = Self.functionKeys.firstIndex(of: Int(keyCode)) { return "F\(function + 1)" }
        let special: [Int: String] = [
            kVK_Space: "空格", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥",
            kVK_Escape: "⎋", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←",
            kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖",
            kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadClear: "清除"
        ]
        return special[Int(keyCode)] ?? layoutCharacter()?.uppercased() ?? "键 \(keyCode)"
    }

    // A hot key is bound to a virtual key. Resolve its printed label using the
    // current keyboard layout even when a composing input method is selected.
    @MainActor func layoutCharacter() -> String? {
        guard case let .combination(keyCode, _) = self,
              let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        defer { withExtendedLifetime(data) {} }
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                                    &deadKeyState, buffer.count, &length, &buffer)
        guard status == noErr, length > 0 else { return nil }
        return String(decoding: buffer.prefix(length), as: UTF16.self)
    }
}

enum LauncherShortcutError: Error, Equatable {
    case occupied
    case inputMonitoring
    case unavailable(OSStatus)
}

@MainActor
final class LauncherHotKeyController: ObservableObject {
    struct Registration {
        let cancel: @MainActor () -> Void
        var setRecording: @MainActor (Bool) -> Void = { _ in }
    }
    typealias Register = @MainActor (LauncherShortcut, @escaping @MainActor () -> Void) throws -> Registration

    @Published private(set) var shortcut: LauncherShortcut?
    @Published private(set) var isEnabled: Bool
    @Published private(set) var isRecording = false
    @Published private(set) var message: String?
    @Published private(set) var needsInputMonitoring = false
    private let defaults: UserDefaults
    private let onInvoke: @MainActor () -> Void
    private let register: Register
    private let preferenceKey = "launcherGlobalShortcut"
    private var started = false
    private var registration: Registration?

    convenience init(defaults: UserDefaults, onInvoke: @escaping @MainActor () -> Void) {
        self.init(defaults: defaults, register: { shortcut, invoke in
            if case let .doubleTap(modifier) = shortcut {
                return try LauncherDoubleTapRegistration.register(modifier, onInvoke: invoke)
            }
            return try CarbonLauncherRegistration.register(shortcut, onInvoke: invoke)
        }, onInvoke: onInvoke)
    }

    init(defaults: UserDefaults, register: @escaping Register, onInvoke: @escaping @MainActor () -> Void) {
        self.defaults = defaults
        self.onInvoke = onInvoke
        self.register = register
        isEnabled = defaults.object(forKey: "launcherEnabled") as? Bool ?? true
        shortcut = defaults.dictionary(forKey: preferenceKey).flatMap(LauncherShortcut.init(stored:))
    }

    func start() {
        guard !started else { return }
        started = true
        if isEnabled, let shortcut { install(shortcut, persist: false) }
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: "launcherEnabled")
        if enabled {
            if started, let shortcut { install(shortcut, persist: false) }
        } else {
            registration?.cancel()
            registration = nil
            isRecording = false
            needsInputMonitoring = false
            message = nil
        }
    }

    func stop() {
        started = false
        isRecording = false
        needsInputMonitoring = false
        message = nil
        registration?.cancel()
        registration = nil
    }

    func beginRecording() {
        guard isEnabled, !isRecording else { return }
        isRecording = true
        registration?.setRecording(true)
    }

    func endRecording() {
        guard isRecording else { return }
        isRecording = false
        registration?.setRecording(false)
    }

    func assign(_ candidate: LauncherShortcut) {
        guard candidate.isAssignable else {
            message = "请同时按下 ⌘、⌥ 或 ⌃，或使用功能键 F1–F20。"
            return
        }
        guard started, isEnabled else { return }
        install(candidate, persist: true)
        endRecording()
    }

    func clear() {
        registration?.cancel()
        registration = nil
        isRecording = false
        needsInputMonitoring = false
        message = nil
        shortcut = nil
        // A cleared setting must remain disabled at the next launch.
        defaults.set(false, forKey: preferenceKey)
    }

    private func install(_ candidate: LauncherShortcut, persist: Bool) {
        needsInputMonitoring = false
        if shortcut == candidate, registration != nil {
            message = nil
            return
        }
        do {
            let newRegistration = try register(candidate) { [weak self] in
                guard let self, self.started, self.shortcut == candidate, self.registration != nil else { return }
                if self.isRecording {
                    // The existing exclusive hot key is delivered by Carbon,
                    // even when the recorder has keyboard focus.
                    if case .combination = candidate {
                        self.message = nil
                        self.endRecording()
                    }
                } else {
                    self.onInvoke()
                }
            }
            registration?.cancel()
            registration = newRegistration
            shortcut = candidate
            message = nil
            if persist {
                defaults.set(candidate.stored, forKey: preferenceKey)
            }
        } catch LauncherShortcutError.inputMonitoring {
            needsInputMonitoring = true
            message = "双击修饰键需要输入监控权限。允许后重新录入即可。"
        } catch {
            let reason = (error as? LauncherShortcutError) == .occupied ? "快捷键已被占用" : "快捷键注册失败"
            message = reason + (registration == nil ? "，请设置其他组合。" : "，原快捷键仍然有效。")
        }
    }

    isolated deinit { registration?.cancel() }
}


struct LauncherHotKeyPressState {
    private var isDown = false

    mutating func shouldInvoke(keyDown: Bool) -> Bool {
        defer { isDown = keyDown }
        return keyDown && !isDown
    }
}

@MainActor
private final class CarbonLauncherRegistration {
    private static let signature: OSType = 0x564C5241 // VLRA
    private static var nextID: UInt32 = 0
    private let identifier: UInt32
    private let onInvoke: @MainActor () -> Void
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var press = LauncherHotKeyPressState()

    private init(onInvoke: @escaping @MainActor () -> Void) {
        Self.nextID &+= 1
        identifier = Self.nextID
        self.onInvoke = onInvoke
    }

    static func register(_ shortcut: LauncherShortcut, onInvoke: @escaping @MainActor () -> Void) throws -> LauncherHotKeyController.Registration {
        guard case let .combination(key, flags) = shortcut else { throw LauncherShortcutError.unavailable(OSStatus(paramErr)) }
        if systemUses(keyCode: key, modifiers: flags) || menuUses(shortcut) { throw LauncherShortcutError.occupied }
        let registration = CarbonLauncherRegistration(onInvoke: onInvoke)
        try registration.install(keyCode: key, modifiers: flags)
        return .init(cancel: { registration.invalidate() })
    }

    private static func systemUses(keyCode: UInt32, modifiers: UInt32) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let entries = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return entries.contains {
            ($0[kHISymbolicHotKeyEnabled as String] as? Bool) == true &&
                ($0[kHISymbolicHotKeyCode as String] as? UInt32) == keyCode &&
                ($0[kHISymbolicHotKeyModifiers as String] as? UInt32) == modifiers
        }
    }

    private static func menuUses(_ shortcut: LauncherShortcut) -> Bool {
        guard let character = shortcut.layoutCharacter()?.lowercased(), let main = NSApp?.mainMenu else { return false }
        func contains(_ menu: NSMenu) -> Bool {
            menu.items.contains { item in
                if let submenu = item.submenu, contains(submenu) { return true }
                return item.keyEquivalent.lowercased() == character &&
                    LauncherShortcut.carbonModifiers(item.keyEquivalentModifierMask) == shortcut.modifiers
            }
        }
        return contains(main)
    }

    private func install(keyCode: UInt32, modifiers: UInt32) throws {
        let target = GetApplicationEventTarget()
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr else { return OSStatus(eventNotHandledErr) }
            let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let owner = Unmanaged<CarbonLauncherRegistration>.fromOpaque(context).takeUnretainedValue()
            return MainActor.assumeIsolated {
                guard id.signature == CarbonLauncherRegistration.signature, id.id == owner.identifier else { return OSStatus(eventNotHandledErr) }
                if owner.press.shouldInvoke(keyDown: isDown) { owner.onInvoke() }
                return noErr
            }
        }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { throw LauncherShortcutError.unavailable(status) }

        let id = EventHotKeyID(signature: Self.signature, id: identifier)
        let result = RegisterEventHotKey(keyCode, modifiers, id, target,
                                         UInt32(kEventHotKeyExclusive), &hotKey)
        guard result == noErr else {
            invalidate()
            if result == eventHotKeyExistsErr { throw LauncherShortcutError.occupied }
            throw LauncherShortcutError.unavailable(result)
        }
    }

    private func invalidate() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
