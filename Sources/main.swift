import Cocoa
import SwiftUI
import Speech
import AVFoundation
import ServiceManagement

// MARK: - Small helpers

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, checked: Bool = false, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

func infoItem(_ title: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
}

enum Log {
    private static let url: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("Glide.log")
    }()
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    static func write(_ message: String) {
        let line = "\(formatter.string(from: Date()))  \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let state = WidgetState()
    private let listener = VoiceListener()
    private var panel: WidgetPanel!
    private var statusItem: NSStatusItem!
    private var paused = false
    private var listenerError: String?
    private var permissionProblem: (message: String, pane: String)?
    private var askedForAccessibility = false
    private var trustTimer: Timer?
    private var lastHeard = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = WidgetPanel(rootView: WidgetView(state: state),
                            onClick: { [weak self] in self?.widgetClicked() },
                            menu: { [weak self] in self?.buildMenu() ?? NSMenu() })
        panel.orderFrontRegardless()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = NSMenu()
        statusItem.menu?.delegate = self
        updateStatusIcon()

        listener.onLevel = { [weak self] in self?.state.push(level: $0) }
        listener.onHeard = { [weak self] text in
            self?.lastHeard = text
            self?.state.show(heard: text)
        }
        listener.onError = { [weak self] message in
            self?.listenerError = message
            self?.refreshMode()
        }
        listener.onCommand = { [weak self] command in self?.handle(command) }
        listener.onLog = { Log.write($0) }

        trustTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshMode()
        }

        Log.write("Glide started (on-device recognition: \(listener.isOnDevice))")
        requestPermissionsThenListen()
    }

    // MARK: Permissions

    private func requestPermissionsThenListen() {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self.permissionProblem = ("Click to allow Speech Recognition", "Privacy_SpeechRecognition")
                    self.refreshMode()
                    return
                }
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        guard granted else {
                            self.permissionProblem = ("Click to allow the Microphone", "Privacy_Microphone")
                            self.refreshMode()
                            return
                        }
                        self.permissionProblem = nil
                        if !KeySender.isTrusted && !self.askedForAccessibility {
                            self.askedForAccessibility = true
                            KeySender.promptForTrust()
                        }
                        if !self.paused { self.listener.start() }
                        self.refreshMode()
                    }
                }
            }
        }
    }

    private func refreshMode() {
        let mode: WidgetState.Mode
        if let problem = permissionProblem {
            mode = .problem(problem.message)
        } else if paused {
            mode = .paused
        } else if !KeySender.isTrusted {
            mode = .needsAccessibility
        } else if let error = listenerError {
            mode = .problem(error)
        } else if listener.isRunning {
            mode = .listening
        } else {
            mode = .starting
        }
        if state.mode != mode {
            Log.write("State: \(mode)")
            state.mode = mode
            updateStatusIcon()
        }
    }

    // MARK: Actions

    private func handle(_ command: SlideCommand) {
        guard !paused else { return }
        let trusted = KeySender.isTrusted
        if trusted { KeySender.send(command) }
        state.show(command: command)
        let trigger = lastHeard.split(separator: " ").suffix(4).joined(separator: " ")
        Log.write("\(command.title)\(trusted ? "" : " (not sent: Accessibility off)")  ← heard: \"…\(trigger)\"")
    }

    private func widgetClicked() {
        if let problem = permissionProblem {
            open(pane: problem.pane)
            // Re-check once they come back from Settings.
            requestPermissionsThenListen()
            return
        }
        if let error = listenerError, error.contains("Dictation") {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        if !paused && !KeySender.isTrusted {
            KeySender.promptForTrust()
            KeySender.openAccessibilitySettings()
            return
        }
        togglePause()
    }

    private func togglePause() {
        paused.toggle()
        if paused { listener.stop() } else { listener.start() }
        refreshMode()
    }

    private func open(pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func updateStatusIcon() {
        let name: String
        switch state.mode {
        case .listening: name = "waveform"
        case .paused: name = "mic.slash"
        default: name = "exclamationmark.triangle"
        }
        statusItem?.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Glide")
    }

    // MARK: Menu

    fileprivate func buildMenu() -> NSMenu {
        let menu = NSMenu()
        populate(menu)
        return menu
    }

    fileprivate func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        let statusText: String
        switch state.mode {
        case .listening: statusText = "Listening"
        case .paused: statusText = "Paused"
        case .starting: statusText = "Starting…"
        case .needsAccessibility: statusText = "Needs Accessibility permission"
        case .problem(let m): statusText = m
        }
        menu.addItem(infoItem("Glide — \(statusText)"))
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem(paused ? "Resume Listening" : "Pause Listening") { [weak self] in
            self?.togglePause()
        })
        menu.addItem(ClosureMenuItem(panel.isVisible ? "Hide Widget" : "Show Widget") { [weak self] in
            guard let panel = self?.panel else { return }
            if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }
        })

        let keyMenu = NSMenu()
        for key in NextKey.allCases {
            keyMenu.addItem(ClosureMenuItem(key.title, checked: key == NextKey.current) {
                NextKey.current = key
            })
        }
        let keyItem = NSMenuItem(title: "“Next slide” presses", action: nil, keyEquivalent: "")
        keyItem.submenu = keyMenu
        menu.addItem(keyItem)

        let loginEnabled = SMAppService.mainApp.status == .enabled
        menu.addItem(ClosureMenuItem("Open at Login", checked: loginEnabled) {
            if loginEnabled { try? SMAppService.mainApp.unregister() } else { try? SMAppService.mainApp.register() }
        })

        menu.addItem(.separator())
        menu.addItem(infoItem("Forward:  “next slide”, “go forward”"))
        menu.addItem(infoItem("Back:  “go back”, “previous slide”"))
        menu.addItem(infoItem("Click the widget to pause · drag to move"))
        menu.addItem(infoItem("Speech: \(listener.engineName)"))
        if !KeySender.isTrusted {
            menu.addItem(ClosureMenuItem("Open Accessibility Settings…") {
                KeySender.promptForTrust()
                KeySender.openAccessibilitySettings()
            })
        }
        menu.addItem(ClosureMenuItem("Show Log") {
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Glide.log")
            NSWorkspace.shared.open(url)
        })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Quit Glide", key: "q") { NSApp.terminate(nil) })
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) { populate(menu) }
}

// MARK: - Entry point

if CommandLine.arguments.contains("--selftest") {
    let failures = CommandMatcher.selfTest()
    if failures.isEmpty {
        print("Matcher self-test: all cases passed")
        exit(0)
    }
    failures.forEach { print("FAIL: \($0)") }
    exit(1)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
