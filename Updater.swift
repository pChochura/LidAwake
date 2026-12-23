import CryptoKit
import Foundation

/// Finds releases on GitHub and replaces this app with a newer one.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum Schedule: String, Codable, CaseIterable {
        case never, daily, weekly, monthly

        var title: String {
            switch self {
            case .never: "Never"
            case .daily: "Every Day"
            case .weekly: "Every Week"
            case .monthly: "Every Month"
            }
        }

        var interval: TimeInterval? {
            switch self {
            case .never: nil
            case .daily: 86400
            case .weekly: 7 * 86400
            case .monthly: 30 * 86400
            }
        }
    }

    struct Release {
        let version: String
        let zip: URL
        let sha256: String
    }

    enum Status: Equatable {
        case idle, checking, current, installing
        case failed(String)
    }

    @Published private(set) var status = Status.idle
    @Published private(set) var available: Release?
    /// Called once the new version is in place, to quit and open it.
    var relaunch: () -> Void = {}

    nonisolated static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    nonisolated private static let feed = URL(string: "https://api.github.com/repos/pChochura/LidAwake/releases/latest")!

    private var isWorking: Bool { status == .checking || status == .installing }
    /// After a failure, such as being offline, the schedule waits an hour instead of a whole period.
    private var retryAfter = Date.distantPast
    private var lastCheck: Date {
        get { UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// Called every few seconds. Checks when due, and installs once `canInstall` allows it.
    func runSchedule(canInstall: Bool) {
        guard let interval = Settings.shared.updateSchedule.interval, !isWorking, Date() > retryAfter else { return }
        if available != nil {
            if canInstall { install() }
        } else if Date() >= lastCheck.addingTimeInterval(interval) {
            check()
        }
    }

    func check() {
        guard !isWorking else { return }
        status = .checking
        Task {
            do {
                let latest = try await Self.latestRelease()
                available = latest.version.compare(Self.version, options: .numeric) == .orderedDescending ? latest : nil
                lastCheck = Date()
                status = available == nil ? .current : .idle
            } catch { fail(error) }
        }
    }

    func install() {
        guard !isWorking, let available else { return }
        status = .installing
        Task {
            do {
                try await Self.replaceApp(with: available)
                relaunch()
            } catch { fail(error) }
        }
    }

    private func fail(_ error: Error) {
        NSLog("LidAwake: update failed: %@", error.localizedDescription)
        retryAfter = Date(timeIntervalSinceNow: 3600)
        status = .failed(error.localizedDescription)
    }

    // MARK: Work off the main thread

    nonisolated private static func latestRelease() async throws -> Release {
        struct Response: Decodable {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
                let digest: String?
            }
            let tag_name: String
            let assets: [Asset]
        }
        let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response)
        let latest = try JSONDecoder().decode(Response.self, from: data)
        guard let asset = latest.assets.first(where: { $0.name == "LidAwake.zip" }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw Failure("The latest release has no download that can be verified.")
        }
        return Release(version: String(latest.tag_name.drop { $0 == "v" }), zip: asset.browser_download_url,
                       sha256: String(digest.dropFirst("sha256:".count)))
    }

    /// Nothing is replaced until the download has passed every check.
    nonisolated private static func replaceApp(with release: Release) async throws {
        let app = Bundle.main.bundleURL
        let files = FileManager.default
        guard files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw Failure("LidAwake can’t replace itself here. Move it to the Applications folder and open it again.")
        }
        let (zip, response) = try await URLSession.shared.download(from: release.zip)
        defer { try? files.removeItem(at: zip) }
        try requireSuccess(response)
        let digest = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256 else { throw Failure("The downloaded update is damaged.") }

        // On the same volume as the app, so that replacing it is a single step.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? files.removeItem(at: folder) }
        try run("/usr/bin/ditto", "-x", "-k", zip.path, folder.path)
        let new = folder.appendingPathComponent("LidAwake.app")
        try run("/usr/bin/codesign", "--verify", "--strict", new.path)
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info?["CFBundleShortVersionString"] as? String == release.version else {
            throw Failure("The download isn’t LidAwake \(release.version).")
        }
        _ = try files.replaceItemAt(app, withItemAt: new)
    }

    nonisolated private static func requireSuccess(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw Failure("GitHub answered with error \(http.statusCode). Try again later.")
        }
    }

    nonisolated private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("The downloaded update can’t be opened.") }
    }
}
