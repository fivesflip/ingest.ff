import SwiftUI
import AppKit

/// "compact": compare two drives for duplicates, or search one drive for ways to save space.
@MainActor
final class CompactState: ObservableObject {
    struct Disk: Identifiable, Hashable {
        let id: String
        let name: String
        let roots: [URL]
    }

    struct FilePair {
        let a: String
        let b: String
        let size: Int64
    }

    struct DupPair: Identifiable {
        let id: String
        let dirA: String
        let dirB: String
        var files: [FilePair]
        var selected = true
        var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
    }

    struct Category: Identifiable {
        let id: String
        let symbol: String
        let title: String
        let detail: String
        var files: [String]
        var bytes: Int64
        let removable: Bool
    }

    enum Phase { case idle, scanning, done, working }

    @Published var disks: [Disk] = []
    @Published var chosen: [String] = []
    @Published var phase: Phase = .idle
    @Published var scanned = 0
    @Published var pairs: [DupPair] = []
    @Published var categories: [Category] = []
    @Published var folders: [(path: String, bytes: Int64)] = []
    @Published var analyzed: [Disk] = []
    @Published var message: String?

    private let home = FileManager.default.homeDirectoryForCurrentUser
    static let videoExt: Set<String> = ["mp4", "mov", "mts", "mxf", "insv", "braw"]

    init(mock: Bool = false) {
        if mock { return }
        refreshDisks()
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshDisks() }
            }
        }
    }

    var twoDisks: Bool { analyzed.count == 2 }
    var selectedFiles: Int { pairs.filter(\.selected).reduce(0) { $0 + $1.files.count } }
    var selectedBytes: Int64 { pairs.filter(\.selected).reduce(0) { $0 + $1.bytes } }
    var savable: Int64 { pairs.reduce(0) { $0 + $1.bytes } + categories.filter(\.removable).reduce(0) { $0 + $1.bytes } }

    func sideName(_ side: Int) -> String {
        twoDisks ? analyzed[side].name : "Folder \(side + 1)"
    }

    func refreshDisks() {
        let keys: Set<URLResourceKey> = [.volumeIsRootFileSystemKey, .volumeIsLocalKey]
        let vols = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [])
            .filter {
                let v = try? $0.resourceValues(forKeys: keys)
                return v?.volumeIsRootFileSystem != true && v?.volumeIsLocal != false && !CardScanner.isCard($0)
            }
        disks = [Disk(id: "mac", name: "Mac", roots: ["Movies", "Pictures", "Documents"].map { home.appendingPathComponent($0) })]
            + vols.map { Disk(id: $0.path, name: $0.lastPathComponent, roots: [$0]) }
        chosen = chosen.filter { id in disks.contains { $0.id == id } }
        if chosen.isEmpty {
            let ext = disks.filter { $0.id != "mac" }
            chosen = ext.isEmpty ? ["mac"] : Array(ext.prefix(2).map(\.id))
        }
    }

    func toggle(_ id: String) {
        guard phase != .scanning, phase != .working else { return }
        if let i = chosen.firstIndex(of: id) { chosen.remove(at: i) } else {
            chosen.append(id)
            if chosen.count > 2 { chosen.removeFirst() }
        }
    }

    // MARK: Analysis

    struct Entry { let path: String; let size: Int64 }

    /// For testing in Terminal: `Ingest --analyze <folder> [folder2]` – read-only, deletes nothing.
    nonisolated static func report(_ paths: [String]) {
        let lists: [[Entry]] = paths.map { p in var l: [Entry] = []; walk(URL(fileURLWithPath: p)) { l.append($0) }; return l }
        print("Files:", lists.map(\.count))
        let pairs = paths.count == 2 ? crossDups(lists[0], lists[1], rootA: [], rootB: []) : innerDups(lists[0])
        print("Duplicate folder pairs:", pairs.count, "·", fmtBytes(pairs.reduce(0) { $0 + $1.bytes }))
        for p in pairs.prefix(8) {
            let same = p.files.filter { samplesEqual($0.a, $0.b) }.count
            print("  \(fmtBytes(p.bytes))  \(p.files.count)×, \(same) of them with identical content (sampled)  \(p.dirA)  ↔  \(p.dirB)")
        }
        if paths.count == 1 { for c in categories(lists[0]) { print("\(c.title): \(c.files.count) files, \(fmtBytes(c.bytes))") } }
    }

    func analyze() {
        let ds = chosen.compactMap { id in disks.first { $0.id == id } }
        guard !ds.isEmpty else { return }
        phase = .scanning; scanned = 0; message = nil; pairs = []; categories = []; folders = []
        Task.detached(priority: .userInitiated) { [weak self] in
            var lists: [[Entry]] = []
            var count = 0
            for d in ds {
                var list: [Entry] = []
                for root in d.roots {
                    Self.walk(root) { e in
                        list.append(e)
                        count += 1
                        if count % 2000 == 0 { let c = count; Task { @MainActor in self?.scanned = c } }
                    }
                }
                lists.append(list)
            }
            let pairs = ds.count == 2 ? Self.crossDups(lists[0], lists[1], rootA: ds[0].roots, rootB: ds[1].roots)
                                      : Self.innerDups(lists[0])
            let cats = ds.count == 1 ? Self.categories(lists[0]) : []
            let folders = ds.count == 1 ? Self.bigFolders(lists[0]) : []
            await MainActor.run {
                guard let self else { return }
                self.analyzed = ds
                self.pairs = pairs
                self.categories = cats
                self.folders = folders
                self.scanned = count
                self.phase = .done
            }
        }
    }

    nonisolated static func walk(_ root: URL, _ add: (Entry) -> Void) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if ["Library", "System Volume Information", "Backups.backupdb"].contains(u.lastPathComponent) { e.skipDescendants() }
                continue
            }
            if let s = v?.fileSize, s > 0 { add(Entry(path: u.path, size: Int64(s))) }
        }
    }

    nonisolated static func dupKey(_ e: Entry) -> String {
        LibraryIndex.key((e.path as NSString).lastPathComponent, e.size)
    }

    nonisolated static func groupPairs(_ list: [(String, String, Int64)]) -> [DupPair] {
        var by: [String: DupPair] = [:]
        for (a, b, s) in list {
            let da = (a as NSString).deletingLastPathComponent, db = (b as NSString).deletingLastPathComponent
            let id = da + "\n" + db
            by[id, default: DupPair(id: id, dirA: da, dirB: db, files: [])].files.append(FilePair(a: a, b: b, size: s))
        }
        return by.values.sorted { $0.bytes > $1.bytes }
    }

    /// Files of 1 MB or more that exist with the same name and size on both drives.
    nonisolated static func crossDups(_ a: [Entry], _ b: [Entry], rootA: [URL], rootB: [URL]) -> [DupPair] {
        var idx: [String: String] = [:]
        for e in a where e.size >= 1 << 20 { idx[dupKey(e)] = e.path }
        var out: [(String, String, Int64)] = []
        for e in b where e.size >= 1 << 20 {
            if let p = idx[dupKey(e)], p != e.path { out.append((p, e.path, e.size)) }
        }
        return groupPairs(out)
    }

    nonisolated static func innerDups(_ a: [Entry]) -> [DupPair] {
        var idx: [String: [String]] = [:]
        for e in a where e.size >= 1 << 20 { idx[dupKey(e), default: []].append(e.path) }
        var out: [(String, String, Int64)] = []
        for (k, paths) in idx where paths.count > 1 {
            let sorted = paths.sorted()
            let size = Int64(k.split(separator: "|").last ?? "0") ?? 0
            for p in sorted.dropFirst() { out.append((sorted[0], p, size)) }
        }
        return groupPairs(out)
    }

    nonisolated static func categories(_ a: [Entry]) -> [Category] {
        var side: [Entry] = [], cache: [Entry] = [], big: [Entry] = []
        for e in a {
            let ext = (e.path as NSString).pathExtension.lowercased()
            if ["lrf", "lrv", "thm", "scr"].contains(ext) { side.append(e) }
            else if ["/CacheClip/", "/OptimizedMedia/", "/ProxyMedia/"].contains(where: { e.path.contains($0) }) { cache.append(e) }
            else if videoExt.contains(ext), e.size > 4_000_000_000 { big.append(e) }
        }
        func cat(_ id: String, _ sym: String, _ t: String, _ d: String, _ l: [Entry], _ r: Bool) -> Category {
            Category(id: id, symbol: sym, title: t, detail: d, files: l.sorted { $0.size > $1.size }.map(\.path),
                     bytes: l.reduce(0) { $0 + $1.size }, removable: r)
        }
        return [
            cat("side", "doc.on.doc.fill", "Preview and sidecar files",
                "LRF/LRV (DJI and GoPro proxies), THM, SCR. DaVinci doesn't need them when the original is there.", side, true),
            cat("cache", "bolt.horizontal.circle.fill", "DaVinci cache and proxies",
                "CacheClip, OptimizedMedia, ProxyMedia – can be re-rendered at any time.", cache, true),
            cat("big", "film.stack.fill", "Large videos over 4 GB",
                "Just for info: usually 40–60 % smaller with H.265. Compression comes in a later version.", big, false),
        ].filter { !$0.files.isEmpty }
    }

    nonisolated static func bigFolders(_ a: [Entry]) -> [(path: String, bytes: Int64)] {
        var by: [String: Int64] = [:]
        for e in a { by[(e.path as NSString).deletingLastPathComponent, default: 0] += e.size }
        return by.sorted { $0.value > $1.value }.prefix(8).map { (path: $0.key, bytes: $0.value) }
    }

    // MARK: Cleanup

    /// Same size + 1 MB each at the start, middle and end identical. Not proof, but catches almost all mix-ups.
    nonisolated static func samplesEqual(_ a: String, _ b: String) -> Bool {
        let fm = FileManager.default
        guard let sa = (try? fm.attributesOfItem(atPath: a))?[.size] as? Int64,
              let sb = (try? fm.attributesOfItem(atPath: b))?[.size] as? Int64, sa == sb,
              let ha = FileHandle(forReadingAtPath: a), let hb = FileHandle(forReadingAtPath: b) else { return false }
        defer { try? ha.close(); try? hb.close() }
        let chunk: Int64 = 1 << 20
        for off in Set([0, max(0, sa / 2 - chunk / 2), max(0, sa - chunk)]) {
            try? ha.seek(toOffset: UInt64(off)); try? hb.seek(toOffset: UInt64(off))
            guard let da = try? ha.read(upToCount: Int(chunk)), let db = try? hb.read(upToCount: Int(chunk)), da == db else { return false }
        }
        return true
    }

    func trashSide(_ side: Int) {
        let sel = pairs.filter(\.selected)
        guard !sel.isEmpty else { return }
        phase = .working
        message = "Comparing samples …"
        Task.detached(priority: .userInitiated) { [weak self] in
            var ok: [String] = [], skipped = 0
            for p in sel {
                for f in p.files {
                    if Self.samplesEqual(f.a, f.b) { ok.append(side == 0 ? f.a : f.b) } else { skipped += 1 }
                }
            }
            let urls = ok.map { URL(fileURLWithPath: $0) }
            let (okCount, skippedCount) = (ok.count, skipped)
            await MainActor.run {
                guard let self else { return }
                let gone = Set(ok)
                self.recycle(urls) { [weak self] moved in
                    guard let self else { return }
                    for i in self.pairs.indices { self.pairs[i].files.removeAll { gone.contains(side == 0 ? $0.a : $0.b) } }
                    self.pairs.removeAll { $0.files.isEmpty }
                    self.message = "\(moved) of \(okCount) files on \(self.sideName(side)) moved to the Trash."
                        + (skippedCount > 0 ? " \(skippedCount) skipped because the content differs." : "")
                }
            }
        }
    }

    func trashCategory(_ id: String) {
        guard let c = categories.first(where: { $0.id == id }), c.removable else { return }
        phase = .working
        recycle(c.files.map { URL(fileURLWithPath: $0) }) { [weak self] moved in
            self?.categories.removeAll { $0.id == id }
            self?.message = "\(moved) files (\(fmtBytes(c.bytes))) moved to the Trash."
        }
    }

    private func recycle(_ urls: [URL], done: @escaping (Int) -> Void) {
        guard !urls.isEmpty else { phase = .done; done(0); return }
        NSWorkspace.shared.recycle(urls) { trashed, _ in
            Task { @MainActor in
                self.phase = .done
                done(trashed.count)
            }
        }
    }

    func reveal(_ paths: [String]) {
        NSWorkspace.shared.activateFileViewerSelecting(paths.prefix(20).map { URL(fileURLWithPath: $0) })
    }

    func relative(_ path: String) -> String {
        for d in analyzed { for r in d.roots where path.hasPrefix(r.path) {
            let rest = path.dropFirst(r.path.count)
            return d.id == "mac" ? "~/" + r.lastPathComponent + rest : String(rest.isEmpty ? "/" : rest)
        } }
        return path
    }

    static func mock(two: Bool) -> CompactState {
        let s = CompactState(mock: true)
        let t7 = Disk(id: "t7", name: "T7", roots: [URL(fileURLWithPath: "/Volumes/T7")])
        let mac = Disk(id: "mac", name: "Mac", roots: [URL(fileURLWithPath: "/Users/x/Movies")])
        s.disks = [mac, t7, Disk(id: "sd", name: "Backup 2TB", roots: [URL(fileURLWithPath: "/Volumes/Backup 2TB")])]
        func fp(_ n: Int, _ size: Int64) -> [FilePair] { (0..<n).map { _ in FilePair(a: "a", b: "b", size: size) } }
        if two {
            s.chosen = ["mac", "t7"]; s.analyzed = [mac, t7]
            s.pairs = [
                DupPair(id: "1", dirA: "/Users/x/Movies/Footage/00_Inbox/2026-07-17_FX30", dirB: "/Volumes/T7/festival aftermovie", files: fp(99, 343_000_000)),
                DupPair(id: "2", dirA: "/Users/x/Movies/Music", dirB: "/Volumes/T7/music and sfx", files: fp(412, 9_000_000)),
                DupPair(id: "3", dirA: "/Users/x/Movies/Footage/00_Inbox/2026-04-22_Berlin_wedding_FX30", dirB: "/Volumes/T7/Footage/00_Inbox/2026-04-22_Berlin_wedding_FX30", files: fp(9, 330_000_000), selected: false),
            ]
        } else {
            s.chosen = ["t7"]; s.analyzed = [t7]
            s.pairs = [DupPair(id: "1", dirA: "/Volumes/T7/project 2026/January/footage/action", dirB: "/Volumes/T7/backup old/action", files: fp(14, 340_000_000))]
            s.categories = [
                Category(id: "side", symbol: "doc.on.doc.fill", title: "Preview and sidecar files", detail: "LRF/LRV (DJI and GoPro proxies), THM, SCR. DaVinci doesn't need them when the original is there.", files: Array(repeating: "x", count: 812), bytes: 31_400_000_000, removable: true),
                Category(id: "cache", symbol: "bolt.horizontal.circle.fill", title: "DaVinci cache and proxies", detail: "CacheClip, OptimizedMedia, ProxyMedia – can be re-rendered at any time.", files: ["x"], bytes: 18_200_000_000, removable: true),
                Category(id: "big", symbol: "film.stack.fill", title: "Large videos over 4 GB", detail: "Just for info: usually 40–60 % smaller with H.265. Compression comes in a later version.", files: Array(repeating: "x", count: 37), bytes: 312_000_000_000, removable: false),
            ]
            s.folders = [("/Volumes/T7/project 2026/March/footage", 168_000_000_000), ("/Volumes/T7/personal/travel/footage", 61_000_000_000)]
        }
        s.scanned = 48_211
        s.phase = .done
        return s
    }
}

struct CompactView: View {
    @EnvironmentObject var c: CompactState
    @State private var confirmSide: Int?
    @State private var confirmCat: CompactState.Category?

    var body: some View {
        VStack(spacing: 14) {
            diskBar
            switch c.phase {
            case .idle:
                VStack(spacing: 16) {
                    KeyIcon(symbol: "externaldrive.fill", size: 84)
                    Text(c.chosen.count == 2 ? "Compare two drives" : "Find space on a drive").font(Theme.ui(20, .semibold))
                    Text(c.chosen.count == 2
                         ? "Finds files that exist on both drives (same name, same size), sorted by folder."
                         : "Looks for duplicate files, proxy and sidecar files, DaVinci cache and very large videos.")
                        .font(Theme.ui(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 400)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).plate()
            case .scanning:
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("\(c.scanned.formatted()) files read …").font(Theme.mono(12)).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).plate()
            case .done, .working:
                results
                if !c.pairs.isEmpty { actionBar }
            }
        }
        .confirmationDialog(confirmSide.map { "Move \(c.selectedFiles) files on \(c.sideName($0)) to the Trash?" } ?? "",
                            isPresented: Binding(get: { confirmSide != nil }, set: { if !$0 { confirmSide = nil } })) {
            Button("Move to Trash", role: .destructive) { if let s = confirmSide { c.trashSide(s) } }
        } message: {
            Text("Each file is first compared with its counterpart: size plus samples at the start, middle and end. If anything differs, the file stays. The copy on \(confirmSide.map { c.sideName(1 - $0) } ?? "") is not touched.")
        }
        .confirmationDialog(confirmCat.map { "Move \($0.files.count) files (\(fmtBytes($0.bytes))) to the Trash?" } ?? "",
                            isPresented: Binding(get: { confirmCat != nil }, set: { if !$0 { confirmCat = nil } })) {
            Button("Move to Trash", role: .destructive) { if let k = confirmCat { c.trashCategory(k.id) } }
        } message: {
            Text(confirmCat?.detail ?? "")
        }
    }

    private var diskBar: some View {
        HStack(spacing: 8) {
            Text("DRIVES").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).padding(.trailing, 2)
            ForEach(c.disks) { d in
                Button { c.toggle(d.id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: d.id == "mac" ? "laptopcomputer" : "externaldrive.fill")
                        Text(d.name)
                    }
                }
                .buttonStyle(KeyButtonStyle(kind: c.chosen.contains(d.id) ? .accent : .plain))
            }
            Spacer()
            Button { c.analyze() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass.circle.fill")
                    Text(c.chosen.count == 2 ? "Compare" : "Analyze")
                }
            }
            .buttonStyle(KeyButtonStyle(kind: .accent, wide: true))
            .disabled(c.chosen.isEmpty || c.phase == .scanning || c.phase == .working)
        }
        .plate(14)
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(fmtBytes(c.savable)).font(Theme.ui(28, .bold))
                    Text(c.twoDisks ? "duplicated" : "can be saved").font(Theme.ui(15)).foregroundStyle(Theme.muted)
                    Spacer()
                    Text("\(c.scanned.formatted()) files checked").font(Theme.mono(11)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 4).padding(.top, 2)

                if !c.pairs.isEmpty {
                    section(c.twoDisks ? "On both drives" : "Duplicated on this drive")
                    ForEach($c.pairs) { $p in PairRow(p: $p) }
                }
                if !c.categories.isEmpty {
                    section("More ways to save space")
                    ForEach(c.categories) { k in categoryRow(k) }
                }
                if !c.folders.isEmpty {
                    section("Largest folders")
                    VStack(spacing: 6) {
                        ForEach(c.folders, id: \.path) { f in
                            HStack {
                                Text(c.relative(f.path)).font(Theme.mono(11)).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(fmtBytes(f.bytes)).font(Theme.mono(11, .semibold))
                                Button { c.reveal([f.path]) } label: { Image(systemName: "arrow.up.forward.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                    .plate(14)
                }
                if c.pairs.isEmpty && c.categories.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(c.twoDisks ? "No duplicate files found." : "Nothing obvious to save found.")
                    }
                    .font(Theme.ui(13)).frame(maxWidth: .infinity, alignment: .leading).plate(14)
                }
                if let m = c.message { Text(m).font(Theme.ui(12)).foregroundStyle(Theme.muted).padding(.horizontal, 4) }
            }
            .padding(.bottom, 2)
        }
        .scrollIndicators(.never)
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).padding(.horizontal, 4).padding(.top, 6)
    }

    private func categoryRow(_ k: CompactState.Category) -> some View {
        HStack(alignment: .top, spacing: 14) {
            KeyIcon(symbol: k.symbol, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(k.title).font(Theme.ui(14, .semibold))
                    Spacer()
                    Text("\(k.files.count) files · \(fmtBytes(k.bytes))").font(Theme.mono(11)).foregroundStyle(Theme.muted)
                }
                Text(k.detail).font(Theme.ui(12)).foregroundStyle(Theme.muted)
                HStack(spacing: 8) {
                    Button("Show") { c.reveal(k.files) }.buttonStyle(KeyButtonStyle(compact: true))
                    if k.removable {
                        Button("Move to Trash …") { confirmCat = k }
                            .buttonStyle(KeyButtonStyle(compact: true))
                            .disabled(c.phase == .working)
                    }
                }
                .padding(.top, 4)
            }
        }
        .plate(14)
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Text("SELECTION").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted)
            Text("\(c.selectedFiles) files · \(fmtBytes(c.selectedBytes))").font(Theme.mono(12, .semibold))
            Spacer()
            ForEach([0, 1], id: \.self) { side in
                Button { confirmSide = side } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash.circle.fill")
                        Text("Remove on \(c.sideName(side))")
                    }
                }
                .buttonStyle(KeyButtonStyle())
                .disabled(c.selectedFiles == 0 || c.phase == .working)
            }
        }
        .plate(14)
    }
}

struct PairRow: View {
    @EnvironmentObject var c: CompactState
    @Binding var p: CompactState.DupPair

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Button { p.selected.toggle() } label: {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy, design: .rounded))
                    .opacity(p.selected ? 1 : 0).frame(width: 14, height: 14)
            }
            .buttonStyle(KeyButtonStyle(kind: p.selected ? .accent : .plain, compact: true))

            VStack(alignment: .leading, spacing: 6) {
                line(0, p.dirA)
                line(1, p.dirB)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                Text(fmtBytes(p.bytes)).font(Theme.mono(13, .semibold))
                Text("\(p.files.count) files").font(Theme.mono(11)).foregroundStyle(Theme.muted)
            }
        }
        .plate(14)
        .opacity(p.selected ? 1 : 0.55)
    }

    private func line(_ side: Int, _ dir: String) -> some View {
        HStack(spacing: 8) {
            Text(c.twoDisks ? c.sideName(side) : "\(side + 1)")
                .font(Theme.ui(10, .bold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Theme.well))
                .overlay(Capsule().strokeBorder(Theme.plateEdge, lineWidth: 1))
            Text(c.relative(dir)).font(Theme.mono(11)).lineLimit(1).truncationMode(.middle)
            Button { c.reveal([dir]) } label: { Image(systemName: "arrow.up.forward.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(Theme.muted)
        }
    }
}
