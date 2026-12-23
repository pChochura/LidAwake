import Carbon.HIToolbox
import SwiftUI

/// What a keep-awake session does.
struct Options: Codable, Equatable {
    var lid = false
    var idle = true
    var display = false
    var disk = false
    var system = false

    /// Flags for `caffeinate`; empty means it isn't run at all.
    var caffeinateFlags: String {
        [(idle, "i"), (display, "d"), (disk, "m"), (system, "s")].filter(\.0).map(\.1).joined()
    }

    var isEmpty: Bool { !lid && caffeinateFlags.isEmpty }
}

struct Shortcut: Codable, Equatable {
    var keyCode = UInt32(kVK_ANSI_L)
    var carbonModifiers = UInt32(controlKey | optionKey | cmdKey)
    var title = "⌃⌥⌘L"
}

extension Shortcut {
    /// Nil without at least two modifiers, so that keys like ⌘C can't be taken from every app.
    init?(_ event: NSEvent) {
        let modifiers = [(NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
                         (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
            .filter { event.modifierFlags.contains($0.0) }
        guard modifiers.count >= 2, let key = Self.keyName(event) else { return nil }
        self.init(keyCode: UInt32(event.keyCode),
                  carbonModifiers: UInt32(modifiers.reduce(0) { $0 | $1.1 }),
                  title: modifiers.map(\.2).joined() + key)
    }

    private static func keyName(_ event: NSEvent) -> String? {
        let named = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
                     kVK_ANSI_KeypadEnter: "⌤", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑",
                     kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]
        if let name = named[Int(event.keyCode)] { return name }
        if let key = event.specialKey?.rawValue, (NSF1FunctionKey...NSF35FunctionKey).contains(key) {
            return "F\(key - NSF1FunctionKey + 1)"
        }
        guard let character = event.characters(byApplyingModifiers: [])?.unicodeScalars.first,
              character.value > 32, !(0xF700...0xF8FF).contains(character.value) else { return nil }
        return String(character).uppercased()
    }
}

/// A shortcut that works in any app, with its keys and whether it is on.
@MainActor
final class GlobalShortcut: ObservableObject {
    @Published var isEnabled: Bool { didSet { Settings.save(isEnabled, enabledName) } }
    @Published var keys: Shortcut { didSet { Settings.save(keys, name) } }
    /// macOS didn't accept the keys because something else uses them.
    @Published var isRefused = false
    private let name: String
    private let enabledName: String

    init(name: String, enabledName: String, standard: Shortcut) {
        self.name = name
        self.enabledName = enabledName
        isEnabled = Settings.load(enabledName) ?? true
        keys = Settings.load(name) ?? standard
    }
}

@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    @Published var options: Options { didSet { save(options, "options") } }
    /// Durations in minutes, sorted, unique and positive.
    @Published private(set) var presets: [Int] { didSet { save(presets, "presets") } }

    @Published var bannersEnabled: Bool { didSet { save(bannersEnabled, "bannersEnabled") } }
    @Published var pausesForUpdates: Bool { didSet { save(pausesForUpdates, "pausesForUpdates") } }
    @Published var turnsOffScreen: Bool { didSet { save(turnsOffScreen, "turnsOffScreen") } }
    @Published var updateSchedule: Updater.Schedule { didSet { save(updateSchedule, "updateSchedule") } }

    /// Turns LidAwake on or off.
    let toggleShortcut = GlobalShortcut(name: "shortcut", enabledName: "hotKeyEnabled", standard: Shortcut())
    /// Turns LidAwake on and the screen off.
    let screenShortcut = GlobalShortcut(name: "screenShortcut", enabledName: "screenShortcutEnabled",
                                        standard: Shortcut(carbonModifiers: UInt32(optionKey | cmdKey), title: "⌥⌘L"))
    /// How long the shortcuts turn LidAwake on for. Nil means indefinitely.
    @Published var shortcutMinutes: Int? { didSet { save(shortcutMinutes, "shortcutMinutes") } }
    /// The shortcut whose keys are being changed. All are off meanwhile, so pressing one doesn't trigger it.
    @Published private(set) var recording: GlobalShortcut?
    private var keyMonitor: Any?

    private init() {
        shortcutMinutes = Self.load("shortcutMinutes")
        bannersEnabled = Self.load("bannersEnabled") ?? true
        pausesForUpdates = Self.load("pausesForUpdates") ?? false
        turnsOffScreen = Self.load("turnsOffScreen") ?? false
        updateSchedule = Self.load("updateSchedule") ?? .never
        // Version 1.0 always used the lid option, so keep it on for people who approved it there.
        options = Self.load("options") ?? Options(lid: LidSleep.hasPermission)
        presets = Self.load("presets") ?? [15, 30, 60, 120, 240, 480]
    }

    func canAdd(_ minutes: Int) -> Bool { minutes > 0 && !presets.contains(minutes) }
    func add(_ minutes: Int) { if canAdd(minutes) { presets = (presets + [minutes]).sorted() } }
    func remove(_ minutes: Int) { presets.removeAll { $0 == minutes } }

    /// Takes the next valid key combination for the shortcut. Esc cancels.
    func startRecording(_ shortcut: GlobalShortcut) {
        stopRecording()
        recording = shortcut
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if let new = Shortcut(event) {
                shortcut.keys = new
                stopRecording()
            } else if event.keyCode == kVK_Escape {
                stopRecording()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = nil
    }

    fileprivate static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save(_ value: some Encodable, _ key: String) { Self.save(value, key) }

    fileprivate static func save(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// 90 → "1 Hour, 30 Minutes"
    static func title(_ minutes: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.calendar?.locale = Locale(identifier: "en_US")
        formatter.unitsStyle = .full
        formatter.allowedUnits = [.hour, .minute]
        return (formatter.string(from: TimeInterval(minutes * 60)) ?? "\(minutes) minutes").capitalized
    }
}
