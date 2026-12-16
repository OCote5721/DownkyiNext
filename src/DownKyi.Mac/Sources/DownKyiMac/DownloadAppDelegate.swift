import AppKit
import SwiftUI

@MainActor
final class DownloadAppDelegate: NSObject, NSApplicationDelegate {
    weak var downloads: DownloadModel?
    private var keyboardMonitor: Any?
    private var quitKey: UInt16?
    private var holdTimer: Timer?
    private var dismissTimer: Timer?
    private var warning: NSPanel?
    private var isPreparingToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleQuitShortcut(event)
        }
    }

    func applicationDidResignActive(_ notification: Notification) {
        stopHolding()
        hideWarning()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        stopHolding()
        hideWarning()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func handleQuitShortcut(_ event: NSEvent) -> NSEvent? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        switch event.type {
        case .keyDown:
            guard modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "q" else {
                stopHolding()
                return event
            }
            if isPreparingToQuit || quitKey != nil { return nil }
            if event.isARepeat { return nil }
            guard downloads?.isDownloading == true else { return event }
            quitKey = event.keyCode
            showWarning()
            holdTimer = Timer.scheduledTimer(timeInterval: 1.2, target: self,
                selector: #selector(completeHold), userInfo: nil, repeats: false)
            return nil
        case .keyUp where event.keyCode == quitKey:
            stopHolding()
            return nil
        case .flagsChanged where modifiers == .command:
            return event
        default:
            stopHolding()
            return event
        }
    }

    private func stopHolding() {
        holdTimer?.invalidate()
        holdTimer = nil
        quitKey = nil
    }

    @objc private func completeHold() {
        guard NSApp.isActive, quitKey != nil else {
            stopHolding()
            return
        }
        stopHolding()
        hideWarning()
        // AppKit may enter its own run loop while the delegate saves the queue.
        NSApp.terminate(nil)
    }

    private func showWarning() {
        let content = VStack(spacing: 9) {
            Text("按住 ⌘Q 以退出")
                .font(.system(size: 25, weight: .semibold))
            Text("有任务正在进行")
                .font(.system(size: 17))
                .foregroundStyle(.secondary)
        }
        .frame(width: 400, height: 108)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 20))
        let view = NSHostingView(rootView: content)
        let panel = warning ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: true)
        panel.identifier = NSUserInterfaceItemIdentifier("quit-hold-warning")
        panel.level = .floating
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.appearance = NSApp.keyWindow?.effectiveAppearance
        panel.contentView = view
        let size = view.fittingSize
        panel.setContentSize(size)
        if let frame = NSApp.keyWindow?.frame ?? NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        panel.orderFront(nil)
        warning = panel
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(timeInterval: 2, target: self,
            selector: #selector(hideWarning), userInfo: nil, repeats: false)
    }

    @objc private func hideWarning() {
        warning?.orderOut(nil)
        warning = nil
        dismissTimer?.invalidate()
        dismissTimer = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isPreparingToQuit { return .terminateLater }
        guard let downloads, downloads.isDownloading || downloads.hasUnsavedJobs || downloads.queuePersistenceError != nil else {
            return .terminateNow
        }
        stopHolding()
        hideWarning()
        isPreparingToQuit = true
        Task {
            while !(await downloads.prepareToQuit()) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "无法保存下载队列"
                alert.informativeText = (downloads.queuePersistenceError ?? "无法写入下载队列。")
                    + "\n若仍然退出，重开时可能无法恢复部分任务。"
                alert.addButton(withTitle: "重试")
                alert.addButton(withTitle: "留在应用")
                alert.addButton(withTitle: "仍然退出")
                switch alert.runModal() {
                case .alertFirstButtonReturn: continue
                case .alertThirdButtonReturn:
                    sender.reply(toApplicationShouldTerminate: true)
                default:
                    downloads.cancelQuit()
                    isPreparingToQuit = false
                    sender.reply(toApplicationShouldTerminate: false)
                }
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
