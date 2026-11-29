import SwiftUI
import AppKit
import UserNotifications

/// "mirror": keeps a backup drive up to date as a one-way mirror of a source drive.
/// Nothing on the source is ever changed. On the backup, replaced and removed files go to the Trash.
@MainActor
final class MirrorState: ObservableObject {
    struct Item { let rel: String; let size: Int64; let date: Date }
    struct Move { let from: String; let to: String; let size: Int64 }

    struct Plan {
        var new: [Item] = []
        var changed: [Item] = []
        var moved: [Move] = []
        var orphan: [Item] = []
        var same = 0
        var copyBytes: Int64 { (new + changed).reduce(0) { $0 + $1.size } }
        var isEmpty: Bool { new.isEmpty && changed.isEmpty && moved.isEmpty }
    }

    enum Phase { case idle, scanning, ready, mirroring, done }

    private let defaults = UserDefaults.standard
    @Published var volumes: [URL] = []
    @Published var source: String { didSet { defaults.set(source, forKey: "mirror.source"); reset() } }
    @Published var target: String { didSet { defaults.set(target, forKey: "mirror.target"); reset() } }
    @Published var auto: Bool { didSet { defaults.set(auto, forKey: "mirror.auto") } }
    @Published var deleteOrphans = false
    @Published var phase: Phase = .idle
    @Published var plan = Plan()
    @Published var scanned = 0
    @Published var progress = 0.0
    @Published var progressText = ""
    @Published var message: String?
    @Published var freeOnTarget: Int64 = 0

    private var flag = CancelFlag()
    private var activity: NSObjectProtocol?
    private var autoPending = false

    init(mock: Bool = false) {
        source = defaults.string(forKey: "mirror.source") ?? ""
        target = defaults.string(forKey: "mirror.target") ?? ""
        auto = defaults.bool(forKey: "mirror.auto")
        if mock { return }
        refreshVolumes()
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolumes() }
            }
        }
    }

    var sourceURL: URL? { volumes.first { $0.lastPathComponent == source } }
    var targetURL: URL? { volumes.first { $0.lastPathComponent == target } }
    var ready: Bool { sourceURL != nil && targetURL != nil && source != target }

    var lastRun: Date? { defaults.object(forKey: "mirror.last.\(source)>\(target)") as? Date }

    private func reset() {
        guard phase != .mirroring, phase != .scanning else { return }
        plan = Plan(); phase = .idle; message = nil
    }

    func refreshVolumes() {
        let keys: Set<URLResourceKey> = [.volumeIsRootFileSystemKey, .volumeIsLocalKey]
        volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [])
            .filter {
                let v = try? $0.resourceValues(forKeys: keys)
                return v?.volumeIsRootFileSystem != true && v?.volumeIsLocal != false && !CardScanner.isCard($0)
            }
        if phase == .mirroring, !ready {
            flag.cancelled = true
            message = "A drive was removed while mirroring."
        }
        if auto, ready, phase == .idle || phase == .done {
            autoPending = true
            compare()
        }
    }

    // MARK: Compare

    nonisolated static let skip: Set<String> = ["System Volume Information", "$RECYCLE.BIN", "Backups.backupdb"]

    nonisolated static func list(_ root: URL) -> [String: Item] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [:] }
        var out: [String: Item] = [:]
        let base = root.standardizedFileURL.path.count + 1
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if skip.contains(u.lastPathComponent) { e.skipDescendants() }
                continue
            }
            let rel = String(u.standardizedFileURL.path.dropFirst(base))
            out[rel.lowercased()] = Item(rel: rel, size: Int64(v?.fileSize ?? 0), date: v?.contentModificationDate ?? .distantPast)
        }
        return out
    }

    nonisolated static func makePlan(source: [String: Item], target: [String: Item]) -> Plan {
        var p = Plan()
        for (k, s) in source {
            if let t = target[k] {
                // exFAT stores times only to 2 s precision
                if s.size != t.size || s.date.timeIntervalSince(t.date) > 2 { p.changed.append(s) } else { p.same += 1 }
            } else {
                p.new.append(s)
            }
        }
        p.orphan = target.filter { source[$0.key] == nil }.map(\.value)
        // Renamed/moved: same name + size now only elsewhere → move on the backup instead of copying again
        var byName: [String: [Int]] = [:]
        for (i, o) in p.orphan.enumerated() { byName[LibraryIndex.key((o.rel as NSString).lastPathComponent, o.size), default: []].append(i) }
        var used = Set<Int>()
        p.new = p.new.filter { n in
            let k = LibraryIndex.key((n.rel as NSString).lastPathComponent, n.size)
            guard n.size >= 1 << 20, let i = byName[k]?.first(where: { !used.contains($0) }) else { return true }
            used.insert(i)
            p.moved.append(Move(from: p.orphan[i].rel, to: n.rel, size: n.size))
            return false
        }
        p.orphan = p.orphan.enumerated().filter { !used.contains($0.offset) }.map(\.element)
        p.new.sort { $0.rel < $1.rel }
        p.changed.sort { $0.rel < $1.rel }
        p.orphan.sort { $0.rel < $1.rel }
        return p
    }

    func compare() {
        guard ready, let s = sourceURL, let t = targetURL, phase != .scanning, phase != .mirroring else { return }
        phase = .scanning; message = nil; scanned = 0
        Task.detached(priority: .userInitiated) { [weak self] in
            let a = Self.list(s)
            await MainActor.run { self?.scanned = a.count }
            let b = Self.list(t)
            let plan = Self.makePlan(source: a, target: b)
            let free = (try? t.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map { Int64($0 ?? 0) } ?? 0
            await MainActor.run {
                guard let self else { return }
                self.plan = plan
                self.freeOnTarget = free
                self.scanned = a.count
                self.phase = .ready
                if self.autoPending {
                    self.autoPending = false
                    if !plan.isEmpty { self.mirror() }
                }
            }
        }
    }

    // MARK: Mirror

    func mirror() {
        guard ready, let src = sourceURL, let dst = targetURL, phase == .ready else { return }
        let plan = self.plan, del = deleteOrphans
        let changedOld = plan.changed.reduce(Int64(0)) { $0 + $1.size }
        if plan.copyBytes - changedOld + (1 << 30) > freeOnTarget {
            message = "Not enough space on \(target): \(fmtBytes(plan.copyBytes)) needed, \(fmtBytes(freeOnTarget)) free."
            return
        }
        phase = .mirroring; progress = 0; message = nil
        flag = CancelFlag()
        let flag = self.flag
        let total = max(1, plan.copyBytes)
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "ingest is mirroring")
        Task.detached(priority: .userInitiated) { [weak self] in
            let start = Date()
            var lastUI = Date.distantPast
            let r = Self.execute(plan, src: src, dst: dst, deleteOrphans: del, flag: flag) { d in
                if Date().timeIntervalSince(lastUI) > 0.25 {
                    lastUI = Date()
                    Task { @MainActor in self?.showProgress(d, total, start) }
                }
            }
            await MainActor.run { self?.finish(copied: r.copied, moved: r.moved, trashed: r.trashed, failed: r.failed, cancelled: flag.cancelled) }
        }
    }

    struct Result { var copied = 0, moved = 0, trashed = 0; var failed: [String] = [] }

    /// Executes the plan. `progress` receives the bytes copied so far.
    nonisolated static func execute(_ plan: Plan, src: URL, dst: URL, deleteOrphans: Bool, flag: CancelFlag,
                                    progress: (Int64) -> Void) -> Result {
        let fm = FileManager.default
        var r = Result()
        var done: Int64 = 0
        func tick(_ n: Int64) { done += n; progress(done) }
        func size(_ u: URL) -> Int64? { (try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int64 }

        for m in plan.moved where !flag.cancelled {
            let from = dst.appendingPathComponent(m.from), to = dst.appendingPathComponent(m.to)
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: from, to: to)
                r.moved += 1
            } catch { r.failed.append(m.to) }
        }
        for item in plan.new where !flag.cancelled {
            let s = src.appendingPathComponent(item.rel), d = dst.appendingPathComponent(item.rel)
            do {
                try fm.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
                if size(d) != item.size { try Copier.copy(s, to: d, flag: flag, progress: tick) } else { tick(item.size) }
                guard size(d) == item.size else { throw CocoaError(.fileWriteUnknown) }
                r.copied += 1
            } catch is CancellationError { break } catch { r.failed.append(item.rel) }
        }
        for item in plan.changed where !flag.cancelled {
            let s = src.appendingPathComponent(item.rel), d = dst.appendingPathComponent(item.rel)
            let tmp = d.deletingLastPathComponent().appendingPathComponent(".\(d.lastPathComponent).mirror-neu")
            do {
                try? fm.removeItem(at: tmp)
                try Copier.copy(s, to: tmp, flag: flag, progress: tick)
                guard size(tmp) == item.size else { throw CocoaError(.fileWriteUnknown) }
                if fm.fileExists(atPath: d.path) { try fm.trashItem(at: d, resultingItemURL: nil) }
                try fm.moveItem(at: tmp, to: d)
                r.copied += 1
            } catch is CancellationError { try? fm.removeItem(at: tmp); break } catch { try? fm.removeItem(at: tmp); r.failed.append(item.rel) }
        }
        if deleteOrphans && !flag.cancelled {
            for item in plan.orphan {
                do { try fm.trashItem(at: dst.appendingPathComponent(item.rel), resultingItemURL: nil); r.trashed += 1 }
                catch { r.failed.append(item.rel) }
            }
        }
        return r
    }

    /// For testing in Terminal: `Ingest --mirror <source> <backup> [plan|run] [del]`
    nonisolated static func cli(_ args: [String]) {
        let s = URL(fileURLWithPath: args[0]), d = URL(fileURLWithPath: args[1])
        let p = makePlan(source: list(s), target: list(d))
        print("new \(p.new.count), changed \(p.changed.count), moved \(p.moved.count), backup only \(p.orphan.count), same \(p.same)")
        for x in p.new { print("  + \(x.rel)") }
        for x in p.changed { print("  ~ \(x.rel)") }
        for x in p.moved { print("  > \(x.from) → \(x.to)") }
        for x in p.orphan { print("  - \(x.rel)") }
        if args.contains("run") {
            let r = execute(p, src: s, dst: d, deleteOrphans: args.contains("del"), flag: CancelFlag()) { _ in }
            print("copied \(r.copied), moved \(r.moved), trashed \(r.trashed), errors \(r.failed)")
        }
    }

    private func showProgress(_ done: Int64, _ total: Int64, _ start: Date) {
        guard phase == .mirroring else { return }
        progress = Double(done) / Double(total)
        let speed = Double(done) / max(Date().timeIntervalSince(start), 0.1)
        let left = speed > 0 ? Double(total - done) / speed : 0
        progressText = "\(fmtBytes(done)) of \(fmtBytes(total)) · \(Int(speed / 1e6)) MB/s · \(left > 90 ? "\(Int(left / 60)) min" : "\(Int(left)) s") left"
    }

    private func finish(copied: Int, moved: Int, trashed: Int, failed: [String], cancelled: Bool) {
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        if !cancelled && failed.isEmpty {
            defaults.set(Date(), forKey: "mirror.last.\(source)>\(target)")
            progress = 1
        }
        var m = cancelled ? "Cancelled. " : ""
        m += "\(copied) copied, \(moved) moved"
        if trashed > 0 { m += ", \(trashed) moved to the Trash on the backup" }
        m += "."
        if !failed.isEmpty { m += " \(failed.count) failed, e.g. \(failed.prefix(3).joined(separator: ", "))" }
        message = m
        phase = .done
        plan = Plan()
        if Bundle.main.bundleIdentifier != nil {
            let c = UNMutableNotificationContent()
            c.title = cancelled || !failed.isEmpty ? "Mirroring incomplete" : "\(target) is mirrored"
            c.body = m
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    func cancel() { flag.cancelled = true }

    static func mock() -> MirrorState {
        let s = MirrorState(mock: true)
        s.volumes = [URL(fileURLWithPath: "/Volumes/T7"), URL(fileURLWithPath: "/Volumes/Backup 2TB")]
        s.source = "T7"; s.target = "Backup 2TB"
        func items(_ n: Int, _ dir: String, _ size: Int64) -> [Item] {
            (0..<n).map { Item(rel: "\(dir)/C\(3700 + $0).MP4", size: size, date: Date()) }
        }
        s.plan = Plan(new: items(131, "Footage/00_Inbox/2026-04-22_Berlin_wedding_FX30", 333_000_000) + items(12, "project 2026/March/davinci", 2_000_000),
                      changed: items(3, "project 2026/March/davinci", 40_000_000),
                      moved: [Move(from: "a", to: "b", size: 1), Move(from: "a", to: "b", size: 1)],
                      orphan: items(7, "old/export", 120_000_000), same: 18_204)
        s.freeOnTarget = 412_000_000_000
        s.scanned = 18_357
        s.phase = .ready
        return s
    }
}

struct MirrorView: View {
    @EnvironmentObject var m: MirrorState
    @State private var confirm = false

    var body: some View {
        VStack(spacing: 14) {
            pairBar
            if m.volumes.count < 2 {
                hint("externaldrive.fill", "Connect two drives",
                     "mirror keeps a backup drive up to date as a mirror of your main drive. Only new or changed files are copied.")
            } else if !m.ready {
                hint("arrow.left.arrow.right.circle.fill", "Choose source and backup",
                     "The source is only read. On the backup, missing files are added and changed ones replaced.")
            } else {
                switch m.phase {
                case .idle:
                    hint("arrow.left.arrow.right.circle.fill", "\(m.source) → \(m.target)",
                         m.lastRun.map { "Last mirrored \($0.formatted(.relative(presentation: .named)))." } ?? "Never mirrored.")
                case .scanning:
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(m.scanned == 0 ? "Reading \(m.source) …" : "\(m.scanned.formatted()) files on \(m.source) · reading \(m.target) …")
                            .font(Theme.mono(12)).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).plate()
                default:
                    summary
                }
                bottomBar
            }
        }
        .confirmationDialog("Move \(m.plan.orphan.count) files that now exist only on \(m.target) to the Trash?",
                            isPresented: $confirm) {
            Button("Mirror and remove", role: .destructive) { m.mirror() }
        } message: {
            Text("They are no longer on \(m.source) – maybe you deleted them there on purpose, maybe not. They go to the Trash on \(m.target).")
        }
    }

    private func hint(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 16) {
            KeyIcon(symbol: symbol, size: 84)
            Text(title).font(Theme.ui(20, .semibold))
            Text(text).font(Theme.ui(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).plate()
    }

    private var pairBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            row("SOURCE", selection: $m.source, other: m.target)
            row("BACKUP", selection: $m.target, other: m.source)
            Divider().overlay(Theme.plateEdge)
            HStack(spacing: 8) {
                Button { m.auto.toggle() } label: {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy, design: .rounded))
                        .opacity(m.auto ? 1 : 0).frame(width: 14, height: 14)
                }
                .buttonStyle(KeyButtonStyle(kind: m.auto ? .accent : .plain, compact: true))
                Text("Mirror automatically as soon as both drives are connected").font(Theme.ui(12))
                Spacer()
                if let d = m.lastRun, m.ready {
                    Text("last \(d.formatted(date: .abbreviated, time: .shortened))").font(Theme.mono(11)).foregroundStyle(Theme.muted)
                }
            }
        }
        .plate(14)
        .disabled(m.phase == .mirroring || m.phase == .scanning)
    }

    private func row(_ label: String, selection: Binding<String>, other: String) -> some View {
        HStack(spacing: 8) {
            Text(label).font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).frame(width: 58, alignment: .leading)
            ForEach(m.volumes, id: \.self) { v in
                let name = v.lastPathComponent
                Button { selection.wrappedValue = name } label: {
                    HStack(spacing: 6) { Image(systemName: "externaldrive.fill"); Text(name) }
                }
                .buttonStyle(KeyButtonStyle(kind: selection.wrappedValue == name ? .accent : .plain))
                .disabled(name == other)
            }
            if m.volumes.isEmpty { Text("no drive connected").font(Theme.ui(12)).foregroundStyle(Theme.muted) }
            Spacer()
        }
    }

    private var summary: some View {
        let p = m.plan
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    if p.isEmpty && m.phase == .ready {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 22, design: .rounded))
                        Text("\(m.target) is up to date").font(Theme.ui(24, .bold))
                    } else if m.phase == .ready {
                        Text(fmtBytes(p.copyBytes)).font(Theme.ui(28, .bold))
                        Text("missing on \(m.target)").font(Theme.ui(15)).foregroundStyle(Theme.muted)
                    } else {
                        Text(m.phase == .mirroring ? "Mirroring …" : "Done").font(Theme.ui(24, .bold))
                    }
                    Spacer()
                    if m.phase == .ready {
                        Text("\(fmtBytes(m.freeOnTarget)) free on \(m.target)").font(Theme.mono(11)).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 4).padding(.top, 2)

                if m.phase == .ready {
                    statRow("plus.circle.fill", "New", "missing on the backup and will be copied", p.new.count, p.new.reduce(0) { $0 + $1.size }, p.new.map(\.rel))
                    statRow("arrow.triangle.2.circlepath.circle.fill", "Changed", "newer on the source – the old version goes to the backup's Trash",
                            p.changed.count, p.changed.reduce(0) { $0 + $1.size }, p.changed.map(\.rel))
                    statRow("arrow.right.circle.fill", "Moved", "only in a different place – moved on the backup instead of copied again",
                            p.moved.count, p.moved.reduce(0) { $0 + $1.size }, p.moved.map { "\($0.from) → \($0.to)" })
                    statRow("minus.circle.fill", "Only on the backup", m.deleteOrphans ? "will be moved to the Trash" : "will be kept",
                            p.orphan.count, p.orphan.reduce(0) { $0 + $1.size }, p.orphan.map(\.rel), toggle: true)
                    Text("\(p.same.formatted()) files are already identical (path, size, date).")
                        .font(Theme.ui(12)).foregroundStyle(Theme.muted).padding(.horizontal, 4)
                }
                if let msg = m.message { Text(msg).font(Theme.ui(12)).foregroundStyle(Theme.muted).padding(.horizontal, 4) }
            }
            .padding(.bottom, 2)
        }
        .scrollIndicators(.never)
    }

    private func statRow(_ sym: String, _ title: String, _ detail: String, _ n: Int, _ bytes: Int64, _ paths: [String], toggle: Bool = false) -> some View {
        StatRow(sym: sym, title: title, detail: detail, count: n, bytes: bytes, paths: paths, toggle: toggle)
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            if m.phase == .mirroring || m.phase == .done {
                KeyProgress(value: m.progress)
                if !m.progressText.isEmpty { Text(m.progressText).font(Theme.mono(11)).foregroundStyle(Theme.muted) }
            }
            HStack(spacing: 8) {
                if m.phase == .ready, let msg = m.message { Text(msg).font(Theme.ui(12)).foregroundStyle(Theme.ink) }
                Spacer()
                switch m.phase {
                case .mirroring:
                    Button("Cancel") { m.cancel() }.buttonStyle(KeyButtonStyle())
                case .ready:
                    Button("Compare again") { m.compare() }.buttonStyle(KeyButtonStyle())
                    Button { if m.deleteOrphans && !m.plan.orphan.isEmpty { confirm = true } else { m.mirror() } } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.left.arrow.right.circle.fill")
                            Text("Mirror")
                            Text(fmtBytes(m.plan.copyBytes)).font(Theme.mono(11, .medium)).opacity(0.85)
                        }
                    }
                    .buttonStyle(KeyButtonStyle(kind: .accent, wide: true))
                    .disabled(m.plan.isEmpty && !(m.deleteOrphans && !m.plan.orphan.isEmpty))
                default:
                    Button { m.compare() } label: {
                        HStack(spacing: 8) { Image(systemName: "magnifyingglass.circle.fill"); Text("Compare") }
                    }
                    .buttonStyle(KeyButtonStyle(kind: .accent, wide: true))
                    .disabled(m.phase == .scanning)
                }
            }
        }
        .plate(14)
    }
}

struct StatRow: View {
    @EnvironmentObject var m: MirrorState
    let sym: String, title: String, detail: String
    let count: Int, bytes: Int64, paths: [String]
    var toggle = false
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: sym).font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(count == 0 ? Theme.muted : Theme.ink)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.ui(14, .semibold))
                    Text(detail).font(Theme.ui(12)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Text("\(count.formatted()) · \(fmtBytes(bytes))").font(Theme.mono(12, .semibold))
                    .foregroundStyle(count == 0 ? Theme.muted : Theme.ink)
                if count > 0 {
                    Button { open.toggle() } label: {
                        Image(systemName: open ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
                }
            }
            if toggle && count > 0 {
                HStack(spacing: 8) {
                    Button { m.deleteOrphans.toggle() } label: {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy, design: .rounded))
                            .opacity(m.deleteOrphans ? 1 : 0).frame(width: 14, height: 14)
                    }
                    .buttonStyle(KeyButtonStyle(kind: m.deleteOrphans ? .accent : .plain, compact: true))
                    Text("Also remove on the backup (Trash)").font(Theme.ui(12))
                }
                .padding(.leading, 30)
            }
            if open {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(paths.prefix(40).enumerated()), id: \.offset) { _, p in
                        Text(p).font(Theme.mono(10)).lineLimit(1).truncationMode(.middle)
                    }
                    if paths.count > 40 { Text("… and \(paths.count - 40) more").font(Theme.mono(10)).foregroundStyle(Theme.muted) }
                }
                .padding(.leading, 30)
            }
        }
        .plate(14)
    }
}
