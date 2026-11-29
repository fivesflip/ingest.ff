import SwiftUI
import AppKit

/// Self-update from GitHub Releases: looks up the latest release, and on request downloads its .zip,
/// swaps the app bundle in place and relaunches. The only network access of the app.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    static let repo = "fivesflip/ingest.ff"
    static let autoKey = "update.auto"
    private static let lastCheckKey = "update.lastCheck"

    enum State: Equatable { case idle, checking, upToDate, available, downloading, installing, failed(String) }

    @Published private(set) var state: State = .idle
    @Published private(set) var latest: String?     // e.g. "0.7.0"
    @Published private(set) var notes = ""
    private var assetURL: URL?

    /// Version of the running app ("0.6"); "dev" when run outside an app bundle.
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    /// Only a real, installed app bundle can update itself.
    var canUpdate: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }
    var updateAvailable: Bool { state == .available || state == .downloading || state == .installing }

    private init() {}

    /// Checks once at launch (unless turned off in Settings) and asks then – never while the app is running.
    func start() {
        guard canUpdate else { return }
        if CommandLine.arguments.contains("--update-now") { checkAndInstall(); return }
        let auto = UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true
        guard auto else { return }
        check(askWhenFound: true)
    }

    /// Launch prompt: install now (and relaunch) or later.
    private func ask() {
        guard let v = latest else { return }
        let a = NSAlert()
        a.messageText = "ingest.ff \(v) is available"
        a.informativeText = (notes.isEmpty ? "" : notes + "\n\n") + "You have \(Self.current). The app restarts after installing."
        a.addButton(withTitle: "Install and Restart")
        a.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { install() }
    }

    /// `--update-now`: check and install without asking (used for testing the update path).
    func checkAndInstall() {
        check()
        Task {
            while state == .checking { try? await Task.sleep(nanoseconds: 200_000_000) }
            if state == .available { install() } else { print("update: \(state)") }
        }
    }

    func check(askWhenFound: Bool = false) {
        guard state != .checking, state != .downloading, state != .installing else { return }
        state = .checking
        Task {
            do {
                var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                req.setValue("ingest.ff-updater", forHTTPHeaderField: "User-Agent")
                req.timeoutInterval = 20
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let r = try JSONDecoder().decode(Release.self, from: data)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                let version = r.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                latest = version
                notes = r.body ?? ""
                assetURL = r.assets.first { $0.name.lowercased().hasSuffix(".zip") }.flatMap { URL(string: $0.browser_download_url) }
                state = Self.isNewer(version, than: Self.current) && assetURL != nil ? .available : .upToDate
                if askWhenFound, state == .available { ask() }
            } catch {
                state = .failed("Couldn't check for updates (\(error.localizedDescription)).")
            }
        }
    }

    /// "0.10.0" > "0.9" – numeric, component by component.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Downloads the release zip, checks it is ingest.ff, replaces the running app and relaunches.
    func install() {
        guard canUpdate, let url = assetURL, state == .available else { return }
        guard ["github.com", "objects.githubusercontent.com"].contains(where: { url.host?.hasSuffix($0) == true }) else {
            state = .failed("Unexpected download address.")
            return
        }
        state = .downloading
        Task {
            do {
                let (tmpZip, _) = try await URLSession.shared.download(from: url)
                state = .installing
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("ingest.ff-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = work.appendingPathComponent("update.zip")
                try FileManager.default.moveItem(at: tmpZip, to: zip)
                try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
                guard let newApp = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
                        .first(where: { $0.pathExtension == "app" }),
                      Bundle(url: newApp)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try? Self.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])
                relaunch(replacing: Bundle.main.bundleURL, with: newApp)
            } catch {
                state = .failed("Update failed: \(error.localizedDescription)")
            }
        }
    }

    /// A small shell script waits for this process to quit, swaps the bundle and opens the new app.
    private func relaunch(replacing old: URL, with new: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
        rm -rf "$OLD.previous"
        mv "$OLD" "$OLD.previous" && mv "$NEW" "$OLD" && rm -rf "$OLD.previous"
        open "$OLD"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        p.environment = ["OLD": old.path, "NEW": new.path, "PATH": "/usr/bin:/bin"]
        do { try p.run() } catch { state = .failed("Update failed: \(error.localizedDescription)"); return }
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
    }

    private struct Release: Decodable {
        let tag_name: String
        let body: String?
        let assets: [Asset]
        struct Asset: Decodable { let name: String; let browser_download_url: String }
    }
}

/// Small pill in the header when a newer version is out.
struct UpdatePill: View {
    @ObservedObject private var u = Updater.shared

    var body: some View {
        if u.updateAvailable, let v = u.latest {
            Button { u.install() } label: {
                HStack(spacing: 6) {
                    if u.state == .available {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Update to \(v)")
                    } else {
                        ProgressView().controlSize(.mini)
                        Text(u.state == .downloading ? "Downloading …" : "Installing …")
                    }
                }
            }
            .buttonStyle(KeyButtonStyle(kind: .accent, compact: true))
            .disabled(u.state != .available)
            .help(u.notes.isEmpty ? "Download, install and relaunch" : u.notes)
        }
    }
}

/// Settings section for updates.
struct UpdateSettings: View {
    @ObservedObject private var u = Updater.shared
    @AppStorage(Updater.autoKey) private var auto = true

    var body: some View {
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: $auto)
            LabeledContent("Version \(Updater.current)") {
                HStack {
                    Text(status).foregroundStyle(.secondary)
                    if u.state == .available {
                        Button("Install \(u.latest ?? "")") { u.install() }
                    } else {
                        Button("Check now") { u.check() }.disabled(u.state == .checking || !u.canUpdate)
                    }
                }
            }
        }
    }

    private var status: String {
        if !u.canUpdate { return "dev build" }
        switch u.state {
        case .idle: return ""
        case .checking: return "checking …"
        case .upToDate: return "up to date"
        case .available: return "\(u.latest ?? "") available"
        case .downloading: return "downloading …"
        case .installing: return "installing …"
        case .failed(let m): return m
        }
    }
}
