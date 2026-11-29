import SwiftUI
import AppKit
import UserNotifications

struct Destination: Identifiable, Hashable {
    let id: String
    let name: String
    let root: URL
}

@MainActor
final class AppState: ObservableObject {
    enum Phase { case idle, scanning, ready, copying, done, clearing, cleared }

    @Published var card: URL?
    @Published var phase: Phase = .idle
    @Published var groups: [IngestGroup] = []
    @Published var destinations: [Destination] = []
    @Published var destID = "mac"
    @Published var progress = 0.0
    @Published var progressText = ""
    @Published var indexStatus = "Loading library …"
    @Published var indexing = false
    @Published var message: String?
    @Published var clearCount = 0
    /// Place/topic for all new groups – can be set before a card is inserted.
    /// Changing it applies the value to every group that still carries the old default.
    @Published var defaultPlace: String {
        didSet { UserDefaults.standard.set(defaultPlace, forKey: "ingest.place"); propagate(\.place, oldValue, defaultPlace) }
    }
    @Published var defaultTopic: String {
        didSet { UserDefaults.standard.set(defaultTopic, forKey: "ingest.topic"); propagate(\.topic, oldValue, defaultTopic) }
    }
    /// Proxies currently being rendered from the copies.
    @Published var proxyTotal = 0
    @Published var proxyDone = 0
    @Published var proxyFailed = 0
    @Published var proxyProgress = 0.0
    var proxyPending: Int { proxyTotal - proxyDone - proxyFailed }

    static let renderKey = "ingest.renderProxies"
    private let renderQueue = DispatchQueue(label: "ingest.proxies", qos: .utility)
    private var renderFlag = CancelFlag()

    var openMain: (() -> Void)?

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private var indexes: [String: [String: String]] = [:]
    private var safeOnCard: [URL] = []
    private var flag = CancelFlag()
    private var activity: NSObjectProtocol?
    private var reindexPending = false

    init(mock: Bool = false) {
        defaultPlace = UserDefaults.standard.string(forKey: "ingest.place") ?? ""
        defaultTopic = UserDefaults.standard.string(forKey: "ingest.topic") ?? ""
        if mock { return }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.volumesChanged(reindex: true) }
            }
        }
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
        indexes = LibraryIndex.loadAll()
        updateIndexStatus()
        volumesChanged(reindex: true)
    }

    // MARK: Volumes

    private var homeRoots: [URL] { ["Movies", "Pictures", "Documents"].map { home.appendingPathComponent($0) } }

    private func mountedVolumes() -> [URL] {
        // Network drives (NAS) are left out for now – neither destination nor library check.
        let keys: Set<URLResourceKey> = [.volumeIsRootFileSystemKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [])
            .filter {
                let v = try? $0.resourceValues(forKeys: keys)
                return v?.volumeIsRootFileSystem != true && v?.volumeIsLocal != false
            }
    }

    func volumesChanged(reindex: Bool) {
        let vols = mountedVolumes()
        let cards = vols.filter(CardScanner.isCard)
        let others = vols.filter { !CardScanner.isCard($0) }

        destinations = [Destination(id: "mac", name: "Mac", root: home.appendingPathComponent("Movies/Footage/00_Inbox"))]
            + others.map { Destination(id: $0.path, name: $0.lastPathComponent, root: $0.appendingPathComponent("Footage/00_Inbox")) }
        if !destinations.contains(where: { $0.id == destID }) { destID = "mac" }

        if let c = card, !cards.contains(c) {
            if phase == .copying { flag.cancelled = true; message = "Card was removed while copying." }
            card = nil; groups = []; phase = .idle
        }
        if card == nil, !CCState.armedNow, let c = cards.first { loadCard(c) }
        // Re-scan the library only when the set of drives (not cards) changes, and never while CC is copying.
        let drives = Set(others.map(\.path))
        if reindex, drives != indexedDrives, !CCState.armedNow {
            indexedDrives = drives
            refreshIndex(volumes: others)
        }
    }

    private var indexedDrives: Set<String>?   // nil = not scanned since launch

    // MARK: Library

    private func refreshIndex(volumes: [URL]) {
        if indexing { reindexPending = true; return }
        indexing = true
        let roots = homeRoots + volumes
        Task.detached(priority: .background) { [weak self] in
            for root in roots {
                await MainActor.run { self?.indexStatus = "Checking: \(root.path.hasPrefix("/Volumes/") ? root.lastPathComponent : "Mac/" + root.lastPathComponent) …" }
                let idx = LibraryIndex.scan(root)
                LibraryIndex.save(idx, root: root)
                await MainActor.run {
                    self?.indexes[root.path] = idx
                    self?.remark()
                }
            }
            await MainActor.run {
                guard let self else { return }
                self.indexing = false
                self.updateIndexStatus()
                if self.reindexPending { self.reindexPending = false; self.refreshIndex(volumes: self.mountedVolumes().filter { !CardScanner.isCard($0) }) }
            }
        }
    }

    private func updateIndexStatus() {
        let n = indexes.values.reduce(0) { $0 + $1.count }
        indexStatus = n == 0 ? "Library empty" : "Library: \(n.formatted()) files"
    }

    private func lookup(_ f: MediaFile) -> String? {
        let k = LibraryIndex.key(f.url.lastPathComponent, f.size)
        for idx in indexes.values { if let p = idx[k] { return p } }
        return nil
    }

    private func remark() {
        guard phase == .ready || phase == .scanning else { return }
        for i in groups.indices {
            let before = groups[i].newFiles.count
            for j in groups[i].files.indices { groups[i].files[j].existsAt = lookup(groups[i].files[j]) }
            if groups[i].newFiles.isEmpty { groups[i].include = false }
            else if before == 0 { groups[i].include = true }
        }
    }

    private func propagate(_ key: WritableKeyPath<IngestGroup, String>, _ old: String, _ new: String) {
        guard phase == .ready || phase == .scanning else { return }
        for i in groups.indices where groups[i][keyPath: key] == old { groups[i][keyPath: key] = new }
    }

    /// Sample folder name for the preview at the top.
    var namePreview: String {
        let parts = ["YYYY-MM-DD", defaultPlace, defaultTopic, "Camera"].map(IngestGroup.clean).filter { !$0.isEmpty }
        return parts.joined(separator: "_")
    }

    // MARK: Card

    var cardFiles: [MediaFile] { groups.flatMap(\.files) }
    var selectedBytes: Int64 { groups.filter(\.include).reduce(0) { $0 + $1.newBytes } }

    func loadCard(_ vol: URL) {
        card = vol; phase = .scanning; groups = []; message = nil; progress = 0; progressText = ""
        openMain?()
        NSApp.activate(ignoringOtherApps: true)
        Task.detached(priority: .userInitiated) { [weak self] in
            var files = CardScanner.scan(vol)
            let det = CameraDetector(card: vol)
            for i in files.indices { det.detect(&files[i]) }
            var groups = CardScanner.group(files)
            await MainActor.run {
                guard let self, self.card == vol else { return }
                for i in groups.indices {
                    if groups[i].place.isEmpty { groups[i].place = self.defaultPlace }
                    if groups[i].topic.isEmpty { groups[i].topic = self.defaultTopic }
                }
                self.groups = groups
                self.remark()
                self.phase = .ready
            }
        }
    }

    func startIngest() {
        guard let dest = destinations.first(where: { $0.id == destID }), phase == .ready else { return }
        let jobs: [(src: URL, dir: URL, size: Int64, tags: [String])] = groups.filter(\.include).flatMap { g in
            g.newFiles.map { (src: $0.url, dir: dest.root.appendingPathComponent(g.folderName), size: $0.size, tags: g.tags) }
        }
        let total = max(1, jobs.reduce(0) { $0 + $1.size })
        // Proxies: after each fully copied clip, into <group folder>/<proxy folder>/<clip>.mov
        let render = UserDefaults.standard.bool(forKey: Self.renderKey) && ProxyRender.available
        let proxyDirName = ProxyRender.folderName
        if render {
            if proxyPending == 0 { proxyTotal = 0; proxyDone = 0; proxyFailed = 0 }
            proxyTotal += jobs.filter { ProxyRender.isClip($0.src) }.count
            renderFlag = CancelFlag()
        }
        let rflag = renderFlag
        let alreadySafe = cardFiles.filter { $0.existsAt != nil }.map(\.url)
        phase = .copying; progress = 0; message = nil
        flag = CancelFlag()
        let flag = self.flag
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                         reason: "ingest is copying footage") }
        Task.detached(priority: .userInitiated) { [weak self] in
            let fm = FileManager.default
            let start = Date()
            var done: Int64 = 0, lastUI = Date.distantPast
            var ok: [(URL, URL)] = [], failed: [String] = []
            for job in jobs {
                if flag.cancelled { break }
                let dst = job.dir.appendingPathComponent(job.src.lastPathComponent)
                do {
                    try fm.createDirectory(at: job.dir, withIntermediateDirectories: true)
                    let existing = (try? fm.attributesOfItem(atPath: dst.path))?[.size] as? Int64
                    if existing == job.size {
                        done += job.size
                    } else {
                        if existing != nil { throw CocoaError(.fileWriteFileExists) }
                        try Copier.copy(job.src, to: dst, flag: flag) { n in
                            done += n
                            if Date().timeIntervalSince(lastUI) > 0.25 {
                                lastUI = Date()
                                let d = done
                                Task { @MainActor in self?.showProgress(d, total, start) }
                            }
                        }
                    }
                    guard (try? fm.attributesOfItem(atPath: dst.path))?[.size] as? Int64 == job.size else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    FinderTags.add(job.tags, to: dst)
                    ok.append((job.src, dst))
                    if render, ProxyRender.isClip(dst), let me = self {
                        let t = ProxyRender.target(for: dst, in: job.dir.appendingPathComponent(proxyDirName))
                        me.renderQueue.async { me.renderOne(dst, t, rflag) }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    failed.append(job.src.lastPathComponent)
                    if render, ProxyRender.isClip(job.src) { await MainActor.run { self?.proxyFailed += 1 } }
                }
            }
            if render, flag.cancelled {
                let clips = jobs.filter { ProxyRender.isClip($0.src) }.count
                let handled = ok.filter { ProxyRender.isClip($0.1) }.count + failed.filter { ProxyRender.isClip(URL(fileURLWithPath: $0)) }.count
                let skip = max(0, clips - handled)
                await MainActor.run { self?.proxyTotal -= skip }
            }
            let (d, okList, failedList) = (done, ok, failed)
            await MainActor.run { self?.finishIngest(ok: okList, failed: failedList, alreadySafe: alreadySafe, done: d, total: total, start: start) }
        }
    }

    private func showProgress(_ done: Int64, _ total: Int64, _ start: Date) {
        guard phase == .copying else { return }
        progress = Double(done) / Double(total)
        let speed = Double(done) / max(Date().timeIntervalSince(start), 0.1)
        let left = speed > 0 ? Double(total - done) / speed : 0
        let eta = left > 90 ? "\(Int(left / 60)) min" : "\(Int(left)) s"
        progressText = "\(fmtBytes(done)) of \(fmtBytes(total)) · \(Int(speed / 1e6)) MB/s · \(eta) left"
    }

    private func finishIngest(ok: [(URL, URL)], failed: [String], alreadySafe: [URL], done: Int64, total: Int64, start: Date) {
        if proxyPending == 0, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        var session = indexes["session"] ?? [:]
        for (_, dst) in ok {
            let s = ((try? FileManager.default.attributesOfItem(atPath: dst.path))?[.size] as? Int64) ?? 0
            session[LibraryIndex.key(dst.lastPathComponent, s)] = dst.path
        }
        indexes["session"] = session
        safeOnCard = alreadySafe + ok.map(\.0)
        clearCount = safeOnCard.count
        progress = flag.cancelled ? progress : 1
        let mins = Int(Date().timeIntervalSince(start) / 60)
        progressText = "\(fmtBytes(done)) copied in \(mins < 1 ? "under 1" : "\(mins)") min"
        var m = flag.cancelled ? "Cancelled – \(ok.count) files copied and verified." : "\(ok.count) files copied, verified and tagged."
        if !failed.isEmpty { m += " \(failed.count) failed: \(failed.prefix(5).joined(separator: ", "))" }
        message = m
        phase = .done
        notify(flag.cancelled ? "Ingest cancelled" : "Ingest done", m)
    }

    func cancelIngest() {
        flag.cancelled = true
        renderFlag.cancelled = true
    }

    /// Runs on `renderQueue` – one proxy at a time.
    nonisolated private func renderOne(_ src: URL, _ dst: URL, _ flag: CancelFlag) {
        var ok = false
        if !flag.cancelled {
            var last = Date.distantPast
            ok = ProxyRender.render(src, to: dst, flag: flag) { p in
                guard Date().timeIntervalSince(last) > 0.25 else { return }
                last = Date()
                Task { @MainActor in self.proxyProgress = p }
            }
        }
        Task { @MainActor in self.proxyFinished(ok: ok, cancelled: flag.cancelled, name: dst.lastPathComponent) }
    }

    private func proxyFinished(ok: Bool, cancelled: Bool, name: String) {
        if ok { proxyDone += 1 } else { proxyFailed += 1 }
        proxyProgress = 0
        if !ok, !cancelled { message = "Proxy \(name) failed." }
        if proxyPending == 0, proxyTotal > 0, !cancelled {
            notify("Proxies done", "\(proxyDone) proxies in folder \(ProxyRender.folderName)" + (proxyFailed > 0 ? ", \(proxyFailed) errors" : ""))
        }
        if proxyPending == 0, phase != .copying, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    var proxyText: String {
        guard proxyTotal > 0 else { return "" }
        if proxyPending > 0 { return "Proxies \(proxyDone)/\(proxyTotal) · \(Int(proxyProgress * 100)) % · running in background" }
        return "Proxies \(proxyDone)/\(proxyTotal) done" + (proxyFailed > 0 ? " · \(proxyFailed) errors" : "")
    }

    func clearCard() {
        guard let card, !safeOnCard.isEmpty else { return }
        phase = .clearing
        let urls = safeOnCard + CardScanner.sidecars(for: safeOnCard, card: card)
        NSWorkspace.shared.recycle(urls) { [weak self] trashed, error in
            Task { @MainActor in
                guard let self else { return }
                self.phase = .cleared
                self.message = error == nil
                    ? "\(self.safeOnCard.count) files (plus \(urls.count - self.safeOnCard.count) sidecar files) moved to the card's Trash."
                    : "Trash: \(trashed.count) of \(urls.count) files moved – \(error!.localizedDescription)"
            }
        }
    }

    func eject() {
        guard let card else { return }
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: card) }
        catch { message = "Eject failed: \(error.localizedDescription)" }
    }

    var menuStatus: String {
        switch phase {
        case .idle: return "No card"
        case .scanning: return "Reading \(card?.lastPathComponent ?? "card") …"
        case .ready: return "\(card?.lastPathComponent ?? "Card"): \(fmtBytes(selectedBytes)) new"
        case .copying: return "Copying … \(Int(progress * 100)) %"
        case .done, .clearing: return "Done – card can be cleared"
        case .cleared: return "Card cleared"
        }
    }

    private func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: Preview data for screenshots

    static func mock() -> AppState {
        let s = AppState(mock: true)
        s.card = URL(fileURLWithPath: "/Volumes/128gros")
        func files(_ n: Int, _ size: Int64, existsAt: String? = nil) -> [MediaFile] {
            (0..<n).map { MediaFile(url: URL(fileURLWithPath: "/x/\($0)"), size: size, date: Date(), hint: "", existsAt: existsAt) }
        }
        s.groups = [
            IngestGroup(id: "a", date: "2026-04-22", camera: "FX30", fpv: false, files: files(131, 333_000_000), place: "Berlin", topic: "wedding"),
            IngestGroup(id: "b", date: "2026-04-24", camera: "FX30", fpv: false, files: files(54, 657_000_000, existsAt: "/Volumes/T7/x"), topic: "running", include: false),
            IngestGroup(id: "c", date: "2026-04-25", camera: "O4", fpv: true, files: files(12, 400_000_000) + files(3, 400_000_000, existsAt: "/Users/x"), topic: ""),
            IngestGroup(id: "d", date: "2026-04-30", camera: "Olympus", fpv: false, files: files(224, 11_000_000), topic: ""),
        ]
        s.destinations = [Destination(id: "mac", name: "Mac", root: URL(fileURLWithPath: "/")),
                          Destination(id: "t7", name: "T7", root: URL(fileURLWithPath: "/"))]
        s.indexStatus = "Library: 14,212 files"
        s.phase = .ready
        if CommandLine.arguments.contains("proxys") { s.proxyTotal = 38; s.proxyDone = 12; s.proxyProgress = 0.4 }
        return s
    }
}
