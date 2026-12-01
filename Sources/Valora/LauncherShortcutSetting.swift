import AppKit
import Carbon
import SwiftUI

struct LauncherShortcutSetting: View {
    @ObservedObject var controller: LauncherHotKeyController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("唤起快捷键")
                Spacer()
                LauncherShortcutRecorder(controller: controller)
                    .fixedSize()
            }
            .font(.system(size: 13.5))
            .frame(minHeight: 41)
            if !controller.isRecording, let message = controller.message {
                Text(message).font(.caption).foregroundStyle(.secondary).padding(.bottom, 9)
            }
        }
        .padding(.horizontal, 12)
    }
}

private struct LauncherShortcutRecorder: NSViewRepresentable {
    @ObservedObject var controller: LauncherHotKeyController

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton(title: "", target: nil, action: nil)
        button.isBordered = false
        button.target = button
        button.action = #selector(RecorderButton.toggleRecording)
        button.setAccessibilityLabel("录制启动台快捷键")
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.controller = controller
        button.isEnabled = context.environment.isEnabled && controller.isEnabled
        if !controller.isRecording { button.removeCapture() }
        let help = "点按后输入组合键，或连续轻点两次同一个修饰键。录制时按 Delete 清除，按 Esc 取消。"
        button.toolTip = help
        button.setAccessibilityHelp(help)
        button.setAccessibilityValue(controller.isRecording ? "正在录制" : (controller.shortcut?.title ?? "未设置"))
        button.needsDisplay = true
    }

    static func dismantleNSView(_ button: RecorderButton, coordinator: ()) {
        button.finishRecording()
    }

    @MainActor
    final class RecorderButton: NSButton {
        weak var controller: LauncherHotKeyController?
        private var monitor: Any?
        private var heldModifiers: UInt32 = 0
        private var doubleTap = LauncherDoubleTapDetector()

        override var acceptsFirstResponder: Bool { isEnabled }
        override var intrinsicContentSize: NSSize { NSSize(width: 145, height: 29) }

        private var outline: NSBezierPath {
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        }

        override func drawFocusRingMask() { outline.fill() }

        override func draw(_ dirtyRect: NSRect) {
            let recording = controller?.isRecording == true
            let outline = self.outline
            let accent = LauncherPanelSurface.accentColor
            let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let border: NSColor = increasedContrast ? .separatorColor : .labelColor.withAlphaComponent(dark ? 0.18 : 0.08)
            if recording || cell?.isHighlighted == true {
                (recording ? accent : .labelColor).withAlphaComponent(0.06).setFill()
                outline.fill()
            }
            (recording ? accent : border).setStroke()
            outline.stroke()

            let shortcut = controller?.shortcut
            let flags = recording ? heldModifiers : shortcut?.modifiers ?? 0
            let muted = increasedContrast || dark ? NSColor.secondaryLabelColor
                : NSColor(srgbRed: 152 / 255, green: 152 / 255, blue: 159 / 255, alpha: 1)
            let active = isEnabled ? accent : .disabledControlTextColor
            let inactive = isEnabled ? muted : .disabledControlTextColor
            let font = NSFont.systemFont(ofSize: 13)
            let glyphs: [LauncherModifier] = [.shift, .control, .option, .command]
            let centerY = bounds.midY + (isFlipped ? -0.5 : 0.5)
            var x: CGFloat = 8
            for modifier in glyphs {
                let color = flags & modifier.carbonFlag == 0 ? inactive : active
                let label = NSAttributedString(string: modifier.symbol, attributes: [.font: font, .foregroundColor: color])
                let size = label.size()
                label.draw(at: NSPoint(x: x + (15 - size.width) / 2, y: centerY - size.height / 2))
                x += 15
            }
            let key = recording ? "请按键" : (shortcut?.keyTitle ?? "")
            let title = NSAttributedString(string: key, attributes: [.font: font, .foregroundColor: active])
            title.draw(at: NSPoint(x: x + 3, y: centerY - title.size().height / 2))
        }

        @objc func toggleRecording() {
            guard let controller, isEnabled else { return }
            if controller.isRecording {
                finishRecording()
                return
            }
            guard let window, window.makeFirstResponder(self) else { return }
            removeCapture()
            controller.beginRecording()
            NotificationCenter.default.addObserver(self, selector: #selector(finishRecording),
                                                   name: NSWindow.didResignKeyNotification, object: window)
            // A window-local monitor captures even a menu key equivalent before dispatch.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown
            ]) { [weak self] event in
                guard let self else { return event }
                return self.record(event)
            }
        }

        private func record(_ event: NSEvent) -> NSEvent? {
            guard let controller, controller.isRecording, let window, window.isKeyWindow,
                  window.firstResponder === self, event.window == nil || event.window === window else { return event }
            let tap = doubleTap.handle(event)
            if event.type == .flagsChanged {
                heldModifiers = LauncherShortcut.carbonModifiers(event.modifierFlags)
                needsDisplay = true
                if let tap {
                    controller.assign(.doubleTap(tap))
                    removeCapture()
                }
                return event
            }
            guard event.type == .keyDown else { return event }
            guard !event.isARepeat else { return nil }
            let modifiers = LauncherShortcut.carbonModifiers(event.modifierFlags)
            switch (Int(event.keyCode), modifiers) {
            case (kVK_Escape, 0):
                finishRecording()
            case (kVK_Delete, 0), (kVK_ForwardDelete, 0):
                controller.clear()
                removeCapture()
            default:
                let shortcut = LauncherShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers)
                if shortcut.isAssignable {
                    controller.assign(shortcut)
                    removeCapture()
                } else {
                    NSSound.beep()
                }
            }
            return nil
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { finishRecording() }
            return resigned
        }

        @objc func finishRecording() {
            removeCapture()
            if controller?.isRecording == true { controller?.endRecording() }
        }

        func removeCapture() {
            doubleTap.reset()
            heldModifiers = 0
            guard let monitor else { return }
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        }
    }
}
