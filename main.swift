import AppKit
import IOKit
import ServiceManagement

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

    /// Asks for an administrator password only if the sudo rule isn't installed yet.
    static func setDisabled(_ disabled: Bool) throws {
        if runPmset(disabled) { return }
        try installSudoRule()
        guard runPmset(disabled) else { throw Failure("macOS refused to change the lid sleep setting.") }
    }

    /// `-k` ignores cached sudo credentials, so success proves the permanent rule works
    /// and sleep can be restored later without a password.
    private static func runPmset(_ disabled: Bool) -> Bool {
        let sudo = Process()
        sudo.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        sudo.arguments = ["-k", "-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]
        sudo.standardOutput = FileHandle.nullDevice
        sudo.standardError = FileHandle.nullDevice
        guard (try? sudo.run()) != nil else { return false }
        sudo.waitUntilExit()
        return sudo.terminationStatus == 0
    }

    /// Lets this user run exactly two commands as root without a password.
    private static func installSudoRule() throws {
        let uid = getuid()
        let rule = "#\(uid) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        let shell = "set -e; t=$(/usr/bin/mktemp); /bin/echo '\(rule)' > $t; /usr/sbin/visudo -cf $t; "
            + "/usr/bin/install -m 0440 -o root -g wheel $t /etc/sudoers.d/lidawake-\(uid); /bin/rm $t"
        let prompt = "LidAwake needs permission to change the lid sleep setting. You will only be asked once."
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(shell)\" with prompt \"\(prompt)\" with administrator privileges")?
            .executeAndReturnError(&error)
        guard let error else { return }
        if error[NSAppleScript.errorNumber] as? Int == userCanceledErr { throw CancellationError() }
        throw Failure(error[NSAppleScript.errorMessage] as? String ?? "Could not get administrator permission.")
    }
}

/// Runs caffeinate and guarantees lid sleep comes back, even if this app crashes:
/// the shell waits on a pipe that closes when we close it or die, then restores the setting.
final class Guard {
    private let shell = Process()
    private let pipe = Pipe()

    init() throws {
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", """
            trap '' HUP INT TERM
            /usr/bin/caffeinate /bin/cat
            /usr/bin/sudo -k -n /usr/bin/pmset -a disablesleep 0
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

@MainActor
final class App: NSObject, NSApplicationDelegate {
    static let shared = App() // NSApplication holds its delegate weakly.

    private let presets: [(String, TimeInterval?)] = [
        ("15 Minutes", 900), ("30 Minutes", 1800), ("1 Hour", 3600), ("2 Hours", 7200),
        ("4 Hours", 14400), ("8 Hours", 28800), ("Indefinitely", nil),
    ]
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var session: Guard?
    private var deadline: Date?
    /// The password dialog spins the run loop; this keeps ticks and clicks out meanwhile.
    private var busy = false

    func applicationDidFinishLaunching(_: Notification) {
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        render()
    }

    func applicationWillTerminate(_: Notification) {
        if session != nil { turnOff() }
    }

    // MARK: State

    private func turnOn(for duration: TimeInterval?) {
        perform {
            let guardian = try session ?? Guard()
            do { try LidSleep.setDisabled(true) } catch {
                guardian.release()
                session = nil
                deadline = nil
                throw error
            }
            session = guardian
            deadline = duration.map { Date(timeIntervalSinceNow: $0) }
        }
    }

    @objc private func turnOff() {
        perform {
            deadline = nil
            session?.release()
            session = nil
            if LidSleep.isDisabled { try LidSleep.setDisabled(false) }
        }
    }

    private func tick() {
        guard !busy else { return }
        if let deadline, deadline <= Date() {
            turnOff()
        } else if session != nil, !LidSleep.isDisabled {
            turnOff() // Something else re-enabled sleep, so drop caffeinate as well.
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
        guard LidSleep.isDisabled else { return "Off: Mac sleeps normally" }
        guard session != nil else { return "On: enabled outside LidAwake" }
        guard let deadline else { return "On: indefinitely" }
        let minutes = max(1, Int((deadline.timeIntervalSinceNow / 60).rounded(.up)))
        let left = minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
        return "On: until \(deadline.formatted(date: .omitted, time: .shortened)) (\(left) left)"
    }

    private func render() {
        let symbol = LidSleep.isDisabled ? "cup.and.saucer.fill" : "moon.zzz"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "LidAwake, \(status)")
        item.button?.toolTip = "LidAwake\n\(status)"
    }

    @objc private func clicked() {
        guard !busy else { return }
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if LidSleep.isDisabled && !secondary { turnOff() } else { showMenu() }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: status, action: nil, keyEquivalent: "")
        if LidSleep.isDisabled {
            menu.addItem(withTitle: "Turn Off", action: #selector(turnOff), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Keep Awake For"))
        for (index, preset) in presets.enumerated() {
            let entry = menu.addItem(withTitle: preset.0, action: #selector(presetChosen), keyEquivalent: "")
            entry.target = self
            entry.tag = index
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit LidAwake", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        // Attach only while open, so the next left click reaches `clicked` instead.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc private func presetChosen(_ sender: NSMenuItem) {
        turnOn(for: presets[sender.tag].1)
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
