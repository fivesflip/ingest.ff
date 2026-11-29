import Foundation

struct MediaFile {
    let url: URL
    let size: Int64
    let date: Date
    let hint: String          // custom folder name on the card, e.g. "wedding"
    var camera = ""
    var fpv = false
    var existsAt: String?     // path where the file already exists (same name + size)
}

struct IngestGroup: Identifiable {
    let id: String
    let date: String
    let camera: String
    let fpv: Bool
    var files: [MediaFile]
    var place = ""
    var topic: String
    var include = true

    var newFiles: [MediaFile] { files.filter { $0.existsAt == nil } }
    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
    var newBytes: Int64 { newFiles.reduce(0) { $0 + $1.size } }

    var folderName: String {
        [date, place, topic, camera].map(Self.clean).filter { !$0.isEmpty }.joined(separator: "_")
    }

    var tags: [String] {
        let p = place.trimmingCharacters(in: .whitespaces)
        return [camera, fpv ? "FPV" : "", p].filter { !$0.isEmpty }
    }

    /// "on T7", "on the Mac" – where the already existing files are.
    var whereText: String {
        let places = Set(files.compactMap { $0.existsAt.map(locationName) })
        return places.sorted().map { $0 == "Mac" ? "on the Mac" : "on \($0)" }.joined(separator: " and ")
    }

    static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: " ", with: "-")
    }
}

func locationName(_ path: String) -> String {
    let c = path.split(separator: "/")
    return path.hasPrefix("/Volumes/") && c.count > 1 ? String(c[1]) : "Mac"
}

enum CardScanner {
    static let mediaExt: Set<String> = ["mp4", "mov", "mts", "mxf", "insv", "braw", "arw", "orf", "raf",
                                        "dng", "cr3", "nef", "rw2", "jpg", "jpeg", "heic", "wav"]
    static let sidecarExt: Set<String> = ["xml", "lrf", "lrv", "thm", "scr"]
    static let skipDirs: Set<String> = ["THMBNL", "MISC", "AVF_INFO", "AVF_ESCP", "DATABASE", "GENERAL",
                                        "SUB", "TAKE", "ALBM", "System Volume Information",
                                        "TRASH", "FALSE TAKE", "F6_SETTINGS"]   // Zoom recorder: trash & discarded takes
    /// FX6 writes "Sub"/"Thmbnl" in mixed case – compare case-insensitively.
    static let skipDirsUpper = Set(skipDirs.map { $0.uppercased() })
    private static let stdDir = try! NSRegularExpression(
        pattern: "^(DCIM|PRIVATE|M4ROOT|CLIP|DJI_\\d{3}|XDROOT|Clip|\\d{3}[A-Z0-9_]{5}|AVCHD|BDMV|STREAM)$")

    /// Cached per mounted volume (path + volume UUID): the CC page asks every 2 s, and the audio-card check
    /// walks folders – on a big external drive that is real disk work.
    static func isCard(_ vol: URL) -> Bool {
        let uuid = (try? vol.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString ?? ""
        let key = vol.path + "#" + uuid
        cardLock.lock(); let hit = cardCache[key]; cardLock.unlock()
        if let hit { return hit }
        let r = isVideoCard(vol) || isAudioCard(vol)
        cardLock.lock(); cardCache[key] = r; cardLock.unlock()
        return r
    }
    nonisolated(unsafe) private static var cardCache: [String: Bool] = [:]
    private static let cardLock = NSLock()

    static func isVideoCard(_ vol: URL) -> Bool {
        // M4ROOT directly in the root folder: FX3 with CFexpress Type A. XDROOT: FX6/FX9 (XAVC in MXF)
        ["DCIM", "PRIVATE/M4ROOT", "M4ROOT", "XDROOT"].contains {
            FileManager.default.fileExists(atPath: vol.appendingPathComponent($0).path)
        }
    }

    /// Audio card (Zoom F6 & co.): name contains "F6"/"ZOOM", or a small card with WAVs in the top levels.
    static func isAudioCard(_ vol: URL) -> Bool {
        if isVideoCard(vol) { return false }
        let name = vol.lastPathComponent.uppercased()
        if name.contains("F6") || name.contains("ZOOM") { return true }
        let cap = (try? vol.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity ?? .max
        guard cap < 600_000_000_000 else { return false }
        let fm = FileManager.default
        var level = [vol]
        for _ in 0..<3 {
            var next: [URL] = []
            for dir in level {
                let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                         options: [.skipsHiddenFiles])) ?? []
                if items.contains(where: { $0.pathExtension.lowercased() == "wav" }) { return true }
                next += items.prefix(40).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            }
            level = next
        }
        return false
    }

    static func scan(_ vol: URL) -> [MediaFile] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let e = FileManager.default.enumerator(at: vol, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var out: [MediaFile] = []
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if skipDirsUpper.contains(u.lastPathComponent.uppercased()) { e.skipDescendants() }
                continue
            }
            guard mediaExt.contains(u.pathExtension.lowercased()), let s = v?.fileSize, s > 20_000 else { continue }
            out.append(MediaFile(url: u, size: Int64(s), date: v?.contentModificationDate ?? Date(),
                                 hint: hint(u, volume: vol)))
        }
        return out
    }

    /// Last user-created folder in the path (not a camera default folder).
    static func hint(_ url: URL, volume: URL) -> String {
        let rel = url.deletingLastPathComponent().path.dropFirst(volume.path.count)
        let custom = rel.split(separator: "/").map(String.init).filter {
            stdDir.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) == nil
        }
        return custom.last ?? ""
    }

    static func group(_ files: [MediaFile]) -> [IngestGroup] {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        var dict: [String: IngestGroup] = [:]
        for f in files {
            let d = df.string(from: f.date)
            let key = "\(d)|\(f.camera)|\(f.hint)"
            if dict[key] == nil {
                dict[key] = IngestGroup(id: key, date: d, camera: f.camera, fpv: f.fpv, files: [], topic: f.hint)
            }
            dict[key]!.files.append(f)
        }
        return dict.values.sorted { $0.id < $1.id }
    }

    /// Sidecar files (XML, LRF, THM …) that should go to the Trash together with a clip.
    static func sidecars(for files: [URL], card: URL) -> [URL] {
        let fm = FileManager.default
        var listing: [URL: [URL]] = [:]
        var out = Set<URL>()
        for f in files {
            let dir = f.deletingLastPathComponent()
            if listing[dir] == nil { listing[dir] = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] }
            let stem = f.deletingPathExtension().lastPathComponent.uppercased()
            for u in listing[dir]! where u != f && sidecarExt.contains(u.pathExtension.lowercased())
                && u.deletingPathExtension().lastPathComponent.uppercased().hasPrefix(stem) {
                out.insert(u)
            }
            if stem.range(of: "^C\\d{4}$", options: .regularExpression) != nil {
                for root in ["PRIVATE/M4ROOT", "M4ROOT"].map({ card.appendingPathComponent($0) }) {
                    for p in ["CLIP/\(stem)M01.XML", "THMBNL/\(stem)T01.JPG"] {
                        let u = root.appendingPathComponent(p)
                        if fm.fileExists(atPath: u.path) { out.insert(u) }
                    }
                }
            }
        }
        return Array(out)
    }
}

/// Detects the camera from path, file name and metadata (Sony XML, DJI encoder in the moov atom).
final class CameraDetector {
    private var sonyCache: [String: String] = [:]
    private let card: URL

    init(card: URL) { self.card = card }

    func detect(_ f: inout MediaFile) {
        let p = f.url.path, name = f.url.lastPathComponent.uppercased(), ext = f.url.pathExtension.lowercased()
        if p.contains("/M4ROOT/") || p.contains("/XDROOT/") || name.range(of: "^C\\d{4}\\.MP4$", options: .regularExpression) != nil {
            f.camera = sony(f.url)
        } else if name.hasPrefix("DJI_") {
            (f.camera, f.fpv) = Self.dji(f.url)
        } else if name.hasPrefix("DSCF") || ext == "raf" {
            f.camera = "Fuji"
        } else if ext == "orf" || p.contains("OLYMP") {
            f.camera = "Olympus"
        } else if name.hasPrefix("GX") || name.hasPrefix("GH") || name.hasPrefix("GOPR") {
            f.camera = "GoPro"
        } else if ext == "insv" {
            f.camera = "Insta360"
        } else if name.hasPrefix("DSC") || ext == "arw" {
            f.camera = "Sony"
        }
    }

    private func sony(_ url: URL) -> String {
        let dir = url.deletingLastPathComponent().path
        if let c = sonyCache[dir] { return c }
        let fm = FileManager.default
        var model = "Sony"
        for d in [dir, card.appendingPathComponent("PRIVATE/M4ROOT/CLIP").path, card.appendingPathComponent("M4ROOT/CLIP").path] {
            guard let xml = (try? fm.contentsOfDirectory(atPath: d))?.first(where: { $0.uppercased().hasSuffix(".XML") }),
                  let s = try? String(contentsOfFile: d + "/" + xml, encoding: .utf8),
                  let r = s.range(of: "modelName=\"[^\"]+\"", options: .regularExpression) else { continue }
            model = String(s[r].dropFirst(11).dropLast())
                .replacingOccurrences(of: "ILME-", with: "").replacingOccurrences(of: "ILCE-", with: "")
            break
        }
        sonyCache[dir] = model
        return model
    }

    static func dji(_ url: URL) -> (String, Bool) {
        guard let moov = moovAtom(url) else { return ("DJI", false) }
        if let r = moov.range(of: Data("OsmoAction".utf8)) {
            let n = moov[r.upperBound...].first ?? 0
            return ((0x30...0x39).contains(n) ? "Action \(Character(UnicodeScalar(n)))" : "Action", false)
        }
        let patterns: [(String, String, Bool)] = [("O4P", "O4", true), ("DJI O4", "O4", true), ("DJI O3", "O3", true),
                                                  ("Avata", "Avata", true), ("Mavic", "Drone", false),
                                                  ("DJI Mini", "Drone", false), ("DJI Air", "Drone", false)]
        for (p, cam, fpv) in patterns where moov.range(of: Data(p.utf8)) != nil { return (cam, fpv) }
        return ("DJI", false)
    }

    /// Reads the moov atom (it holds the encoder name), whether it sits at the start or the end.
    static func moovAtom(_ url: URL) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        var off: UInt64 = 0
        while off + 8 <= end {
            try? h.seek(toOffset: off)
            guard let hd = try? h.read(upToCount: 16), hd.count >= 8 else { return nil }
            var size = hd[0..<4].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            var hdr: UInt64 = 8
            if size == 1, hd.count >= 16 { size = hd[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }; hdr = 16 }
            if size == 0 { size = end - off }
            if size < hdr { return nil }
            if String(decoding: hd[4..<8], as: UTF8.self) == "moov" {
                try? h.seek(toOffset: off)
                return try? h.read(upToCount: Int(min(size, 64 << 20)))
            }
            off += size
        }
        return nil
    }
}

/// Index of all media files in the library (name + size), cached per location –
/// so ingest knows what is on an external drive even while it is unplugged.
enum LibraryIndex {
    static let cacheDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ingest/index")

    static func key(_ name: String, _ size: Int64) -> String { "\(name.uppercased())|\(size)" }

    static func scan(_ root: URL) -> [String: String] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [:] }
        var out: [String: String] = [:]
        for case let u as URL in e {
            let v = try? u.resourceValues(forKeys: Set(keys))
            if v?.isDirectory == true {
                if ["Library", "System Volume Information", "Backups.backupdb"].contains(u.lastPathComponent) { e.skipDescendants() }
                continue
            }
            guard CardScanner.mediaExt.contains(u.pathExtension.lowercased()), let s = v?.fileSize else { continue }
            out[key(u.lastPathComponent, Int64(s))] = u.path
        }
        return out
    }

    static func cacheURL(_ root: URL) -> URL {
        cacheDir.appendingPathComponent(root.path.replacingOccurrences(of: "/", with: "_") + ".tsv")
    }

    static func save(_ idx: [String: String], root: URL) {
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let body = "# \(root.path)\n" + idx.map { "\($0.key)\t\($0.value)" }.joined(separator: "\n")
        try? body.write(to: cacheURL(root), atomically: true, encoding: .utf8)
    }

    static func loadAll() -> [String: [String: String]] {
        var all: [String: [String: String]] = [:]
        for u in (try? FileManager.default.contentsOfDirectory(at: cacheDir, includingPropertiesForKeys: nil)) ?? [] {
            guard let s = try? String(contentsOf: u, encoding: .utf8) else { continue }
            var lines = s.split(separator: "\n", omittingEmptySubsequences: true)
            guard let first = lines.first, first.hasPrefix("# ") else { continue }
            let root = String(first.dropFirst(2))
            lines.removeFirst()
            var idx: [String: String] = [:]
            for l in lines {
                let p = l.split(separator: "\t", maxSplits: 1)
                if p.count == 2 { idx[String(p[0])] = String(p[1]) }
            }
            all[root] = idx
        }
        return all
    }
}

enum FinderTags {
    static let colors = ["FPV": 7, "FPV?": 5, "Drone": 4, "FX30": 3, "Fuji": 2]
    private static let attr = "com.apple.metadata:_kMDItemUserTags"

    static func add(_ tags: [String], to url: URL) {
        var cur: [String] = []
        let len = getxattr(url.path, attr, nil, 0, 0, 0)
        if len > 0 {
            var buf = Data(count: len)
            _ = buf.withUnsafeMutableBytes { getxattr(url.path, attr, $0.baseAddress, len, 0, 0) }
            cur = (try? PropertyListSerialization.propertyList(from: buf, format: nil)) as? [String] ?? []
        }
        let have = Set(cur.map { $0.components(separatedBy: "\n")[0] })
        for t in tags where !have.contains(t) { cur.append(colors[t].map { "\(t)\n\($0)" } ?? t) }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: cur, format: .binary, options: 0) else { return }
        _ = data.withUnsafeBytes { setxattr(url.path, attr, $0.baseAddress, data.count, 0, 0) }
    }
}

final class CancelFlag: @unchecked Sendable {
    var cancelled = false
}

enum Copier {
    static let chunk = 16 << 20

    /// Copies via a .part file, so a half-written file never sits under the real name.
    /// Reading and writing overlap (one thread reads the next 16 MB block while the other writes),
    /// the page cache is bypassed and memory stays flat – important for big clips and NAS targets.
    static func copy(_ src: URL, to dst: URL, flag: CancelFlag, progress: (Int64) -> Void) throws {
        let fm = FileManager.default
        let tmp = dst.deletingLastPathComponent().appendingPathComponent(".\(dst.lastPathComponent).part")
        try? fm.removeItem(at: tmp)
        let rfd = open(src.path, O_RDONLY)
        guard rfd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(rfd) }
        let wfd = open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard wfd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        _ = fcntl(rfd, F_NOCACHE, 1)
        _ = fcntl(wfd, F_NOCACHE, 1)
        _ = fcntl(rfd, F_RDAHEAD, 1)

        // Two buffers: reader fills one while the writer drains the other.
        let bufs = [UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 4096),
                    UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 4096)]
        defer { bufs.forEach { $0.deallocate() } }
        let free = DispatchSemaphore(value: 2), filled = DispatchSemaphore(value: 0)
        // Shared between the two threads; the semaphores order every access.
        let lengths = UnsafeMutablePointer<Int>.allocate(capacity: 3)   // [0], [1] = block sizes, [2] = read error
        lengths.initialize(repeating: 0, count: 3)
        defer { lengths.deallocate() }
        let stop = CancelFlag()
        let reader = Thread {
            var i = 0
            while true {
                free.wait()
                if flag.cancelled || stop.cancelled { lengths[i] = 0; filled.signal(); return }
                let n = read(rfd, bufs[i], chunk)
                if n < 0 { lengths[2] = 1 }
                lengths[i] = max(0, n)
                filled.signal()
                if n <= 0 { return }
                i ^= 1
            }
        }
        reader.qualityOfService = .userInitiated
        reader.start()

        var failure: Error?
        var i = 0
        while true {
            filled.wait()
            let n = lengths[i]
            if n == 0 { break }
            if failure == nil {
                var off = 0
                while off < n {
                    let w = write(wfd, bufs[i] + off, n - off)
                    if w <= 0 { failure = CocoaError(.fileWriteUnknown); break }
                    off += w
                }
                if failure == nil { progress(Int64(n)) }
            }
            free.signal()
            i ^= 1
            if failure != nil || flag.cancelled { break }
        }
        // stop the reader (it may be waiting for a free buffer) and wait until it is gone
        stop.cancelled = true
        free.signal(); free.signal()
        while !reader.isFinished { usleep(1000) }
        let readError = lengths[2] != 0
        let closed = close(wfd)
        if flag.cancelled { try? fm.removeItem(at: tmp); throw CancellationError() }
        if let failure { try? fm.removeItem(at: tmp); throw failure }
        if readError || closed != 0 { try? fm.removeItem(at: tmp); throw CocoaError(readError ? .fileReadUnknown : .fileWriteUnknown) }
        if let m = (try? fm.attributesOfItem(atPath: src.path))?[.modificationDate] {
            try? fm.setAttributes([.modificationDate: m], ofItemAtPath: tmp.path)
        }
        try fm.moveItem(at: tmp, to: dst)
    }
}
