// Double-tap recognition and the listen-only tap are adapted from Tinycast's
// Features/HotKeys/Model/DoubleTapDetector.swift and Service/ModifierTapMonitor.swift.
// Copyright (C) 2026 Abue Ammar. SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Carbon

enum LauncherModifier: String, CaseIterable, Sendable {
    case shift, control, option, command

    var symbol: String {
        switch self {
        case .shift: "⇧"
        case .control: "⌃"
        case .option: "⌥"
        case .command: "⌘"
        }
    }

    var carbonFlag: UInt32 {
        switch self {
        case .shift: UInt32(shiftKey)
        case .control: UInt32(controlKey)
        case .option: UInt32(optionKey)
        case .command: UInt32(cmdKey)
        }
    }

    fileprivate init?(physicalKey: Int) {
        switch physicalKey {
        case kVK_Shift, kVK_RightShift: self = .shift
        case kVK_Control, kVK_RightControl: self = .control
        case kVK_Option, kVK_RightOption: self = .option
        case kVK_Command, kVK_RightCommand: self = .command
        default: return nil
        }
    }
}

/// Shared by the foreground recorder and the global shortcut. Input timestamps come from
/// the event, so a busy main thread cannot turn slow key presses into a double tap.
struct LauncherDoubleTapDetector {
    private static let maxHold: TimeInterval = 0.25
    private static let maxGap: TimeInterval = 0.30
    private var held: UInt32 = 0
    private var press: (key: Int, startedAt: TimeInterval)?
    private var firstTap: (modifier: LauncherModifier, releasedAt: TimeInterval)?

    mutating func reset() { self = Self() }

    mutating func interrupt() {
        press = nil
        firstTap = nil
    }

    mutating func handle(_ event: NSEvent) -> LauncherModifier? {
        guard event.type == .flagsChanged else { interrupt(); return nil }
        return flagsChanged(key: Int(event.keyCode), flags: event.modifierFlags, at: event.timestamp)
    }

    mutating func flagsChanged(key: Int, flags: NSEvent.ModifierFlags, at time: TimeInterval) -> LauncherModifier? {
        let previous = held
        held = LauncherShortcut.carbonModifiers(flags)
        guard let modifier = LauncherModifier(physicalKey: key), !flags.contains(.function) else {
            interrupt()
            return nil
        }
        if held != 0 {
            // Starting from zero also rejects a second side of the same modifier and
            // stops an ordinary chord's release from being mistaken for a new press.
            if previous == 0, held == modifier.carbonFlag {
                press = (key, time)
            } else {
                interrupt()
            }
            return nil
        }
        guard let press, press.key == key, (0...Self.maxHold).contains(time - press.startedAt) else {
            interrupt()
            return nil
        }
        self.press = nil
        if let firstTap, firstTap.modifier == modifier,
           (0...Self.maxGap).contains(press.startedAt - firstTap.releasedAt) {
            self.firstTap = nil
            return modifier
        }
        firstTap = (modifier, time)
        return nil
    }
}

@MainActor
final class LauncherDoubleTapRegistration {
    private let modifier: LauncherModifier
    private let invoke: @MainActor () -> Void
    private var detector = LauncherDoubleTapDetector()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var recording = false
    private var acceptAfter: TimeInterval = 0

    private init(_ modifier: LauncherModifier, onInvoke: @escaping @MainActor () -> Void) {
        self.modifier = modifier
        invoke = onInvoke
    }

    static func register(_ modifier: LauncherModifier, onInvoke: @escaping @MainActor () -> Void) throws
        -> LauncherHotKeyController.Registration {
        guard CGPreflightListenEventAccess() else { throw LauncherShortcutError.inputMonitoring }
        let registration = LauncherDoubleTapRegistration(modifier, onInvoke: onInvoke)
        try registration.install()
        return .init(cancel: registration.invalidate, setRecording: registration.setRecording)
    }

    private func install() throws {
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        // This source is serviced exclusively on the main run loop. Ordinary keys and
        // clicks only interrupt a pending gesture; their characters and codes are never read.
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                                           eventsOfInterest: mask, callback: { _, type, event, context in
            if let context {
                let owner = Unmanaged<LauncherDoubleTapRegistration>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { owner.receive(type, event: event) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw CGPreflightListenEventAccess() ? LauncherShortcutError.unavailable(OSStatus(paramErr)) : .inputMonitoring
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            throw LauncherShortcutError.unavailable(OSStatus(memFullErr))
        }
        self.port = port
        self.source = source
        acceptAfter = ProcessInfo.processInfo.systemUptime
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func receive(_ type: CGEventType, event: CGEvent) {
        guard let port, !recording else { return }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            detector.reset()
            acceptAfter = ProcessInfo.processInfo.systemUptime
            CGEvent.tapEnable(tap: port, enable: true)
            return
        }
        guard type == .flagsChanged else { detector.interrupt(); return }
        let timestamp = TimeInterval(event.timestamp) / 1_000_000_000
        guard timestamp > acceptAfter else { return }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
        guard detector.flagsChanged(key: key, flags: flags, at: timestamp) == modifier else { return }
        // Release the event tap callback before opening a window or loading the app catalog.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.port != nil, !self.recording, timestamp > self.acceptAfter else { return }
            self.invoke()
        }
    }

    private func setRecording(_ active: Bool) {
        recording = active
        detector.reset()
        acceptAfter = ProcessInfo.processInfo.systemUptime
        if let port { CGEvent.tapEnable(tap: port, enable: !active) }
    }

    private func invalidate() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
        source = nil
        port = nil
        detector.reset()
    }

    isolated deinit { invalidate() }
}
