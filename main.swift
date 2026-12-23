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

    /// True from just before we disable lid sleep until we know it is restored. macOS keeps the setting
    /// across restarts, so this tells a leftover of ours from a choice made elsewhere.
    static var isOurs: Bool {
        get { UserDefaults.standard.bool(forKey: "lidSleepIsOurs") }
        set { UserDefaults.standard.set(newValue, forKey: "lidSleepIsOurs") }
    }

    static func restore(asking: Bool) throws {
        if isDisabled { try setDisabled(false, asking: asking) }
        isOurs = false
    }

    /// If the sudo rule isn't installed yet, asks for an administrator password or, when nobody may
    /// be there to answer, fails.
    static func setDisabled(_ disabled: Bool, asking: Bool) throws {
        let pmset = ["/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        // The kernel can lag behind pmset; don't return while `isDisabled` still gives the old value.
        defer {
            let limit = Date(timeIntervalSinceNow: 1)
            while isDisabled != disabled, hasPermission, Date() < limit { usleep(20_000) }
        }
        if sudo(pmset) { return }
        guard asking else { throw Failure("LidAwake has no permission to change the lid sleep setting.") }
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

/// A system-wide shortcut. Carbon hot keys need no Accessibility permission.
@MainActor
final class HotKey {
    private static var count: UInt32 = 0
    private let id: EventHotKeyID
    private let action: () -> Void
    private var registration: EventHotKeyRef?

    init(action: @escaping () -> Void) {
        Self.count += 1
        id = EventHotKeyID(signature: 0x4C696441, id: Self.count) // "LidA"
        self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            let hotKey = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
            // Every handler sees every hot key, so pass on the ones that aren't ours.
            var pressed = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard pressed.id == hotKey.id.id else { return OSStatus(eventNotHandledErr) }
            // Return to the event loop first: opening a menu blocks until it closes.
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &pressed, Unmanaged.passRetained(self).toOpaque(), nil)
    }

    /// Replaces the registered keys. Returns false if macOS refuses the new ones.
    func register(_ keys: Shortcut?) -> Bool {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
        guard let keys else { return true }
        return RegisterEventHotKey(keys.keyCode, keys.carbonModifiers, id, GetEventDispatcherTarget(), 0,
                                   &registration) == noErr
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
    static let shared = App() // NSApplication holds its delegate weakly.

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let banner = Banner()
    private var shownMode: Mode?
    private var settingsWindow: NSWindow?
    private var hotKeys: [(shortcut: GlobalShortcut, hotKey: HotKey)] = []
    private var hotKeySettings: AnyCancellable?
    private var session: Session? { didSet { Session.saved = session } }
    private var caffeinate: (flags: String, helper: Helper)?
    private var lidHold: Helper?
    private var isUpdating = false
    /// When we turned the screen off. Nil again once the user is back.
    private var screenOffSince: Date?
    private var screenOffTask: Task<Void, Never>?
    /// The password dialog spins the run loop; this keeps ticks and clicks out meanwhile.
    private var busy = false

    func applicationDidFinishLaunching(_: Notification) {
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let settings = Settings.shared
        hotKeys = [(settings.toggleShortcut, HotKey { [weak self] in self?.toggle() }),
                   (settings.screenShortcut, HotKey { [weak self] in self?.turnOnWithScreenOff() })]
        let changes = hotKeys.flatMap { [$0.shortcut.$isEnabled.map { _ in }.eraseToAnyPublisher(),
                                         $0.shortcut.$keys.map { _ in }.eraseToAnyPublisher()] }
        hotKeySettings = Publishers.MergeMany(changes + [settings.$recording.map { _ in }.eraseToAnyPublisher()])
            .receive(on: DispatchQueue.main) // The values are published just before they are set.
            .sink { [weak self] in self?.registerHotKeys() }
        NSApp.mainMenu = makeMainMenu()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        Updater.shared.relaunch = { [weak self] in self?.relaunchUpdated() }
        render()
        recover()
        if CommandLine.arguments.contains("--updated"), settings.bannersEnabled {
            banner.show(Mode(symbol: "arrow.down", title: "LidAwake Updated",
                             detail: "Now running version \(Updater.version)", isOn: false))
        }
    }

    /// Opens the new version as soon as this one has quit. A running session continues there.
    private func relaunchUpdated() {
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/bin/sh")
        opener.arguments = ["-c", "while kill -0 $0 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$1\" --args --updated",
                            "\(getpid())", Bundle.main.bundlePath]
        do { try opener.run() } catch { return NSLog("LidAwake: could not reopen: %@", error.localizedDescription) }
        session?.boot = "" // Lets it resume although the Mac didn't restart.
        isUpdating = true
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        // Only a log out, restart, shutdown or update lets the session resume. The event is gone after this.
        if !isSystemQuitting, !isUpdating { Session.saved = nil }
        return .terminateNow
    }

    /// Frees all keys first, so that keys given up by one shortcut are available to the other.
    private func registerHotKeys() {
        for entry in hotKeys { _ = entry.hotKey.register(nil) }
        for (shortcut, hotKey) in hotKeys {
            let isActive = shortcut.isEnabled && Settings.shared.recording == nil
            shortcut.isRefused = !hotKey.register(isActive ? shortcut.keys : nil)
        }
    }

    /// Never asks or alerts: that could hold up a restart that nobody is there to confirm.
    func applicationWillTerminate(_: Notification) {
        caffeinate?.helper.release()
        if let lidHold {
            lidHold.release()
            // If this fails, `recover` finishes the job at the next launch.
            try? LidSleep.restore(asking: false)
        }
        UserDefaults.standard.synchronize()
    }

    /// Whether the current quit is part of a log out, restart or shutdown.
    private var isSystemQuitting: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let key = AEKeyword(kAEQuitReason)
        guard let reason = event?.attributeDescriptor(forKeyword: key) ?? event?.paramDescriptor(forKeyword: key)
        else { return false }
        return ![reason.typeCodeValue, reason.enumCodeValue].contains(OSType(kAEQuitAll))
    }

    /// Continues a session that a restart interrupted, or cleans up what it left behind.
    private func recover() {
        var resumeFailed = false
        if var saved = Session.saved, saved.boot != Session.currentBoot, !saved.isExpired,
           !Settings.shared.options.isEmpty {
            saved.boot = Session.currentBoot
            perform(quietly: true) {
                session = saved
                do { try hold(asking: false) } catch {
                    resumeFailed = true
                    try endSession(asking: false)
                }
            }
        } else {
            Session.saved = nil
        }
        if lidHold == nil, LidSleep.isOurs {
            perform(quietly: true) { try LidSleep.restore(asking: false) }
        }
        if resumeFailed {
            banner.show(Mode(symbol: "exclamationmark", title: "Session Not Resumed",
                             detail: "Turn LidAwake on again to continue", isOn: false))
        }
    }

    // MARK: State

    /// On if we hold a session or anything at all has disabled lid sleep.
    private var isOn: Bool { session != nil || LidSleep.isDisabled }

    /// Nil means indefinitely.
    private func turnOn(forMinutes minutes: Int?) {
        turnOn(until: minutes.map { Date(timeIntervalSinceNow: TimeInterval($0 * 60)) })
    }

    private func turnOn(until deadline: Date?) {
        perform {
            guard !Settings.shared.options.isEmpty else { return }
            let wasOn = session != nil
            session = Session(deadline: deadline)
            do { try hold(asking: true) } catch {
                try? endSession(asking: false)
                throw error
            }
            // Long enough to see the banner and let go of the mouse.
            if !wasOn, Settings.shared.turnsOffScreen { turnOffScreen(after: 3) }
        }
    }

    /// Undoes only what our session did.
    private func endSession(asking: Bool) throws {
        session = nil
        screenOffTask?.cancel()
        try hold(asking: asking)
    }

    /// The user wants normal sleep, so this also clears a setting made outside the app.
    @objc private func turnOff() {
        perform {
            try endSession(asking: true)
            try LidSleep.restore(asking: true)
        }
    }

    private func turnOffScreen(after delay: TimeInterval) {
        screenOffTask?.cancel()
        screenOffTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            screenOffSince = Date()
            perform(quietly: true) { try hold(asking: false) } // Lets go of the display first.
            do { try Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"]) } catch {
                NSLog("LidAwake: could not turn off the screen: %@", error.localizedDescription)
            }
        }
    }

    /// Mouse or keyboard use since the screen went off. A notification that lights it up doesn't count,
    /// so the screen can go dark again by itself. The first second is the hand leaving the mouse.
    private func isUserBack(since off: Date) -> Bool {
        guard let anyInput = CGEventType(rawValue: ~0) else { return true }
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyInput)
        return Date(timeIntervalSinceNow: -idle) > off.addingTimeInterval(1)
    }

    private var pausedUntil: Date? {
        let settings = Settings.shared
        guard settings.pausesForUpdates, !settings.options.caffeinateFlags.isEmpty else { return nil }
        return session?.pausedUntil()
    }

    /// What should be held right now.
    private var wanted: (flags: String, lid: Bool) {
        guard session != nil else { return ("", false) }
        var options = Settings.shared.options
        if screenOffSince != nil, options.display {
            options.display = false
            options.idle = true // Keeping the display on also kept the Mac awake.
        }
        return (pausedUntil == nil ? options.caffeinateFlags : "", options.lid)
    }

    /// Makes what is held match what is wanted. The two parts are independent, so changing one
    /// never lets the Mac sleep through the other.
    private func hold(asking: Bool) throws {
        let wanted = wanted
        if (caffeinate?.flags ?? "") != wanted.flags {
            let old = caffeinate
            caffeinate = wanted.flags.isEmpty ? nil : (wanted.flags, try Helper.caffeinate(wanted.flags))
            old?.helper.release()
        }
        if wanted.lid, lidHold == nil {
            let new = try Helper.restoringLidSleep()
            LidSleep.isOurs = true
            do { try LidSleep.setDisabled(true, asking: asking) } catch {
                new.release()
                if !LidSleep.isDisabled { LidSleep.isOurs = false }
                throw error
            }
            lidHold = new
        } else if !wanted.lid, let old = lidHold {
            lidHold = nil
            old.release()
            try LidSleep.restore(asking: asking)
        }
    }

    private func tick() {
        guard !busy else { return }
        if let off = screenOffSince, isUserBack(since: off) { screenOffSince = nil }
        let options = Settings.shared.options
        if let session {
            // Something else re-enabled sleep or killed a helper.
            let broken = caffeinate?.helper.isRunning == false || lidHold?.isRunning == false
                || (lidHold != nil && !LidSleep.isDisabled)
            if session.isExpired || broken {
                perform(quietly: true) { try endSession(asking: false) }
            } else if options.isEmpty {
                perform { try endSession(asking: true) }
            } else if wanted.lid != (lidHold != nil) || wanted.flags != caffeinate?.flags ?? "" {
                // Only the user changes the lid option; a pause starts and ends unattended.
                let asking = wanted.lid != (lidHold != nil)
                perform(quietly: !asking) {
                    do { try hold(asking: asking) } catch {
                        try? endSession(asking: false)
                        throw error
                    }
                }
            }
        }
        if !options.lid, lidHold == nil, !LidSleep.isOurs, LidSleep.hasPermission {
            perform {
                do { try LidSleep.revokePermission() } catch {
                    // Keep the switch truthful: it is off only when the permission is gone.
                    Settings.shared.options.lid = true
                    throw error
                }
            }
        }
        render()
        // Never unattended while on: reopening lets the Mac sleep for a moment.
        Updater.shared.runSchedule(canInstall: !isOn && settingsWindow?.isVisible != true)
    }

    /// `quietly` is for changes nobody asked for just now: they show no alert.
    private func perform(quietly: Bool = false, _ change: () throws -> Void) {
        guard !busy else { return }
        busy = true
        defer { busy = false; render() }
        do { try change() } catch is CancellationError {} catch {
            guard !quietly else { return NSLog("LidAwake: %@", error.localizedDescription) }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Couldn’t change lid sleep"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    // MARK: UI

    private static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    private var status: String {
        guard isOn else { return "Off: Mac sleeps normally" }
        guard let session else {
            return LidSleep.isOurs ? "On: sleep couldn’t be restored" : "On: enabled outside LidAwake"
        }
        if let pausedUntil { return "Paused until \(Self.time(pausedUntil)) for macOS updates" }
        let on = LidSleep.isDisabled ? "On" : "On with lid open"
        guard let deadline = session.deadline else { return "\(on): indefinitely" }
        let minutes = max(1, Int((deadline.timeIntervalSinceNow / 60).rounded(.up)))
        let left = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
        return "\(on): until \(Self.time(deadline)) (\(left) left)"
    }

    private var mode: Mode {
        guard isOn else {
            return Mode(symbol: "moon.zzz", title: "Normal Sleep", detail: "Your Mac sleeps as usual", isOn: false)
        }
        let symbol = "cup.and.saucer.fill"
        guard let session else {
            return Mode(symbol: symbol, title: "Awake",
                        detail: LidSleep.isOurs ? "Sleep couldn’t be restored. Click the icon to retry"
                            : "Sleep was disabled outside LidAwake", isOn: true)
        }
        if let pausedUntil {
            return Mode(symbol: "pause.fill", title: "Paused Until \(Self.time(pausedUntil))",
                        detail: LidSleep.isDisabled ? "Still awake, but macOS can update"
                            : "macOS can update, and your Mac may sleep",
                        isOn: true, deadline: session.deadline)
        }
        let until = session.deadline.map { "Until \(Self.time($0))" } ?? "Indefinitely"
        return Mode(symbol: symbol, title: "Awake \(until)",
                    detail: LidSleep.isDisabled ? "Even with the lid closed" : "While the lid is open",
                    isOn: true, deadline: session.deadline)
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

    /// The second global shortcut. Pressing it again never turns LidAwake off.
    private func turnOnWithScreenOff() {
        guard !busy else { return } // The password dialog is still open.
        guard !Settings.shared.options.isEmpty else { return showSettings() }
        if session == nil { turnOn(forMinutes: Settings.shared.shortcutMinutes) }
        if session != nil { turnOffScreen(after: 1) }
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
        menu.addItem(withTitle: "Turn Off Screen", action: #selector(screenOffChosen), keyEquivalent: "s").target = self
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

    @objc private func screenOffChosen() {
        turnOffScreen(after: 1) // Releasing the key or mouse button would wake it again.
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
