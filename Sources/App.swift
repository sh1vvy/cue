import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let model = Model()
    private var item: NSStatusItem!
    private var panel: Panel!
    private var closedAt = Date.distantPast
    private var bag = Set<AnyCancellable>()
    private var monitor: Any?
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "Cue"
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        item.button?.setAccessibilityLabel("Cue")

        let size = NSSize(width: PanelView.width + PanelView.margin * 2, height: 520)
        panel = Panel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Cue"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.delegate = self
        let host = NSHostingView(rootView: PanelView(model: model))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        model.close = { [weak self] in self?.hide() }
        model.$now.map { $0?.playing == true }.removeDuplicates().sink { [weak self] playing in
            let image = NSImage(systemSymbolName: playing ? "waveform" : "music.note", accessibilityDescription: "Cue")?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
            image?.isTemplate = true
            self?.item.button?.image = image
        }.store(in: &bag)
        model.start()

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) ?? true } ? e : nil
        }
        registerHotKey()
        installEditMenu()
        #if TESTING
        DistributedNotificationCenter.default().addObserver(forName: .init("cue.test"), object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, let line = n.object as? String else { return }
                let parts = line.split(separator: " ", maxSplits: 1).map(String.init), arg = parts.count > 1 ? parts[1] : ""
                switch parts[0] {
                case "show": self.show()
                case "hide": self.hide()
                case "peek": self.panel.becomesKeyOnlyIfNeeded = true; self.model.opened(); self.panel.orderFrontRegardless() // never takes the keyboard
                case "click":
                    let p = arg.split(separator: " ").compactMap { Double($0) }, h = self.panel.frame.height
                    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: p[0], y: h - p[1]), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: self.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { self.panel.sendEvent(e) }
                    }
                case "type": self.model.text = arg
                case "enter": self.model.submit(queue: arg == "queue")
                case "down": self.model.move(1)
                case "settings": self.model.settings = arg != "off"
                case "key": self.model.testKey(arg)
                case "slow": self.model.slowToConnect = true; self.model.connected = false
                default: break
                }
            }
        }
        #endif
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.show() }
        }
    }

    /// Opening the app again (Finder, Spotlight) shows the panel
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool { show(); return false }

    /// True when the event should carry on to the focused view
    private func handle(_ e: NSEvent) -> Bool {
        guard panel.isKeyWindow else { return true }
        if let t = panel.firstResponder as? NSTextView, t.hasMarkedText() { return true }
        switch Int(e.keyCode) {
        case kVK_Escape:
            if model.settings { model.settings = false } else if !model.text.isEmpty { model.text = "" } else { hide() }
            return false
        case kVK_ANSI_Comma where e.modifierFlags.contains(.command): model.settings = true; return false
        case kVK_DownArrow where !model.settings: model.move(1); return false
        case kVK_UpArrow where !model.settings: model.move(-1); return false
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if model.settings { return true }
            model.submit(queue: e.modifierFlags.contains(.command))
            return false
        default: return true
        }
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseDown || NSApp.currentEvent?.modifierFlags.contains(.control) == true { return menu() }
        toggle()
    }

    private func toggle() {
        // Clicking the icon while open first takes focus away, which already closed the panel
        if panel.isVisible && model.visible { hide() } else if Date().timeIntervalSince(closedAt) > 0.25 { show() }
    }

    private func show() {
        let anchor = item.button?.window?.frame
        let screen = item.button?.window?.screen ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame, w = panel.frame.width
        let x = min(max((anchor?.midX ?? area.midX) - w / 2, area.minX - PanelView.margin + 8), area.maxX - w + PanelView.margin - 8)
        panel.setFrameOrigin(NSPoint(x: x, y: area.maxY - panel.frame.height))
        panel.makeKeyAndOrderFront(nil)
        model.opened()
        item.button?.highlight(true)
    }

    private func hide() {
        guard model.visible else { return }
        closedAt = Date()
        model.closed()
        item.button?.highlight(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { if !self.model.visible { self.panel.orderOut(nil) } }
    }

    func windowDidResignKey(_: Notification) {
        guard model.visible, Date().timeIntervalSince(model.openedTidal) < 10 else { return hide() }
        // TIDAL is starting because of Cue: stay open and keep what is being typed. Anything else closes the panel as usual.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            guard model.visible, !panel.isKeyWindow else { return }
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Model.tidal { panel.makeKeyAndOrderFront(nil) } else { hide() }
        }
    }

    private func menu() {
        hide()
        let m = NSMenu()
        m.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        m.addItem(withTitle: "Connect TIDAL…", action: #selector(connect), keyEquivalent: "").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Cue", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }
    @objc private func openSettings() { show(); model.settings = true }
    @objc private func connect() { model.connectTidal() }

    /// Without a main menu, ⌘V and friends don't reach text fields
    private func installEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu(), holder = NSMenuItem()
        holder.submenu = edit
        main.addItem(holder)
        NSApp.mainMenu = main
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            MainActor.assumeIsolated { Unmanaged<AppDelegate>.fromOpaque(me!).takeUnretainedValue().toggle() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey | shiftKey), EventHotKeyID(signature: 0x43554531, id: 1), GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr { NSLog("Cue: shortcut unavailable (\(status))") }
    }
}

@main
enum Main {
    @MainActor static let delegate = AppDelegate()
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}
