import SwiftUI

private enum Pane: CaseIterable {
    case lid, caffeinate, screen, durations, shortcut, banners, updates, appUpdates

    var title: String {
        switch self {
        case .lid: "Lid"
        case .caffeinate: "Caffeinate"
        case .screen: "Screen"
        case .durations: "Durations"
        case .shortcut: "Keyboard Shortcuts"
        case .banners: "Banners"
        case .updates: "macOS Updates"
        case .appUpdates: "App Updates"
        }
    }

    var summary: String {
        switch self {
        case .lid: "What happens when you close your Mac."
        case .caffeinate: "What stays awake while LidAwake is on."
        case .screen: "Go dark while your Mac keeps working."
        case .durations: "The times offered in the menu."
        case .shortcut: "Control LidAwake from any app."
        case .banners: "Short messages at the top of the screen."
        case .updates: "What happens when an update is scheduled overnight."
        case .appUpdates: "Keep LidAwake itself up to date."
        }
    }

    var symbol: String {
        switch self {
        case .lid: "laptopcomputer"
        case .caffeinate: "cup.and.saucer.fill"
        case .screen: "display"
        case .durations: "timer"
        case .shortcut: "keyboard"
        case .banners: "bell.fill"
        case .updates: "arrow.triangle.2.circlepath"
        case .appUpdates: "arrow.down.circle"
        }
    }

    var color: Color {
        switch self {
        case .lid: .indigo
        case .caffeinate: .orange
        case .screen: .pink
        case .durations: .blue
        case .shortcut: .gray
        case .banners: .red
        case .updates: .green
        case .appUpdates: .teal
        }
    }
}

private struct PaneIcon: View {
    let pane: Pane
    let size: CGFloat

    var body: some View {
        Image(systemName: pane.symbol)
            .resizable().scaledToFit()
            .fontWeight(.medium)
            .foregroundStyle(.white)
            .padding(size * 0.22)
            .frame(width: size, height: size)
            .background(pane.color.gradient, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

/// A sidebar next to one scrolling page that holds every section.
struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection = Pane.lid
    @State private var paneTops: [Pane: CGFloat] = [:]
    /// Scrolling caused by a sidebar click must not move the selection away from what was clicked.
    @State private var ignoreScrollUntil = Date.distantPast

    var body: some View {
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                List(Pane.allCases, id: \.self, selection: sidebarSelection(proxy)) { pane in
                    Label { Text(pane.title) } icon: { PaneIcon(pane: pane, size: 20) }
                        .padding(.vertical, 3)
                }
                .listStyle(.sidebar)
                .frame(width: 200)
                Divider()
                GeometryReader { viewport in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Pane.allCases, id: \.self) { pane in
                                PaneSection(pane: pane)
                                    .padding(.top, 24) // Inside the id, so it stays above the header when scrolled to.
                                    .id(pane.title) // Not the pane itself: the sidebar rows already use that.
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("page")).minY }
                                        action: { paneTops[pane] = $0 }
                            }
                        }
                        .padding([.horizontal, .bottom], 24)
                        .coordinateSpace(.named("page"))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("scroll")) }
                            action: { followScroll(page: $0, viewport: viewport.size.height) }
                    }
                    .coordinateSpace(.named("scroll"))
                }
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            Settings.shared.stopRecording()
        }
    }

    private func sidebarSelection(_ proxy: ScrollViewProxy) -> Binding<Pane?> {
        Binding { selection } set: { pane in
            guard let pane else { return }
            selection = pane
            ignoreScrollUntil = Date(timeIntervalSinceNow: 0.6)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { proxy.scrollTo(pane.title, anchor: .top) }
        }
    }

    /// Selects the section at a line that moves from the top of the view to the bottom as the page
    /// scrolls, so the last sections get selected even though they can't reach the top.
    private func followScroll(page: CGRect, viewport: CGFloat) {
        let range = page.height - viewport
        guard range > 0, Date() > ignoreScrollUntil else { return }
        let offset = min(max(-page.minY, 0), range)
        let line = offset + viewport * offset / range
        selection = Pane.allCases.last { (paneTops[$0] ?? .infinity) <= line } ?? .lid
    }
}

private struct PaneSection: View {
    let pane: Pane
    @ObservedObject private var settings = Settings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PaneIcon(pane: pane, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pane.title).font(.title2.bold())
                    Text(pane.summary).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            switch pane {
            case .lid: lid
            case .caffeinate: caffeinate
            case .screen: screen
            case .durations: DurationsCard()
            case .shortcut: shortcut
            case .banners: banners
            case .updates: updates
            case .appUpdates: AppUpdatesCard()
            }
        }
    }

    private var lid: some View {
        Card {
            SwitchRow("Stay awake with the lid closed",
                      "While LidAwake is on, your Mac won’t sleep at all, even with the lid closed. Uses pmset disablesleep.",
                      isOn: $settings.options.lid)
            Divider()
            Label {
                Text("""
                    This needs administrator permission. macOS asks for your password the first time LidAwake \
                    uses it, then LidAwake can change this one setting without asking again. Turning the option \
                    off removes that permission.
                    """)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "lock.shield") }
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var caffeinate: some View {
        Card {
            SwitchRow("Prevent sleep when idle", "caffeinate -i", isOn: $settings.options.idle)
            Divider()
            SwitchRow("Keep the display on", "caffeinate -d", isOn: $settings.options.display)
            Divider()
            SwitchRow("Keep disks from sleeping", "caffeinate -m", isOn: $settings.options.disk)
            Divider()
            SwitchRow("Prevent system sleep on power adapter", "caffeinate -s", isOn: $settings.options.system)
        }
        if settings.options.isEmpty {
            Note("Turn on at least one lid or caffeinate option to use LidAwake.", warning: true)
        } else {
            Note("Lid and caffeinate changes also apply to a session that is already on.")
        }
    }

    private var banners: some View {
        Card {
            SwitchRow("Show a banner when the mode changes",
                      "Appears when LidAwake turns on or off, changes duration or runs out of time.",
                      isOn: $settings.bannersEnabled)
        }
    }

    @ViewBuilder private var screen: some View {
        Card {
            SwitchRow("Turn off the screen when LidAwake turns on",
                      "Waits 3 seconds. Works from the menu and the keyboard shortcut.",
                      isOn: $settings.turnsOffScreen)
        }
        Note("""
            You can also choose Turn Off Screen in the menu at any time. “Keep the display on” is suspended \
            until you use the mouse or keyboard again. Whether your Mac also locks depends on \
            System Settings → Lock Screen.
            """)
    }

    @ViewBuilder private var updates: some View {
        Card {
            SwitchRow("Pause overnight for macOS updates",
                      """
                      Stops caffeinate from 2 to 4 AM, because it may delay updates scheduled for tonight. \
                      Your Mac may sleep during that time unless the lid option is on.
                      """,
                      isOn: $settings.pausesForUpdates)
        }
        Note("""
            Sessions started after 2 AM don’t pause. If your Mac restarts during a session, LidAwake \
            continues it the next time it opens, unless its time has run out.
            """)
    }

    /// The presets, plus the current choice in case its preset has been removed.
    private var shortcutChoices: [Int] {
        Set(settings.presets + [settings.shortcutMinutes].compactMap { $0 }).sorted()
    }

    @ViewBuilder private var shortcut: some View {
        ShortcutCard("Turn LidAwake on or off", "Turns it off if it is already on.", shortcut: settings.toggleShortcut)
        ShortcutCard("Turn LidAwake on and the screen off", "If LidAwake is already on, only turns off the screen.",
                     shortcut: settings.screenShortcut)
        Card {
            HStack {
                Text("Turn on for")
                Spacer()
                Picker("Turn on for", selection: $settings.shortcutMinutes) {
                    Text("Indefinitely").tag(Int?.none)
                    Divider()
                    ForEach(shortcutChoices, id: \.self) { Text(Settings.title($0)).tag(Int?.some($0)) }
                }
                .labelsHidden().fixedSize()
            }
        }
        Note("Click a shortcut to change it. Use at least two of ⌃ ⌥ ⇧ ⌘ with a key, or press Esc to cancel.")
    }
}

private struct ShortcutCard: View {
    let title: String
    let detail: String
    @ObservedObject var shortcut: GlobalShortcut
    @ObservedObject private var settings = Settings.shared

    init(_ title: String, _ detail: String, shortcut: GlobalShortcut) {
        self.title = title
        self.detail = detail
        self.shortcut = shortcut
    }

    private var isRecording: Bool { settings.recording === shortcut }

    var body: some View {
        Card {
            SwitchRow(title, detail, isOn: $shortcut.isEnabled)
            Divider()
            HStack {
                Text("Shortcut")
                Spacer()
                Button(isRecording ? "Press keys…" : shortcut.keys.title) {
                    if isRecording { settings.stopRecording() } else { settings.startRecording(shortcut) }
                }
                .accessibilityLabel("Shortcut, \(shortcut.keys.title)")
                .accessibilityHint("Records a new shortcut")
            }
            .disabled(!shortcut.isEnabled)
        }
        if shortcut.isRefused {
            Note("These keys are already in use. Choose different ones.", warning: true)
        }
    }
}

private struct DurationsCard: View {
    @ObservedObject private var settings = Settings.shared
    @State private var hours = ""
    @State private var minutes = ""

    /// Nil unless both fields hold sensible numbers. Empty counts as zero.
    private var newPreset: Int? {
        guard let h = hours.isEmpty ? 0 : Int(hours), let m = minutes.isEmpty ? 0 : Int(minutes),
              (0...999).contains(h), (0...999).contains(m), settings.canAdd(h * 60 + m) else { return nil }
        return h * 60 + m
    }

    var body: some View {
        Card {
            ForEach(settings.presets, id: \.self) { preset in
                HStack {
                    Text(Settings.title(preset))
                    Spacer()
                    Button { settings.remove(preset) } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(Settings.title(preset))")
                }
                Divider()
            }
            HStack {
                field("Hours", $hours)
                Text("h")
                field("Minutes", $minutes)
                Text("min")
                Spacer()
                Button("Add", action: add).disabled(newPreset == nil)
            }
        }
        Note("“Indefinitely” is always available.")
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text("0"))
            .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            .frame(width: 52).onSubmit(add)
    }

    private func add() {
        guard let newPreset else { return }
        settings.add(newPreset)
        hours = ""
        minutes = ""
    }
}

private struct AppUpdatesCard: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var updater = Updater.shared

    private var detail: String {
        switch updater.status {
        case .checking: "Checking for updates…"
        case .installing: "Installing. LidAwake will reopen by itself."
        case .failed(let reason): reason
        case .current: "This is the latest version."
        case .idle: updater.available.map { "Version \($0.version) is available." } ?? "Updates come from GitHub."
        }
    }

    private var isWorking: Bool { updater.status == .checking || updater.status == .installing }
    private var hasFailed: Bool { if case .failed = updater.status { true } else { false } }

    var body: some View {
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("LidAwake \(Updater.version)")
                    Text(detail).font(.callout).foregroundStyle(hasFailed ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                if let release = updater.available {
                    Button("Update to \(release.version)", action: updater.install).disabled(isWorking)
                } else {
                    Button("Check Now", action: updater.check).disabled(isWorking)
                }
            }
            Divider()
            HStack {
                Text("Update automatically")
                Spacer()
                Picker("Update automatically", selection: $settings.updateSchedule) {
                    ForEach(Updater.Schedule.allCases, id: \.self) { Text($0.title) }
                }
                .labelsHidden().fixedSize()
            }
        }
        Note("""
            Automatic updates install only while LidAwake is off. If you update during a session, \
            it continues in the new version.
            """)
    }
}

// MARK: Building blocks

private struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
    }
}

private struct SwitchRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    init(_ title: String, _ detail: String, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }
}

private struct Note: View {
    let text: String
    let warning: Bool

    init(_ text: String, warning: Bool = false) {
        self.text = text
        self.warning = warning
    }

    var body: some View {
        Text(text).font(.callout).foregroundStyle(warning ? .red : .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
    }
}
