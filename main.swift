import AppKit
import Carbon.HIToolbox
import Combine
import IOKit
import ServiceManagement
import SwiftUI

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The system-wide `pmset disablesleep` setting. Always read live from the kernel, never cached.
enum LidSleep {
    static var isDisabled: Bool {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IOPower:/IOPowerConnection/IOPMrootDomain")
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, nil, 0)?
            .takeRetainedValue() as? Bool ?? false
    }

    /// Lets this user run exactly these commands as root without a password: the two values of the
    /// setting, and removal of this very rule.
    private static let ruleFile = "/etc/sudoers.d/lidawake-\(getuid())"
    private static let rule = "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, "
        + "/usr/bin/pmset -a disablesleep 1, /bin/rm -f \(ruleFile)"

    static var hasPermission: Bool { FileManager.default.fileExists(atPath: ruleFile) }

    /// Asks for an administrator password only if the sudo rule isn't installed yet.
    static func setDisabled(_ disabled: Bool) throws {
        let pmset = ["/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        // The kernel can lag behind pmset; don't return while `isDisabled` still gives the old value.
        defer {
            let limit = Date(timeIntervalSinceNow: 1)
            while isDisabled != disabled, hasPermission, Date() < limit { usleep(20_000) }
        }
        if sudo(pmset) { return }
        try runAsAdmin("set -e; t=$(/usr/bin/mktemp); /bin/echo '\(rule)' > $t; /usr/sbin/visudo -cf $t; "
            + "/usr/bin/install -m 0440 -o root -g wheel $t \(ruleFile); /bin/rm $t",
            prompt: "LidAwake needs permission to change the lid sleep setting.")
        guard sudo(pmset) else { throw Failure("macOS refused to change the lid sleep setting.") }
    }

    /// Asks for a password only if the rule is from version 1.0, which couldn't remove itself.
    static func revokePermission() throws {
        if !sudo(["/bin/rm", "-f", ruleFile]) {
            try runAsAdmin("/bin/rm -f \(ruleFile)", prompt: "LidAwake wants to remove its permission to change the lid sleep setting.")
        }
        guard !hasPermission else { throw Failure("The lid sleep permission could not be removed.") }
    }

    /// `-k` ignores cached sudo credentials, so success proves the permanent rule works
    /// and sleep can be restored later without a password.
    private static func sudo(_ command: [String]) -> Bool {
        let sudo = Process()
        sudo.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        sudo.arguments = ["-k", "-n"] + command
        sudo.standardOutput = FileHandle.nullDevice
        sudo.standardError = FileHandle.nullDevice
        guard (try? sudo.run()) != nil else { return false }
        sudo.waitUntilExit()
        return sudo.terminationStatus == 0
    }

    private static func runAsAdmin(_ shell: String, prompt: String) throws {
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(shell)\" with prompt \"\(prompt)\" with administrator privileges")?
            .executeAndReturnError(&error)
        guard let error else { return }
        if error[NSAppleScript.errorNumber] as? Int == userCanceledErr { throw CancellationError() }
        throw Failure(error[NSAppleScript.errorMessage] as? String ?? "Could not get administrator permission.")
    }
}

/// Holds a session's caffeinate and guarantees everything is undone, even if this app crashes:
/// the shell waits on a pipe that closes when we close it or die, then restores lid sleep.
final class Guard {
    let options: Options
    private let shell = Process()
    private let pipe = Pipe()

    var isRunning: Bool { shell.isRunning }

    init(_ options: Options) throws {
        self.options = options
        let flags = options.caffeinateFlags
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", """
            trap '' HUP INT TERM
            \(flags.isEmpty ? "" : "/usr/bin/caffeinate -\(flags) ")/bin/cat
            \(options.lid ? "/usr/bin/sudo -k -n /usr/bin/pmset -a disablesleep 0" : "")
            """]
        shell.standardInput = pipe
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        try shell.run()
    }

    func release() {
        try? pipe.fileHandleForWriting.close()
        shell.waitUntilExit()
    }
}

/// The system-wide shortcut. Carbon hot keys need no Accessibility permission.
@MainActor
final class HotKey {
    private let action: () -> Void
    private var registration: EventHotKeyRef?

    init(action: @escaping () -> Void) {
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, _, context in
            let hotKey = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
            // Return to the event loop first: opening a menu blocks until it closes.
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passRetained(self).toOpaque(), nil)
    }

    /// Replaces the registered shortcut. Returns false if macOS refuses the new one.
    func register(_ shortcut: Shortcut?) -> Bool {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        guard let shortcut else { return true }
        return RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers,
                                   EventHotKeyID(signature: 0x4C696441, id: 1), // "LidA"
                                   GetEventDispatcherTarget(), 0, &registration) == noErr
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
    static let shared = App() // NSApplication holds its delegate weakly.

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let banner = Banner()
    private var shownMode: Mode?
    private var settingsWindow: NSWindow?
    private lazy var hotKey = HotKey { [weak self] in self?.toggle() }
    private var hotKeySetting: AnyCancellable?
    private var session: Guard?
    private var deadline: Date?
    /// The password dialog spins the run loop; this keeps ticks and clicks out meanwhile.
    private var busy = false

    func applicationDidFinishLaunching(_: Notification) {
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let settings = Settings.shared
        hotKeySetting = settings.$hotKeyEnabled.combineLatest(settings.$shortcut, settings.$isRecording)
            .sink { [weak self] enabled, shortcut, recording in
                guard let self else { return }
                settings.shortcutRefused = !hotKey.register(enabled && !recording ? shortcut : nil)
            }
        NSApp.mainMenu = makeMainMenu()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        render()
    }

    func applicationWillTerminate(_: Notification) {
        perform { try endSession() }
    }

    // MARK: State

    /// On if we hold a session or anything at all has disabled lid sleep.
    private var isOn: Bool { session != nil || LidSleep.isDisabled }

    /// Nil means indefinitely.
    private func turnOn(forMinutes minutes: Int?) {
        turnOn(until: minutes.map { Date(timeIntervalSinceNow: TimeInterval($0 * 60)) })
    }

    /// Starts a session with the current options, or moves the deadline of one that already matches.
    private func turnOn(until newDeadline: Date?) {
        perform {
            let options = Settings.shared.options
            if session?.options != options {
                try endSession()
                guard !options.isEmpty else { return }
                let new = try Guard(options)
                do { if options.lid { try LidSleep.setDisabled(true) } } catch {
                    new.release()
                    throw error
                }
                session = new
            }
            deadline = newDeadline
        }
    }

    /// Undoes only what our session did.
    private func endSession() throws {
        deadline = nil
        guard let ended = session else { return }
        session = nil
        ended.release()
        if ended.options.lid && LidSleep.isDisabled { try LidSleep.setDisabled(false) }
    }

    /// The user wants normal sleep, so this also clears a setting made outside the app.
    @objc private func turnOff() {
        perform {
            try endSession()
            if LidSleep.isDisabled { try LidSleep.setDisabled(false) }
        }
    }

    private func tick() {
        guard !busy else { return }
        if let session {
            let expired = deadline.map { $0 <= Date() } ?? false
            // Something else re-enabled sleep or killed our helper.
            let broken = !session.isRunning || (session.options.lid && !LidSleep.isDisabled)
            if expired || broken {
                perform { try endSession() }
            } else if session.options != Settings.shared.options {
                turnOn(until: deadline)
            }
        }
        if !Settings.shared.options.lid, session?.options.lid != true, LidSleep.hasPermission {
            perform {
                do { try LidSleep.revokePermission() } catch {
                    // Keep the switch truthful: it is off only when the permission is gone.
                    Settings.shared.options.lid = true
                    throw error
                }
            }
        }
        render()
    }

    private func perform(_ change: () throws -> Void) {
        guard !busy else { return }
        busy = true
        defer { busy = false; render() }
        do { try change() } catch is CancellationError {} catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn’t change lid sleep"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    // MARK: UI

    private var status: String {
        guard isOn else { return "Off: Mac sleeps normally" }
        guard session != nil else { return "On: enabled outside LidAwake" }
        let on = LidSleep.isDisabled ? "On" : "On with lid open"
        guard let deadline else { return "\(on): indefinitely" }
        let minutes = max(1, Int((deadline.timeIntervalSinceNow / 60).rounded(.up)))
        let left = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
        return "\(on): until \(deadline.formatted(date: .omitted, time: .shortened)) (\(left) left)"
    }

    private var mode: Mode {
        guard isOn else {
            return Mode(symbol: "moon.zzz", title: "Normal Sleep", detail: "Your Mac sleeps as usual", isOn: false)
        }
        let symbol = "cup.and.saucer.fill"
        guard session != nil else {
            return Mode(symbol: symbol, title: "Awake", detail: "Sleep was disabled outside LidAwake", isOn: true)
        }
        let until = deadline.map { "Until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Indefinitely"
        return Mode(symbol: symbol, title: "Awake \(until)",
                    detail: LidSleep.isDisabled ? "Even with the lid closed" : "While the lid is open",
                    isOn: true, deadline: deadline)
    }

    private func render() {
        let mode = mode
        // Announce every change, whatever caused it, but not the state found at launch.
        if let shownMode, shownMode != mode, Settings.shared.bannersEnabled { banner.show(mode) }
        shownMode = mode
        item.button?.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: "LidAwake, \(status)")
        item.button?.toolTip = "LidAwake\n\(status)"
    }

    /// Never shown for a menu bar app, but gives the settings window its standard shortcuts.
    private func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        menu.addItem(withTitle: "Quit LidAwake", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let main = NSMenu()
        main.addItem(withTitle: "LidAwake", action: nil, keyEquivalent: "").submenu = menu
        return main
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isOn && !secondary { turnOff() } else { showMenu() }
    }

    /// The global shortcut: off if on, otherwise on for the duration chosen in Settings.
    private func toggle() {
        if isOn {
            turnOff()
        } else if Settings.shared.options.isEmpty {
            showSettings() // It explains that an option must be turned on.
        } else {
            turnOn(forMinutes: Settings.shared.shortcutMinutes)
        }
    }

    private func showMenu() {
        guard !busy else { return }
        // Attach only while open, so the next left click reaches `clicked` instead.
        item.menu = makeMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        if isOn {
            menu.addItem(withTitle: "Turn Off", action: #selector(turnOff), keyEquivalent: "t").target = self
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Keep Awake For"))
        // Without an action AppKit greys the durations out.
        let action = Settings.shared.options.isEmpty ? nil : #selector(presetChosen)
        for (index, minutes) in Settings.shared.presets.enumerated() {
            let entry = menu.addItem(withTitle: Settings.title(minutes), action: action,
                                     keyEquivalent: index < 9 ? "\(index + 1)" : "")
            entry.target = self
            entry.representedObject = minutes
        }
        menu.addItem(withTitle: "Indefinitely", action: action, keyEquivalent: "0").target = self
        if action == nil {
            menu.addItem(withTitle: "Turn on an option in Settings first", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit LidAwake", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        return menu
    }

    @objc private func presetChosen(_ sender: NSMenuItem) {
        turnOn(forMinutes: sender.representedObject as? Int)
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "LidAwake Settings"
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 740, height: 580))
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

if CommandLine.arguments.contains("--register-login-item") {
    try SMAppService.mainApp.register()
    print("Login item enabled:", SMAppService.mainApp.status == .enabled)
    exit(0)
}

MainActor.assumeIsolated {
    NSApplication.shared.delegate = App.shared
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
}
