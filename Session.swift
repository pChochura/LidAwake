import Foundation

/// A period the user asked to stay awake for. Saved so that it can continue after a restart.
struct Session: Codable {
    var started = Date()
    /// Nil means indefinitely.
    var deadline: Date?
    var boot = Session.currentBoot

    var isExpired: Bool { deadline.map { $0 <= Date() } ?? false }

    /// The hours in which macOS installs updates scheduled for "tonight".
    static let updateHours = (start: 2, end: 4)

    /// When the overnight update window ends, if it is open. Sessions started inside it don't pause.
    func pausedUntil(now: Date = Date()) -> Date? {
        let hour = { Calendar.current.date(bySettingHour: $0, minute: 0, second: 0, of: now) }
        guard let start = hour(Self.updateHours.start), let end = hour(Self.updateHours.end),
              start <= now, now < end, started < start else { return nil }
        return end
    }

    /// Changes with every restart of the Mac.
    static let currentBoot: String = {
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: size + 1)
        sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0)
        return String(cString: buffer)
    }()

    static var saved: Session? {
        get { UserDefaults.standard.data(forKey: "session").flatMap { try? JSONDecoder().decode(Session.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "session") }
    }
}

/// A shell script that waits on `/bin/cat`, which ends when we close the pipe, quit or crash.
/// Whatever the script holds or restores is therefore undone in every case.
final class Helper {
    private let shell = Process()
    private let pipe = Pipe()

    var isRunning: Bool { shell.isRunning }

    init(_ script: String) throws {
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script]
        shell.standardInput = pipe
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        try shell.run()
    }

    static func caffeinate(_ flags: String) throws -> Helper {
        try Helper("exec /usr/bin/caffeinate -\(flags) /bin/cat")
    }

    static func restoringLidSleep() throws -> Helper {
        try Helper("""
            trap '' HUP INT TERM
            /bin/cat
            /usr/bin/sudo -k -n /usr/bin/pmset -a disablesleep 0
            """)
    }

    /// Waits for the script to finish, but not forever: this also runs while the Mac shuts down.
    func release() {
        try? pipe.fileHandleForWriting.close()
        let limit = Date(timeIntervalSinceNow: 3)
        while shell.isRunning, Date() < limit { usleep(10_000) }
    }
}
