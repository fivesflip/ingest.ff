import SwiftUI
import AppKit
import UserNotifications

/// "CC" (Crowd Ctrl): ingest shoot-day cards straight into the project folder.
/// Every inserted card becomes its own job: detect, copy, verify size, eject.
/// Several cards (e.g. Zoom SD and a CFexpress) run at the same time.
/// Nothing is ever deleted from the cards.
///
/// Interview mode: F6 → 03_Audio/01_Interview/<Title>_Zoom (mono tracks in "Mono"),
///                 FX3 + FX6 → 02_Footage/01_Footage/<Title>_Cam, files prefixed FX3_/FX6_.
/// Footage mode:   each card → 02_Footage/01_Footage/<NN>_<Camera>[_<Title>]; audio → 03_Audio/01_Interview/<NN>_Zoom[_<Title>].
/// B-Roll mode:    each card → 02_Footage/02_B-Roll/<NN>_<Camera>[_<Title>]; audio → 03_Audio/03_SFX/<NN>_Zoom[_<Title>].
/// One number = one topic across Footage, B-Roll and audio. All cards of one run (cameras and Zoom)
/// share the number; folders differ by camera name. A new run = next free number;
/// "Link to existing …" picks an existing number instead.
enum CCMode: String, CaseIterable, Identifiable {
    case interview, footage, broll
    var id: String { rawValue }
    var label: String {
        switch self {
        case .interview: return "Interview"
        case .footage: return "Footage"
        case .broll: return "B-Roll"
        }
    }
    /// Footage and B-Roll: every card gets its own numbered folder.
    var numbered: Bool { self != .interview }
}

/// Proxies: none, the camera's own from the card, or rendered (ProRes Proxy via ffmpeg).
enum CCProxy: String, CaseIterable, Identifiable {
    case off, card, render
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off"
        case .card: return "From camera"
        case .render: return "Generate (ProRes)"
        }
    }
}

/// A camera or recorder of a preset. In interview mode every camera of the active preset is one slot.
/// `match` lists comma-separated tokens: model names (compared with the detected camera, e.g. "FX3", "ILCE-7SM3")
/// and file extensions (".mxf"). A model hit beats an extension hit.
struct CCKind: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var name: String          // used for folders and file prefixes: "FX3", "Zoom"
    var audio = false
    var media = ""            // shown in the UI: "CFexpress", "SD"
    var match = ""

    var label: String { media.isEmpty ? name : "\(media) · \(name)" }
    var suffix: String { CCPlan.cleanTitle(name) }
    var symbol: String { audio ? "waveform" : "video.fill" }
    private var tokens: [String] {
        match.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
    }
    /// 2 = model name matches, 1 = extension matches, 0 = no match.
    func score(model: String, ext: String) -> Int {
        let m = model.lowercased(), e = "." + ext.lowercased()
        if tokens.contains(where: { !$0.hasPrefix(".") && !m.isEmpty && (m == $0 || m.contains($0)) }) { return 2 }
        return tokens.contains(e) ? 1 : 0
    }

    static func == (a: CCKind, b: CCKind) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    /// Cameras of the active preset.
    static var allCases: [CCKind] { CCPresets.active.cams }
    static var videoCases: [CCKind] { allCases.filter { !$0.audio } }
}

/// A set of cameras for one kind of event, e.g. "Interview (FX3 + FX6 + Zoom)" or "Wedding".
struct CCPreset: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var name: String
    var cams: [CCKind]
}

/// Stored presets (UserDefaults, JSON). The first launch gets the standard preset.
enum CCPresets {
    static let key = "cc.presets"
    static let activeKey = "cc.preset"

    static let standard = CCPreset(id: "standard", name: "Interview · FX3 + FX6 + Zoom", cams: [
        CCKind(id: "fx3", name: "FX3", media: "CFexpress", match: "FX3, .mp4"),
        CCKind(id: "fx6", name: "FX6", media: "CFexpress", match: "FX6, .mxf"),
        CCKind(id: "zoom", name: "Zoom", audio: true, media: "F6", match: "F6, Zoom, .wav"),
    ])

    static var all: [CCPreset] {
        get {
            guard let d = UserDefaults.standard.data(forKey: key),
                  let p = try? JSONDecoder().decode([CCPreset].self, from: d), !p.isEmpty else { return [standard] }
            return p
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static var active: CCPreset {
        let id = UserDefaults.standard.string(forKey: activeKey)
        let a = all
        return a.first { $0.id == id } ?? a[0]
    }
}

/// Pure logic (no UI) so the app and the `--cc` command line behave the same.
enum CCPlan {
    /// Folder that holds the projects. Remembered as the parent of the last chosen project (also editable in Settings);
    /// on launch the most recently modified project in it is preselected.
    static var projectsRoot: URL? {
        get { UserDefaults.standard.string(forKey: "cc.projectsRoot").map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue?.path, forKey: "cc.projectsRoot") }
    }

    static let videoExt: Set<String> = ["mp4", "mov", "mxf", "braw", "mts"]

    /// „Interview Max Muster“ → „Interview_Max_Muster“
    static func cleanTitle(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .split(whereSeparator: \.isWhitespace).joined(separator: "_")
    }

    /// Most recently modified project folder in the projects folder.
    static func newestProject() -> URL? {
        guard let projectsRoot else { return nil }
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let dirs = (try? FileManager.default.contentsOfDirectory(at: projectsRoot, includingPropertiesForKeys: keys,
                                                                  options: [.skipsHiddenFiles])) ?? []
        return dirs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return da < db
            }
    }

    /// Subfolders, cached for a few seconds: the UI asks for them on every redraw, and on a NAS
    /// listing a folder can take long enough to freeze the window. `invalidateCache()` before decisions.
    static func subdirs(_ parent: URL) -> [URL] {
        let key = parent.standardizedFileURL.path
        cacheLock.lock()
        if let hit = dirCache[key] {
            let fresh = Date().timeIntervalSince(hit.at) < 5
            // On the main thread never wait for a slow disk: hand out the old listing and refresh in the background.
            if fresh || Thread.isMainThread {
                let refresh = !fresh && !refreshing.contains(key)
                if refresh { refreshing.insert(key) }
                cacheLock.unlock()
                if refresh {
                    DispatchQueue.global(qos: .utility).async {
                        let d = listDirs(parent)
                        cacheLock.lock(); dirCache[key] = (Date(), d); refreshing.remove(key); cacheLock.unlock()
                    }
                }
                return hit.dirs
            }
        }
        cacheLock.unlock()
        let dirs = listDirs(parent)
        cacheLock.lock(); dirCache[key] = (Date(), dirs); cacheLock.unlock()
        return dirs
    }

    private static func listDirs(_ parent: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    nonisolated(unsafe) private static var dirCache: [String: (at: Date, dirs: [URL])] = [:]
    nonisolated(unsafe) private static var refreshing: Set<String> = []
    private static let cacheLock = NSLock()
    static func invalidateCache() { cacheLock.lock(); dirCache = [:]; cacheLock.unlock() }

    /// First subfolder whose name contains `keyword` – otherwise `fallback` (created when copying).
    static func sub(_ parent: URL, _ keyword: String, fallback: String) -> URL {
        subdirs(parent).first { $0.lastPathComponent.localizedCaseInsensitiveContains(keyword) }
            ?? parent.appendingPathComponent(fallback)
    }

    static func footage(_ p: URL) -> URL { sub(p, "Footage", fallback: "02_Footage") }
    static func audio(_ p: URL) -> URL { sub(p, "Audio", fallback: "03_Audio") }
    /// Proxys liegen als Unterordner direkt beim Footage: <Titel>_Cam/Proxy, 01_FX3_Stadion/Proxy …
    static var proxyFolder: String { ProxyRender.folderName }

    /// Interview-Ziel je Platz.
    static func dest(_ kind: CCKind, project: URL, title: String) -> URL {
        let t = cleanTitle(title)
        return kind.audio
            ? sub(audio(project), "Interview", fallback: "01_Interview").appendingPathComponent("\(t)_\(kind.suffix)")
            : sub(footage(project), "Footage", fallback: "01_Footage").appendingPathComponent("\(t)_Cam")
    }

    /// B-Roll-Elternordner: Video → 02_Footage/02_B-Roll, Ton → 03_Audio/03_SFX.
    static func brollParent(audio isAudio: Bool, project: URL) -> URL {
        isAudio ? sub(audio(project), "SFX", fallback: "03_SFX") : sub(footage(project), "B-Roll", fallback: "02_B-Roll")
    }

    /// Parent folder of the numbered folders per mode.
    static func numberedParent(_ mode: CCMode, audio isAudio: Bool, project: URL) -> URL {
        switch mode {
        case .broll: return brollParent(audio: isAudio, project: project)
        default:
            return isAudio ? sub(audio(project), "Interview", fallback: "01_Interview")
                           : sub(footage(project), "Footage", fallback: "01_Footage")
        }
    }

    /// All folders sharing one number pool: 01_Footage, 02_B-Roll, 01_Interview, 03_SFX.
    static func numberPool(project: URL) -> [URL] {
        [false, true].flatMap { a in [CCMode.footage, .broll].map { numberedParent($0, audio: a, project: project) } }
    }

    struct Group: Identifiable, Hashable { let number: Int; let name: String; let place: String; var id: String { place + name } }

    /// One entry per number: all folders sharing it (cameras, audio) summarized as one topic.
    struct Topic: Identifiable {
        let number: Int
        let titles: [String]     // e.g. ["Stadium"]
        let sources: [String]    // e.g. ["FX3", "FX6", "Zoom"]
        let places: [String]     // e.g. ["B-Roll", "SFX"]
        var id: Int { number }
        var menuTitle: String {
            let t = titles.isEmpty ? "untitled" : titles.joined(separator: " / ")
            return String(format: "%02d  ", number) + t + "   —   " + sources.joined(separator: ", ") + "  (" + places.joined(separator: ", ") + ")"
        }
    }

    /// Groups folders by number, newest number first. "03_FX6-B_Stadium" → camera "FX6", title "Stadium".
    static func topics(_ groups: [Group]) -> [Topic] {
        func uniq(_ a: [String]) -> [String] { a.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
        return Dictionary(grouping: groups, by: \.number).map { n, gs in
            var titles: [String] = [], sources: [String] = []
            for g in gs {
                var parts = g.name.split(separator: "_").map(String.init)
                if !parts.isEmpty { parts.removeFirst() }                       // number
                if let cam = parts.first {
                    sources.append(cam.replacingOccurrences(of: "-[A-Z]$", with: "", options: .regularExpression))
                    parts.removeFirst()
                }
                let t = parts.joined(separator: " ")
                if !t.isEmpty { titles.append(t) }
            }
            return Topic(number: n, titles: uniq(titles), sources: uniq(sources), places: uniq(gs.map(\.place)))
        }
        .sorted { $0.number > $1.number }
    }

    /// All numbered folders in Footage, B-Roll and audio (for "Link to existing …").
    static func numberedGroups(project: URL) -> [Group] {
        numberPool(project: project).flatMap { parent in
            subdirs(parent).compactMap { d in
                number(d.lastPathComponent).map { Group(number: $0, name: d.lastPathComponent,
                                                place: parent.lastPathComponent.replacingOccurrences(of: "^\\d+_", with: "", options: .regularExpression)) }
            }
        }
        .sorted { ($0.number, $0.place) < ($1.number, $1.place) }
    }

    /// Next free number across all four folders.
    static func nextNumber(project: URL, reserved: Set<Int>) -> Int {
        let used = numberPool(project: project).flatMap(subdirs).compactMap { number($0.lastPathComponent) }
        return (Set(used).union(reserved).max() ?? 0) + 1
    }

    /// Best-matching camera of the preset for a file (model name first, then extension); nil if none fits.
    static func camera(_ f: MediaFile, in cams: [CCKind] = CCKind.videoCases) -> CCKind? {
        let ext = f.url.pathExtension
        return cams.map { ($0, $0.score(model: f.camera, ext: ext)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }

    /// The F6 writes a stereo mix (…_TrL_R.WAV) and mono tracks (…_Tr1.WAV …) per take: mono goes into "Mono".
    static func isMonoTrack(_ url: URL) -> Bool {
        url.lastPathComponent.range(of: "_Tr\\d+\\.wav$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Reading a card

    struct CardScan {
        var audio = false
        var files: [MediaFile] = []
        var proxies: [MediaFile] = []
        var camera = ""          // „FX3“, „FX6“, „Zoom“, „Fuji“ …
        var camKind: CCKind?     // matching camera of the active preset (nil = not in the preset)
        var signature = ""
        var bytes: Int64 { (files + proxies).reduce(0) { $0 + $1.size } }
    }

    /// Sony camera proxies (FX3: PRIVATE/M4ROOT/SUB or M4ROOT/SUB on CFexpress A, FX6: XDROOT/Sub).
    static func proxyFiles(_ vol: URL) -> [MediaFile] {
        let fm = FileManager.default
        return ["PRIVATE/M4ROOT/SUB", "M4ROOT/SUB", "XDROOT/Sub"].flatMap { rel -> [MediaFile] in
            let dir = vol.appendingPathComponent(rel)
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                                                     options: [.skipsHiddenFiles])) ?? []
            return items.filter { videoExt.contains($0.pathExtension.lowercased()) }.compactMap { u in
                let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                guard let s = v?.fileSize else { return nil }
                return MediaFile(url: u, size: Int64(s), date: v?.contentModificationDate ?? Date(), hint: "")
            }
        }
        .sorted { $0.url.path < $1.url.path }
    }

    static func scan(_ vol: URL, mode: CCMode, proxies withProxies: Bool) -> CardScan {
        var s = CardScan()
        s.audio = CardScanner.isAudioCard(vol)
        var files = CardScanner.scan(vol).filter {
            let ext = $0.url.pathExtension.lowercased()
            if s.audio { return ext == "wav" }
            // Interview: nur Clips. B-Roll: alles an Medien (auch Fotos), aber keine Sidecars wie XML.
            return mode == .interview ? videoExt.contains(ext) : ext != "wav"
        }
        let det = CameraDetector(card: vol)
        for i in files.indices {
            det.detect(&files[i])
            let ext = files[i].url.pathExtension.lowercased()
            if ext == "mxf", files[i].camera.isEmpty || files[i].camera == "Sony" { files[i].camera = "FX6" }
            // „ILME-FX6V“ / „FX6VK“ → „FX6“, „FX30“ bleibt
            if let r = files[i].camera.range(of: "^FX\\d+(?=V)", options: .regularExpression) { files[i].camera = String(files[i].camera[r]) }
        }
        s.files = files.sorted { $0.url.path < $1.url.path }
        if withProxies, !s.audio { s.proxies = proxyFiles(vol) }
        if s.audio {
            let audioCams = CCKind.allCases.filter(\.audio)
            s.camKind = audioCams.first { $0.score(model: vol.lastPathComponent, ext: "") == 2 } ?? audioCams.first
            s.camera = s.camKind?.name ?? "Audio"
        } else if let k = Dictionary(grouping: s.files.compactMap { camera($0) }, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            // most common preset camera on the card
            s.camKind = k
            s.camera = k.name
        } else {
            // most common camera on the card
            let counts = Dictionary(grouping: s.files.map { $0.camera.isEmpty ? "Cam" : $0.camera }, by: { $0 }).mapValues(\.count)
            s.camera = counts.max { $0.value < $1.value }?.key ?? "Cam"
        }
        let uuid = (try? vol.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString ?? ""
        s.signature = uuid + "#" + s.files.map { "\($0.url.lastPathComponent)|\($0.size)" }.joined(separator: ";")
        return s
    }

    // MARK: Ziel bestimmen

    enum Assignment: Equatable { case slot(CCKind), duplicate(CCKind) }

    /// Interview: which slot does the card get? `taken` = slots currently copying.
    /// Interview slot of a card: its preset camera, or an ad-hoc one named after the detected camera.
    static func slotKind(_ s: CardScan) -> CCKind {
        s.camKind ?? CCKind(id: "adhoc-" + s.camera, name: s.camera.isEmpty ? (s.audio ? "Audio" : "Cam") : s.camera, audio: s.audio)
    }

    static func assign(_ s: CardScan, done: [CCKind: String], taken: Set<CCKind> = []) -> Assignment {
        if let k = done.first(where: { $0.value == s.signature })?.key { return .duplicate(k) }
        return .slot(slotKind(s))
    }

    struct BrollTarget { var dir: URL; var number: Int; var allThere: Bool }

    /// Footage/B-Roll: if files of this card already sit in a numbered folder, that folder is reused
    /// (copy the rest); otherwise `link` (an existing number) or the next free number
    /// across all folders.
    /// `taken`: folders another card already uses in this run – a second card of the same camera becomes "FX3-B".
    static func brollTarget(_ s: CardScan, mode: CCMode = .broll, project: URL, title: String,
                            reserved: Set<Int>, link: Int? = nil, taken: Set<String> = [], resume: Bool = true) -> BrollTarget {
        let parent = numberedParent(mode, audio: s.audio, project: project)
        let fm = FileManager.default
        let mine = Set(s.files.map { "\($0.url.lastPathComponent.uppercased())|\($0.size)" })
        for d in subdirs(parent) where resume {
            guard let n = number(d.lastPathComponent) else { continue }
            var hits = 0
            if let e = fm.enumerator(at: d, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
                for case let u as URL in e {
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? -1
                    if mine.contains("\(u.lastPathComponent.uppercased())|\(sz)") { hits += 1 }
                }
            }
            if hits > 0 { return BrollTarget(dir: d, number: n, allThere: hits >= mine.count) }
        }
        let n = link ?? nextNumber(project: project, reserved: reserved)
        let t = cleanTitle(title)
        func name(_ cam: String) -> String { [String(format: "%02d", n), cam, t].filter { !$0.isEmpty }.joined(separator: "_") }
        let cam = cleanTitle(s.camera)
        var dir = parent.appendingPathComponent(name(cam))
        for letter in "BCDEFGH" where taken.contains(dir.path) {
            dir = parent.appendingPathComponent(name("\(cam)-\(letter)"))
        }
        return BrollTarget(dir: dir, number: n, allThere: false)
    }

    /// Leading number of a folder ("03_FX3_Stadium" → 3).
    static func number(_ name: String) -> Int? {
        guard let r = name.range(of: "^\\d+(?=_)", options: .regularExpression) else { return nil }
        return Int(name[r])
    }

    // MARK: Kopieren

    struct Item { let src: MediaFile; let dir: URL; let name: String }

    /// What goes where: mono tracks into "Mono", interview clips prefixed FX3_/FX6_, proxies into <folder>/Proxy.
    /// Interview: the biggest file of a card is the full interview, everything else is B-roll.
    /// Audio cards are split per take (stereo mix + its mono tracks): the biggest take is the interview.
    /// A card with a single clip/take is all interview.
    static func splitInterview(_ s: CardScan) -> (main: [MediaFile], rest: [MediaFile]) {
        guard !s.files.isEmpty else { return ([], []) }
        if s.audio {
            let take = takeName
            let takes = Dictionary(grouping: s.files, by: take)
            guard let big = takes.max(by: { $0.value.reduce(0) { $0 + $1.size } < $1.value.reduce(0) { $0 + $1.size } })?.key else { return (s.files, []) }
            return (s.files.filter { take($0) == big }, s.files.filter { take($0) != big })
        }
        let clips = s.files.filter { videoExt.contains($0.url.pathExtension.lowercased()) }
        guard let big = clips.max(by: { $0.size < $1.size }) else { return (s.files, []) }
        return ([big], s.files.filter { $0.url != big.url })
    }

    /// Audio take of a file: "ZOOM0001_TrL_R.WAV" / "ZOOM0001_Tr1.WAV" → "ZOOM0001".
    static func takeName(_ f: MediaFile) -> String {
        f.url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_Tr(L_R|\\d+|[A-Z]?)$", with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Several interviews: what can be assigned on its own – a clip, or an audio take (stereo mix + mono tracks).
    struct Unit: Identifiable, Hashable {
        let id: String; let files: [MediaFile]; let size: Int64; let date: Date
        static func == (a: Unit, b: Unit) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    /// Units of a card in recording order.
    static func units(_ s: CardScan) -> [Unit] {
        Dictionary(grouping: s.files) { s.audio ? takeName($0) : $0.url.lastPathComponent }
            .map { k, fs in Unit(id: k, files: fs.sorted { $0.url.path < $1.url.path }, size: fs.reduce(0) { $0 + $1.size },
                                 date: fs.map(\.date).min() ?? .distantPast) }
            .sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// Several interviews, each in its own project. Choice per unit: `t * 2` = interview of target t,
    /// `t * 2 + 1` = B-roll of target t, -1 = don't copy.
    /// Suggestion: the `n` biggest units are the interviews in recording order (first recorded → first target),
    /// everything else is B-roll of the interview recorded closest in time.
    static func defaultPick(_ us: [Unit], targets n: Int) -> [String: Int] {
        let big = us.sorted { $0.size > $1.size }.prefix(n).sorted { ($0.date, $0.id) < ($1.date, $1.id) }
        var r: [String: Int] = [:]
        for (t, u) in big.enumerated() { r[u.id] = t * 2 }
        for u in us where r[u.id] == nil {
            let near = big.enumerated().min { abs($0.element.date.timeIntervalSince(u.date)) < abs($1.element.date.timeIntervalSince(u.date)) }?.offset ?? 0
            r[u.id] = near * 2 + 1
        }
        return r
    }

    /// One piece of a card's copy plan: these files go to `base` (interview or B-roll) in `project`.
    struct Part { let files: [MediaFile]; let base: URL; let mode: CCMode; let project: URL }

    /// A scan restricted to some files (for the B-roll part of an interview card).
    static func subset(_ s: CardScan, _ files: [MediaFile]) -> CardScan {
        var r = s
        r.files = files
        let stems = Set(files.map { $0.url.deletingPathExtension().lastPathComponent.uppercased() })
        r.proxies = s.proxies.filter { p in let st = p.url.deletingPathExtension().lastPathComponent.uppercased(); return stems.contains { st.hasPrefix($0) } }
        return r
    }

    /// Interview: main files go to `base` (prefixed FX3_/FX6_), the rest to `restBase` (B-roll, unprefixed).
    static func items(_ s: CardScan, mode: CCMode, base: URL, restBase: URL?, project: URL) -> [Item] {
        guard mode == .interview, let restBase else { return items(s, mode: mode, base: base, project: project) }
        let (main, rest) = splitInterview(s)
        return items(subset(s, main), mode: .interview, base: base, project: project)
             + items(subset(s, rest), mode: .broll, base: restBase, project: project)
    }

    static func items(_ s: CardScan, mode: CCMode, base: URL, project: URL) -> [Item] {
        func name(_ u: URL) -> String {
            mode == .interview && !s.audio ? "\(slotKind(s).suffix)_\(u.lastPathComponent)" : u.lastPathComponent
        }
        func clipName(_ f: MediaFile) -> String {
            guard mode == .interview, !s.audio, let k = camera(f) else { return name(f.url) }
            return "\(k.suffix)_\(f.url.lastPathComponent)"
        }
        let proxyDir = base.appendingPathComponent(proxyFolder)
        return s.files.map { f in
            Item(src: f, dir: s.audio && isMonoTrack(f.url) ? base.appendingPathComponent("Mono") : base, name: clipName(f))
        } + s.proxies.map { p in
            // Proxies are always MP4 – the prefix comes from the card's camera, not the file type.
            Item(src: p, dir: proxyDir, name: mode == .interview ? "\(slotKind(s).suffix)_\(p.url.lastPathComponent)" : p.url.lastPathComponent)
        }
    }

    /// Proxy-Ziel eines kopierten Clips (nur Video, keine Fotos/Ton, keine Kamera-Proxys).
    static func proxyTarget(_ it: Item, dst: URL, base: URL, project: URL) -> URL? {
        guard videoExt.contains(dst.pathExtension.lowercased()), it.dir.lastPathComponent != proxyFolder else { return nil }
        return ProxyRender.target(for: dst, in: it.dir.appendingPathComponent(proxyFolder))
    }

    /// Which camera is this card? Looks at a few clips only (fast), matched against the active preset.
    static func quickCamera(_ vol: URL) -> String {
        if CardScanner.isAudioCard(vol) {
            let audioCams = CCKind.allCases.filter(\.audio)
            return (audioCams.first { $0.score(model: vol.lastPathComponent, ext: "") == 2 } ?? audioCams.first)?.name ?? "Audio"
        }
        var files = Array(CardScanner.scan(vol).filter { !$0.url.pathExtension.lowercased().hasPrefix("x") }.prefix(6))
        guard !files.isEmpty else { return "empty" }
        let det = CameraDetector(card: vol)
        for i in files.indices {
            det.detect(&files[i])
            if files[i].url.pathExtension.lowercased() == "mxf", files[i].camera.isEmpty || files[i].camera == "Sony" { files[i].camera = "FX6" }
            if let r = files[i].camera.range(of: "^FX\\d+(?=V)", options: .regularExpression) { files[i].camera = String(files[i].camera[r]) }
        }
        if let k = Dictionary(grouping: files.compactMap { camera($0) }, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key {
            return k.name
        }
        let names = files.map(\.camera).filter { !$0.isEmpty }
        return Dictionary(grouping: names, by: { $0 }).max { $0.value.count < $1.value.count }?.key ?? "unknown camera"
    }

    // MARK: New project

    /// Folder used as template for new projects (copied as a whole). Unset → built-in folder structure.
    static let templateKey = "cc.templateFolder"
    static var templateFolder: URL? {
        guard let p = UserDefaults.standard.string(forKey: templateKey), !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p)
    }

    /// Built-in structure (same layout the CC page writes into).
    static let defaultTemplate = [
        "01_Projects/After_Effects", "01_Projects/Davinci_Resolve", "01_Projects/Premiere Pro",
        "02_Footage/01_Footage", "02_Footage/02_B-Roll", "02_Footage/Ingame Footage", "02_Footage/Pre-Renders",
        "03_Audio/01_Interview", "03_Audio/02_Voiceovers", "03_Audio/03_SFX", "03_Audio/Music",
        "04_Graphics/After_Effects", "04_Graphics/Illustrator", "04_Graphics/PNGs", "04_Graphics/Photoshop",
        "05_Proxies", "06_Exports/01_Final", "06_Exports/02_Draft",
    ]

    /// Creates `<parent>/<name>` from the template folder (or the built-in structure). Never overwrites.
    static func createProject(named raw: String, in parent: URL) throws -> URL {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !name.isEmpty, !name.hasPrefix(".") else { throw CocoaError(.fileWriteInvalidFileName) }
        let dst = parent.appendingPathComponent(name)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: dst.path) else { throw CocoaError(.fileWriteFileExists) }
        if let t = templateFolder, fm.fileExists(atPath: t.path) {
            try fm.copyItem(at: t, to: dst)
            // drop Finder clutter the template may carry
            if let e = fm.enumerator(at: dst, includingPropertiesForKeys: nil) {
                for case let u as URL in e where u.lastPathComponent == ".DS_Store" { try? fm.removeItem(at: u) }
            }
        } else {
            for rel in defaultTemplate {
                try fm.createDirectory(at: dst.appendingPathComponent(rel), withIntermediateDirectories: true)
            }
        }
        return dst
    }

    // MARK: Overview

    /// What is already in the project, grouped by folder number (numbered folders first, then the rest).
    static func overview(project: URL) -> [CCState.OverviewRow] {
        let places: [(String, URL)] = [("Footage", numberedParent(.footage, audio: false, project: project)),
                                       ("B-Roll", numberedParent(.broll, audio: false, project: project)),
                                       ("Interview audio", numberedParent(.footage, audio: true, project: project)),
                                       ("SFX", numberedParent(.broll, audio: true, project: project))]
        let fm = FileManager.default
        let proxy = proxyFolder.uppercased()
        var byNumber: [Int: [CCState.OverviewEntry]] = [:]
        var loose: [CCState.OverviewEntry] = []
        for (place, parent) in places {
            for d in subdirs(parent) {
                var files = 0, bytes: Int64 = 0
                if let e = fm.enumerator(at: d, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let u as URL in e {
                        if u.lastPathComponent.uppercased() == proxy { e.skipDescendants(); continue }
                        guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
                        files += 1; bytes += Int64(v.fileSize ?? 0)
                    }
                }
                let entry = CCState.OverviewEntry(place: place, name: d.lastPathComponent, files: files, bytes: bytes)
                if let n = number(d.lastPathComponent) { byNumber[n, default: []].append(entry) } else if files > 0 { loose.append(entry) }
            }
        }
        var rows = byNumber.keys.sorted().map { CCState.OverviewRow(number: $0, entries: byNumber[$0]!) }
        if !loose.isEmpty { rows.append(CCState.OverviewRow(number: nil, entries: loose)) }
        return rows
    }

    // MARK: Anti-Duplicate

    struct Duplicate { let file: MediaFile; let existing: URL }

    /// Key for matching: name without FX3_/FX6_ prefix (uppercased) + size.
    static func dupKey(_ name: String, _ size: Int64) -> String {
        var n = name.uppercased()
        if let r = n.range(of: "^FX\\d+_", options: .regularExpression) { n.removeSubrange(r) }
        return "\(n)|\(size)"
    }

    /// Clips of this card that already exist elsewhere in the project (02_Footage, 03_Audio) – except in the target folder.
    static func duplicates(_ s: CardScan, project: URL, base: URL, also other: URL? = nil, more: [URL] = []) -> [Duplicate] {
        let want = Dictionary(s.files.map { (dupKey($0.url.lastPathComponent, $0.size), $0) }, uniquingKeysWith: { a, _ in a })
        let fm = FileManager.default
        var found: [Duplicate] = []
        var seen: Set<String> = []
        let bases = ([base, other] + more.map { Optional($0) }).compactMap { $0?.standardizedFileURL.path }.map { $0 + "/" }
        for root in [footage(project), audio(project)] {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                let up = u.standardizedFileURL.path
                if bases.contains(where: { up.hasPrefix($0) }) { continue }
                guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true,
                      let sz = v.fileSize else { continue }
                let k = dupKey(u.lastPathComponent, Int64(sz))
                if let f = want[k], !seen.contains(k) { seen.insert(k); found.append(Duplicate(file: f, existing: u)) }
            }
        }
        return found
    }

    /// Without the duplicate clips (and without their camera proxies "<Clip>S03.MP4").
    static func withoutDuplicates(_ items: [Item], _ d: [Duplicate]) -> [Item] {
        let paths = Set(d.map(\.file.url.path))
        let stems = Set(d.map { $0.file.url.deletingPathExtension().lastPathComponent.uppercased() })
        return items.filter { it in
            if paths.contains(it.src.url.path) { return false }
            let st = it.src.url.deletingPathExtension().lastPathComponent.uppercased()
            return !stems.contains { st.hasPrefix($0) && st.count > $0.count }
        }
    }

    struct Result { var ok = 0; var skipped = 0; var failed: [String] = []; var bytes: Int64 = 0 }

    /// Copies via a .part file, then verifies the size. Same-size file at the destination → skipped;
    /// same name with a different size → the new file gets the card folder as prefix.
    /// `onFile` reports every finished (or already present) file at the destination – proxy rendering starts there.
    static func copy(_ items: [Item], flag: CancelFlag, progress: (Int64) -> Void,
                     onFile: (Item, URL) -> Void = { _, _ in }) -> Result {
        let fm = FileManager.default
        var r = Result()
        func size(_ u: URL) -> Int64? { (try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int64 }
        for it in items {
            if flag.cancelled { break }
            do { try fm.createDirectory(at: it.dir, withIntermediateDirectories: true) }
            catch { r.failed.append(it.name); continue }
            var dst = it.dir.appendingPathComponent(it.name)
            if let s = size(dst), s != it.src.size {
                dst = it.dir.appendingPathComponent("\(it.src.url.deletingLastPathComponent().lastPathComponent)_\(it.name)")
            }
            if size(dst) == it.src.size { r.skipped += 1; r.bytes += it.src.size; progress(it.src.size); onFile(it, dst); continue }
            do {
                if size(dst) != nil { throw CocoaError(.fileWriteFileExists) }
                try Copier.copy(it.src.url, to: dst, flag: flag) { r.bytes += $0; progress($0) }
                guard size(dst) == it.src.size else { throw CocoaError(.fileWriteUnknown) }
                r.ok += 1
                onFile(it, dst)
            } catch is CancellationError {
                break
            } catch {
                r.failed.append(it.name)
            }
        }
        return r
    }

    /// `Ingest --cc <projektordner> <titel> [--broll] [--proxies|--render-proxies] <karte> [<karte> …]` – gleiche Logik ohne Fenster.
    static func cli(_ args: [String]) {
        let mode: CCMode = args.contains("--broll") ? .broll : args.contains("--footage") ? .footage : .interview
        let link = args.first { $0.hasPrefix("--nr=") }.flatMap { Int($0.dropFirst(5)) }
        let render = args.contains("--render-proxies")
        let withProxies = args.contains("--proxies") && !render
        let rest = args.filter { !$0.hasPrefix("--") }
        guard rest.count >= 3 else { print("Ingest --cc <project folder> <title> [--footage|--broll] [--nr=<n>] [--proxies|--render-proxies] [--anti-dup [--only-new]] <card> …"); return }
        let project = URL(fileURLWithPath: rest[0]), title = rest[1]
        var done: [CCKind: String] = [:]
        var session = link            // one call = one run = one number
        var taken: Set<String> = []
        for path in rest.dropFirst(2) {
            let vol = URL(fileURLWithPath: path)
            let s = scan(vol, mode: mode, proxies: withProxies)
            let base: URL
            var restBase: URL?
            switch mode {
            case .interview:
                switch assign(s, done: done) {
                case .duplicate(let k), .slot(let k):
                    base = dest(k, project: project, title: title)
                    done[k] = s.signature
                }
                let extra = splitInterview(s).rest
                if !extra.isEmpty {
                    let t = brollTarget(subset(s, extra), mode: .broll, project: project, title: title, reserved: [], link: session, taken: taken)
                    session = session ?? t.number
                    taken.insert(t.dir.path)
                    restBase = t.dir
                }
            case .footage, .broll:
                let t = brollTarget(s, mode: mode, project: project, title: title, reserved: [], link: session, taken: taken)
                if t.allThere { print("\(vol.lastPathComponent): already in \(t.dir.lastPathComponent) – skipped"); continue }
                session = session ?? t.number
                taken.insert(t.dir.path)
                base = t.dir
            }
            var list = items(s, mode: mode, base: base, restBase: restBase, project: project)
            if args.contains("--anti-dup") {
                let d = duplicates(s, project: project, base: base, also: restBase)
                if !d.isEmpty {
                    print("  ⚠︎ \(d.count) clips already exist elsewhere, e.g. \(d[0].existing.path)")
                    if args.contains("--only-new") { list = withoutDuplicates(list, d) }
                }
            }
            var todo: [(URL, URL)] = []
            let r = copy(list, flag: CancelFlag(), progress: { _ in }) { it, dst in
                if render, let t = proxyTarget(it, dst: dst, base: base, project: project) { todo.append((dst, t)) }
            }
            print("\(vol.lastPathComponent) [\(s.camera)] → \(base.lastPathComponent)" + (restBase.map { " + B-roll " + $0.lastPathComponent } ?? "") + ": \(r.ok) copied, \(r.skipped) already there, \(r.failed.count) failed")
            for (src, t) in todo {
                let ok = ProxyRender.render(src, to: t, flag: CancelFlag())
                print("  Proxy \(t.lastPathComponent): \(ok ? "ok" : "FAILED")")
            }
        }
    }
}

@MainActor
final class CCState: ObservableObject {
    /// While CC is armed, the regular Ingest page leaves inserted cards alone.
    static var armedNow = false

    enum Phase { case reading, waiting, copying, done, failed }
    /// Answer to the duplicate warning.
    enum DupChoice { case all, onlyNew, skip }

    struct Job: Identifiable {
        let id = UUID()
        var volume: String
        var volumePath: String
        var kind: CCKind?          // interview slot
        var camera = ""
        var dest = ""              // relative to the project
        var restDest = ""          // interview: B-roll part of the card (relative), empty if none
        var count = 0
        var bytes: Int64 = 0
        var progress = 0.0
        var speed = ""
        var phase: Phase = .reading
        var signature = ""
        var number: Int?
        var note = ""
        var dupCount = 0           // clips that already exist elsewhere in the project
        var dupWhere = ""          // example folders (relative to the project)
        var proxyTotal = 0         // proxies to render
        var proxyDone = 0
        var proxyFailed = 0
        var proxyProgress = 0.0    // current clip
        var proxyPending: Int { proxyTotal - proxyDone - proxyFailed }
        // Several interviews: the card waits until its clips are assigned to people.
        var choosing = false
        var units: [CCPlan.Unit] = []
        var targets: [Target] = []
        var pick: [String: Int] = [:]
        var audio = false
        var dirs: [String] = []                 // absolute target folders (several interviews)
        var numbers: [UUID: Int] = [:]          // several interviews: B-roll number per interview (target id)
    }

    /// A card that is currently mounted.
    struct Connected: Identifiable {
        let path: String; let name: String; let audio: Bool
        var used: Int64 = 0; var total: Int64 = 0
        var camera = ""            // detected in the background, e.g. "FX3", "Zoom"
        var id: String { path }
        var fill: Double { total > 0 ? Double(used) / Double(total) : 0 }
    }

    /// Project overview: what has already been copied, per number.
    struct OverviewEntry: Identifiable { let place: String; let name: String; let files: Int; let bytes: Int64; var id: String { place + "/" + name } }
    struct OverviewRow: Identifiable { let number: Int?; let entries: [OverviewEntry]; var id: Int { number ?? -1 } }

    private let defaults = UserDefaults.standard
    @Published var title: String { didSet { defaults.set(title, forKey: "cc.title") } }
    @Published var project: String {
        didSet { defaults.set(project, forKey: "cc.project"); linkNumber = nil; refreshOverview() }
    }
    @Published var mode: CCMode { didSet { defaults.set(mode.rawValue, forKey: "cc.mode") } }
    @Published var autoEject: Bool { didSet { defaults.set(autoEject, forKey: "cc.eject") } }
    /// Before copying, check whether clips already exist in another folder of the project.
    @Published var antiDuplicate: Bool { didSet { defaults.set(antiDuplicate, forKey: "cc.antidup") } }
    @Published var proxyMode: CCProxy { didSet { defaults.set(proxyMode.rawValue, forKey: "cc.proxyMode") } }
    /// Interview: several interviews on one shoot day, each going into its own project with its own title.
    /// Each card asks which clip belongs where.
    @Published var multiInterview: Bool {
        didSet {
            defaults.set(multiInterview, forKey: "cc.multi")
            if multiInterview, targets.isEmpty { targets = [Target(project: project, title: title), Target()] }
        }
    }
    struct Target: Codable, Identifiable, Hashable {
        var id = UUID()
        var project = ""
        var title = ""
        var url: URL? {
            var dir: ObjCBool = false
            return !project.isEmpty && FileManager.default.fileExists(atPath: project, isDirectory: &dir) && dir.boolValue
                ? URL(fileURLWithPath: project) : nil
        }
        var name: String { project.isEmpty ? "" : URL(fileURLWithPath: project).lastPathComponent }
        var clean: String { CCPlan.cleanTitle(title) }
    }
    @Published var targets: [Target] {
        didSet { if let d = try? JSONEncoder().encode(targets) { defaults.set(d, forKey: "cc.targets") } }
    }
    /// Several interviews: B-roll number of this run, per interview (target id).
    private var sessionNumbers: [UUID: Int] = [:]
    /// Footage/B-Roll: new folders get this existing number (they belong to that topic). nil = next free number.
    @Published var linkNumber: Int?
    /// Number of this run: the first card sets it, all others (Zoom included) get the same.
    @Published private(set) var sessionNumber: Int?
    @Published var armed = false {
        didSet {
            Self.armedNow = armed
            if armed, !oldValue { message = nil; sessionNumber = nil; sessionNumbers = [:]; check() }
        }
    }
    @Published var jobs: [Job] = []
    @Published var message: String?
    @Published private(set) var connected: [Connected] = []
    @Published private(set) var overview: [OverviewRow] = []
    @Published private(set) var overviewLoading = false

    /// Cards already handled in this session (while they stay mounted).
    private var seen: Set<String> = []
    private var flags: [UUID: CancelFlag] = [:]
    private var dupAnswers: [UUID: CheckedContinuation<DupChoice, Never>] = [:]
    private var pickAnswers: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var activity: NSObjectProtocol?
    /// Proxies render one after another in their own queue, independent of copying.
    private let renderQueue = DispatchQueue(label: "cc.proxies", qos: .utility)
    private var renderFlag = CancelFlag()
    private var overviewToken = UUID()

    /// Test: `Ingest --cc-test <mount dir> <project> <title> [broll|footage] [render]` – only cards under <mount dir>, armed at once.
    private var testRoot: String?
    /// Preview data: never touches cards and never copies anything.
    private let isMock: Bool

    init(mock: Bool = false) {
        isMock = mock
        title = defaults.string(forKey: "cc.title") ?? ""
        project = defaults.string(forKey: "cc.project") ?? ""
        mode = CCMode(rawValue: defaults.string(forKey: "cc.mode") ?? "") ?? .interview
        autoEject = defaults.object(forKey: "cc.eject") as? Bool ?? true
        antiDuplicate = defaults.object(forKey: "cc.antidup") as? Bool ?? true
        // Default: take the camera's own proxies from the card.
        proxyMode = CCProxy(rawValue: defaults.string(forKey: "cc.proxyMode") ?? "") ?? .card
        targets = (defaults.data(forKey: "cc.targets")).flatMap { try? JSONDecoder().decode([Target].self, from: $0) } ?? []
        multiInterview = defaults.bool(forKey: "cc.multi")
        if mock { return }
        if projectURL == nil, let p = CCPlan.newestProject() { project = p.path }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--cc-test"), i + 3 < args.count {
            testRoot = args[i + 1]; project = args[i + 2]; title = args[i + 3]
            mode = args.contains("broll") ? .broll : args.contains("footage") ? .footage : .interview
            if args.contains("render") { proxyMode = .render }
            multiInterview = args.contains("multi")
            // multi: "<projA>|<projB>" and "<titleA>|<titleB>"
            if multiInterview {
                targets = zip(project.split(separator: "|"), title.split(separator: "|")).map { Target(project: String($0), title: String($1)) }
                project = targets.first?.project ?? project
            }
            DispatchQueue.main.async { self.armed = true }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                  NSWorkspace.willUnmountNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] note in
                let gone = n == NSWorkspace.didMountNotification ? nil
                    : (note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)?.path
                Task { @MainActor in self?.volumesChanged(gone: gone) }
            }
        }
        // Pulled cards don't always show up in the notifications right away – check every 2 s as well.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollVolumes() }
        }
        setConnected(cardVolumes())
        refreshOverview()
    }

    // MARK: Derived

    var projectURL: URL? {
        var dir: ObjCBool = false
        return !project.isEmpty && FileManager.default.fileExists(atPath: project, isDirectory: &dir) && dir.boolValue
            ? URL(fileURLWithPath: project) : nil
    }
    var cleanTitle: String { CCPlan.cleanTitle(title) }
    var isMulti: Bool { mode == .interview && multiInterview }
    var multiReady: Bool { !targets.isEmpty && targets.allSatisfy { $0.url != nil && !$0.clean.isEmpty } }
    func addTarget() { targets.append(Target()) }
    func removeTarget(_ id: UUID) { if targets.count > 1 { targets.removeAll { $0.id == id } } }
    var canArm: Bool { isMulti ? multiReady : projectURL != nil && (mode.numbered || !cleanTitle.isEmpty) }
    var busy: Bool { jobs.contains { $0.phase == .reading || $0.phase == .waiting || $0.phase == .copying } }
    /// Proxies still rendering (across all cards).
    var proxyPending: Int { jobs.reduce(0) { $0 + $1.proxyPending } }
    var proxyTotal: Int { jobs.reduce(0) { $0 + $1.proxyTotal } }
    var proxyDone: Int { jobs.reduce(0) { $0 + $1.proxyDone } }
    var active: [Job] { jobs.filter { $0.phase == .reading || $0.phase == .waiting || $0.phase == .copying } }
    var doneJobs: [Job] { jobs.filter { $0.phase == .done } }
    var waiting: [Job] { jobs.filter { $0.phase == .waiting } }

    /// Interview: current state of a slot (done > running > failed).
    func slot(_ k: CCKind) -> Job? {
        let js = jobs.filter { $0.kind == k }
        return js.last { $0.phase == .copying || $0.phase == .waiting || $0.phase == .reading }
            ?? js.last { $0.phase == .done } ?? js.last
    }
    func slotDone(_ k: CCKind) -> Bool { jobs.contains { $0.kind == k && $0.phase == .done } }
    var allDone: Bool { mode == .interview && !CCKind.allCases.isEmpty && CCKind.allCases.allSatisfy(slotDone) && !busy }
    var doneCount: Int { mode == .interview ? CCKind.allCases.filter(slotDone).count : doneJobs.count }
    /// Next slot still missing a card (not done, not in progress) – cameras first,
    /// because both CFexpress cards go through the same reader one after another.
    var missingKind: CCKind? {
        (CCKind.videoCases + CCKind.allCases.filter(\.audio)).first { k in !slotDone(k) && ![.copying, .waiting, .reading].contains(slot(k)?.phase) }
    }

    /// Show green when the next card can go in. Interview: only once the first CFexpress is done
    /// (the Zoom SD alone doesn't count). Footage/B-Roll: as soon as a card is done and nothing else runs.
    var swapReady: Bool {
        guard armed, doneCount > 0, !jobs.contains(where: { $0.phase == .reading || $0.phase == .waiting }) else { return false }
        guard mode == .interview else { return !busy }
        return CCKind.videoCases.contains(where: slotDone) && !allDone && missingKind != nil
    }

    func destText(_ k: CCKind) -> String {
        if let d = slot(k)?.dest, !d.isEmpty { return d }
        if isMulti {
            return targets.map { "\($0.name.isEmpty ? "?" : $0.name)/…/\($0.clean.isEmpty ? "Title" : $0.clean)_\(k.audio ? k.suffix : "Cam")" }
                .joined(separator: " + ")
        }
        guard let p = projectURL else { return "–" }
        return rel(CCPlan.dest(k, project: p, title: cleanTitle.isEmpty ? "Title" : cleanTitle), p)
    }

    /// Preview of the next Footage/B-Roll folder.
    var nextBrollText: String {
        guard let p = projectURL else { return "–" }
        let parent = CCPlan.numberedParent(mode, audio: false, project: p)
        let num = linkNumber ?? sessionNumber ?? CCPlan.nextNumber(project: p, reserved: reservedNumbers)
        return rel(parent, p) + "/" + [String(format: "%02d", num), "<Camera>", cleanTitle].filter { !$0.isEmpty }.joined(separator: "_")
    }

    /// Numbers that running/finished jobs of this session already use.
    private var reservedNumbers: Set<Int> { Set(jobs.compactMap(\.number)) }

    /// Existing numbered folders (Footage, B-Roll, audio) for linking.
    var groups: [CCPlan.Group] { projectURL.map { CCPlan.numberedGroups(project: $0) } ?? [] }

    /// Status text for a connected card.
    func status(of card: Connected) -> String {
        guard let j = jobs.last(where: { $0.volumePath == card.path }) else {
            return armed ? "waiting" : "press Start"
        }
        switch j.phase {
        case .reading: return "reading …"
        case .waiting: return "decide!"
        case .copying: return "\(Int(j.progress * 100)) %"
        case .done: return "done"
        case .failed: return "incomplete"
        }
    }

    private func rel(_ u: URL, _ p: URL) -> String {
        u.path.hasPrefix(p.path + "/") ? String(u.path.dropFirst(p.path.count + 1))
            : String(u.path.dropFirst(p.deletingLastPathComponent().path.count + 1))   // other project: "<Project>/…"
    }

    // MARK: Actions

    /// Several interviews: pick the project of one interview row.
    func chooseProject(for target: UUID) {
        guard let k = targets.firstIndex(where: { $0.id == target }) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use as project"
        panel.directoryURL = targets[k].url ?? CCPlan.projectsRoot
        if panel.runModal() == .OK, let u = panel.url, let k = targets.firstIndex(where: { $0.id == target }) {
            targets[k].project = u.path
            CCPlan.projectsRoot = u.deletingLastPathComponent()
        }
    }

    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use as project"
        panel.directoryURL = projectURL ?? CCPlan.projectsRoot
        if panel.runModal() == .OK, let u = panel.url {
            project = u.path
            CCPlan.projectsRoot = u.deletingLastPathComponent()
        }
    }

    /// Creates a project from the template and makes it the current project.
    func createProject(named name: String, in parent: URL, for target: UUID? = nil) -> String? {
        do {
            let u = try CCPlan.createProject(named: name, in: parent)
            if let target, let k = targets.firstIndex(where: { $0.id == target }) { targets[k].project = u.path } else { project = u.path }
            CCPlan.projectsRoot = parent
            return nil
        } catch CocoaError.fileWriteFileExists {
            return "A folder with that name already exists."
        } catch CocoaError.fileWriteInvalidFileName {
            return "Please enter a name."
        } catch {
            return error.localizedDescription
        }
    }

    func reveal() {
        if let p = projectURL { NSWorkspace.shared.activateFileViewerSelecting([p]) }
    }

    func reset() {
        guard !busy, proxyPending == 0 else { return }
        jobs = []; message = nil; seen = []; sessionNumber = nil; sessionNumbers = [:]
    }

    func cancel() {
        flags.values.forEach { $0.cancelled = true }
        for id in Array(dupAnswers.keys) { answerDuplicates(id, .skip) }
        for id in Array(pickAnswers.keys) { answerPick(id, go: false) }
        renderFlag.cancelled = true
        renderFlag = CancelFlag()
    }

    /// Re-reads what is already in the project, per number (in the background).
    func refreshOverview() {
        guard !isMock, let p = projectURL else { overview = []; return }
        let token = UUID()
        overviewToken = token
        overviewLoading = true
        Task.detached(priority: .utility) { [weak self] in
            let rows = CCPlan.overview(project: p)
            await MainActor.run {
                guard let self, self.overviewToken == token else { return }
                self.overview = rows
                self.overviewLoading = false
            }
        }
    }

    // MARK: Cards

    private func cardVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsRootFileSystemKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                      options: testRoot == nil ? [.skipHiddenVolumes] : []) ?? [])
            .filter {
                let v = try? $0.resourceValues(forKeys: Set(keys))
                if let t = testRoot, !$0.path.hasPrefix(t) { return false }
                return v?.volumeIsRootFileSystem != true && v?.volumeIsLocal != false && CardScanner.isCard($0)
            }
    }

    private static func describe(_ u: URL) -> Connected {
        let v = try? u.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
        let total = Int64(v?.volumeTotalCapacity ?? 0), free = Int64(v?.volumeAvailableCapacity ?? 0)
        return Connected(path: u.path, name: u.lastPathComponent, audio: CardScanner.isAudioCard(u),
                         used: max(0, total - free), total: total)
    }

    /// Updates the card list, keeps cameras already detected and detects new ones in the background.
    private func setConnected(_ vols: [URL]) {
        let old = Dictionary(uniqueKeysWithValues: connected.map { ($0.path, $0.camera) })
        connected = vols.map { u in var c = Self.describe(u); c.camera = old[u.path] ?? ""; return c }
        for c in connected where c.camera.isEmpty { detectCamera(URL(fileURLWithPath: c.path)) }
    }

    private var detecting: Set<String> = []

    private func detectCamera(_ vol: URL) {
        guard !detecting.contains(vol.path) else { return }
        detecting.insert(vol.path)
        Task.detached(priority: .utility) { [weak self] in
            let name = CCPlan.quickCamera(vol)
            await MainActor.run {
                guard let self else { return }
                self.detecting.remove(vol.path)
                if let i = self.connected.firstIndex(where: { $0.path == vol.path }) { self.connected[i].camera = name }
            }
        }
    }

    private func pollVolumes() {
        let now = cardVolumes().map(\.path)
        if now != connected.map(\.path) { volumesChanged() }
    }

    private func volumesChanged(gone: String? = nil) {
        // A volume that is (being) unmounted can still be listed for a moment – leave it out explicitly.
        let vols = cardVolumes().filter { $0.path != gone && FileManager.default.fileExists(atPath: $0.path) }
        setConnected(vols)
        let mounted = Set(vols.map(\.path))
        seen.formIntersection(mounted)
        for j in active where !mounted.contains(j.volumePath) {
            flags[j.id]?.cancelled = true
            answerDuplicates(j.id, .skip)
            answerPick(j.id, go: false)
            message = "\(j.volume) was removed while copying."
        }
        check()
    }

    /// Every mounted card not handled yet gets its own job right away – including cards
    /// that were already inserted before Start.
    private func check() {
        guard !isMock, armed, projectURL != nil || (isMulti && multiReady) else { return }
        for vol in cardVolumes() where !seen.contains(vol.path) {
            seen.insert(vol.path)
            start(vol)
        }
    }

    private func start(_ vol: URL) {
        guard !isMock, let proj = projectURL ?? targets.first?.url else { return }
        let job = Job(volume: vol.lastPathComponent, volumePath: vol.path)
        let id = job.id
        jobs.append(job)
        let flag = CancelFlag()
        flags[id] = flag
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "ingest is copying footage")
        }
        let mode = self.mode, proxies = self.proxyMode == .card
        let render = self.proxyMode == .render && ProxyRender.available
        let rflag = renderFlag
        let antiDup = antiDuplicate
        let multi = isMulti
        Task.detached(priority: .userInitiated) { [weak self] in
            let scan = CCPlan.scan(vol, mode: mode, proxies: proxies)
            guard let self else { return }
            // Pick the destination on the main actor so parallel cards never collide.
            let parts: [CCPlan.Part]
            if multi, !scan.files.isEmpty {
                // Several interviews: wait until the clips are assigned, then each part goes to its own project.
                guard let p = await self.askPick(id, scan) else { await self.skipCard(id, vol: vol, why: "skipped."); return }
                guard let ps = await self.claimMulti(id, scan: scan, pick: p) else { return }
                parts = ps
            } else {
                guard let (base, restBase) = await self.claim(id, scan: scan, project: proj) else { return }
                let (main, rest) = mode == .interview && restBase != nil ? CCPlan.splitInterview(scan) : (scan.files, [])
                parts = [CCPlan.Part(files: main, base: base, mode: mode, project: proj)]
                    + (rest.isEmpty || restBase == nil ? [] : [CCPlan.Part(files: rest, base: restBase!, mode: .broll, project: proj)])
            }
            guard !parts.isEmpty else { await self.skipCard(id, vol: vol, why: "– nothing selected to copy."); return }
            let base = parts[0].base
            var items = parts.flatMap { part in
                // A part covering the whole card keeps all camera proxies, even ones not matching a clip name.
                let sc = part.files.count == scan.files.count ? scan : CCPlan.subset(scan, part.files)
                return CCPlan.items(sc, mode: part.mode, base: part.base, project: part.project)
            }
            if antiDup {
                // Per project: clips that already exist there outside this card's target folders.
                let dupes = Dictionary(grouping: parts, by: \.project).flatMap { proj, ps in
                    CCPlan.duplicates(CCPlan.subset(scan, ps.flatMap(\.files)), project: proj, base: ps[0].base, more: ps.map(\.base))
                }
                if !dupes.isEmpty {
                    switch await self.askDuplicates(id, dupes, project: parts[0].project) {
                    case .all: break
                    case .onlyNew: items = CCPlan.withoutDuplicates(items, dupes)
                    case .skip: await self.skipCard(id, vol: vol); return
                    }
                }
            }
            let total = max(1, items.reduce(0) { $0 + $1.src.size })
            await self.setBytes(id, total)
            let begin = Date()
            var sent: Int64 = 0, lastUI = Date.distantPast
            if render {
                let n = items.filter { CCPlan.videoExt.contains($0.src.url.pathExtension.lowercased()) && $0.dir.lastPathComponent != CCPlan.proxyFolder }.count
                await self.setProxyTotal(id, n)
            }
            let r = CCPlan.copy(items, flag: flag, progress: { n in
                sent += n
                if Date().timeIntervalSince(lastUI) > 0.25 {
                    lastUI = Date()
                    let d = sent
                    Task { @MainActor in self.showProgress(id, d, total, begin) }
                }
            }, onFile: { it, dst in
                // A proxy starts as soon as its clip is copied.
                guard render, let t = CCPlan.proxyTarget(it, dst: dst, base: base, project: parts[0].project) else { return }
                self.renderQueue.async { self.renderOne(id, dst, t, rflag) }
            })
            await self.finish(id, vol: vol, result: r, cancelled: flag.cancelled)
        }
    }

    private func index(_ id: UUID) -> Int? { jobs.firstIndex { $0.id == id } }

    /// Pauses the job and waits for "Copy new only" / "Copy all anyway" / "Skip card".
    private func askDuplicates(_ id: UUID, _ d: [CCPlan.Duplicate], project: URL) async -> DupChoice {
        guard let i = index(id) else { return .skip }
        jobs[i].phase = .waiting
        jobs[i].dupCount = d.count
        let dirs = Set(d.map { rel($0.existing.deletingLastPathComponent(), project) })
        jobs[i].dupWhere = dirs.sorted().prefix(2).joined(separator: ", ") + (dirs.count > 2 ? " …" : "")
        notify("Possible duplicates", "\(jobs[i].volume): \(d.count) clips already exist in \(jobs[i].dupWhere)")
        NSApp.activate(ignoringOtherApps: true)
        let choice = await withCheckedContinuation { dupAnswers[id] = $0 }
        if let i = index(id), choice != .skip { jobs[i].phase = .copying }
        return choice
    }

    func answerDuplicates(_ id: UUID, _ choice: DupChoice) {
        dupAnswers.removeValue(forKey: id)?.resume(returning: choice)
    }

    /// Several interviews: shows the card's clips with a suggestion and waits for "Copy" / "Skip card".
    private func askPick(_ id: UUID, _ s: CCPlan.CardScan) async -> [String: Int]? {
        guard let i = index(id) else { return nil }
        let us = CCPlan.units(s)
        let who = targets
        jobs[i].camera = s.camera
        jobs[i].kind = CCPlan.slotKind(s)
        jobs[i].count = s.files.count + s.proxies.count
        jobs[i].bytes = s.bytes
        jobs[i].audio = s.audio
        jobs[i].units = us
        jobs[i].targets = who
        jobs[i].pick = CCPlan.defaultPick(us, targets: who.count)
        jobs[i].choosing = true
        jobs[i].phase = .waiting
        notify("Which interview?", "\(jobs[i].volume): assign the clips to \(who.map(\.name).joined(separator: ", "))")
        NSApp.activate(ignoringOtherApps: true)
        // Test run: take the suggestion without asking.
        if testRoot != nil, CommandLine.arguments.contains("autopick") {
            jobs[i].choosing = false
            return jobs[i].pick
        }
        let go = await withCheckedContinuation { pickAnswers[id] = $0 }
        guard go, let j = index(id) else { return nil }
        jobs[j].choosing = false
        jobs[j].phase = .reading
        return jobs[j].pick
    }

    func setPick(_ id: UUID, unit: String, to person: Int) {
        guard let i = index(id) else { return }
        jobs[i].pick[unit] = person
    }

    func answerPick(_ id: UUID, go: Bool) {
        pickAnswers.removeValue(forKey: id)?.resume(returning: go)
    }

    private func skipCard(_ id: UUID, vol: URL, why: String = "skipped – already in the project.") {
        guard let i = index(id) else { return }
        message = "\(jobs[i].volume) \(why)"
        jobs.remove(at: i)
        flags[id] = nil
        endActivityIfIdle()
        if autoEject { try? NSWorkspace.shared.unmountAndEjectDevice(at: vol) }
    }

    private func setProxyTotal(_ id: UUID, _ n: Int) {
        if let i = index(id) { jobs[i].proxyTotal = n }
    }

    private func setBytes(_ id: UUID, _ n: Int64) {
        if let i = index(id) { jobs[i].bytes = n }
    }

    /// Runs on `renderQueue` (one proxy at a time).
    nonisolated private func renderOne(_ id: UUID, _ src: URL, _ dst: URL, _ flag: CancelFlag) {
        var ok = false
        if !flag.cancelled {
            var last = Date.distantPast
            ok = ProxyRender.render(src, to: dst, flag: flag) { p in
                guard Date().timeIntervalSince(last) > 0.25 else { return }
                last = Date()
                Task { @MainActor in self.proxyStep(id, progress: p) }
            }
        }
        let cancelled = flag.cancelled
        Task { @MainActor in self.proxyFinished(id, ok: ok, cancelled: cancelled, name: dst.lastPathComponent) }
    }

    private func proxyStep(_ id: UUID, progress: Double) {
        if let i = index(id) { jobs[i].proxyProgress = progress }
    }

    private func proxyFinished(_ id: UUID, ok: Bool, cancelled: Bool, name: String) {
        defer { endActivityIfIdle() }
        guard let i = index(id) else { return }
        if ok { jobs[i].proxyDone += 1 } else { jobs[i].proxyFailed += 1 }
        jobs[i].proxyProgress = 0
        if !ok && !cancelled { message = "Proxy \(name) failed." }
        if jobs[i].proxyPending == 0, jobs[i].proxyTotal > 0, !cancelled {
            let label = jobs[i].kind?.suffix ?? jobs[i].camera
            notify("Proxies \(label) done", "\(jobs[i].proxyDone) proxies in subfolder \(CCPlan.proxyFolder)"
                   + (jobs[i].proxyFailed > 0 ? ", \(jobs[i].proxyFailed) failed" : ""))
        }
    }

    /// Picks slot/folder, or drops a card that holds no media.
    /// Nothing is ever dropped as "duplicate" here: with Anti-duplicate on, the user decides; with it off, it is copied.
    private func claim(_ id: UUID, scan s: CCPlan.CardScan, project: URL) -> (URL, URL?)? {
        guard let i = index(id) else { return nil }
        CCPlan.invalidateCache()   // decide on fresh folder listings
        jobs[i].camera = s.camera
        jobs[i].count = s.files.count + s.proxies.count
        jobs[i].bytes = s.bytes
        jobs[i].signature = s.signature
        if s.files.isEmpty {
            message = "\(jobs[i].volume) holds no \(s.audio ? "WAV files" : "media")."
            jobs.remove(at: i)
            flags[id] = nil
            endActivityIfIdle()
            return nil
        }
        let base: URL
        var restBase: URL?
        let taken = takenDirs(except: id, project: project)
        switch mode {
        case .interview:
            // Biggest file = the interview → <Title>_Cam / <Title>_Zoom. Everything else on the card is B-roll
            // with this run's number. Several cards of the same camera share the interview folder.
            let k = CCPlan.slotKind(s)
            jobs[i].kind = k
            base = CCPlan.dest(k, project: project, title: cleanTitle)
            let extra = CCPlan.splitInterview(s).rest
            if !extra.isEmpty {
                let t = CCPlan.brollTarget(CCPlan.subset(s, extra), mode: .broll, project: project, title: cleanTitle,
                                           reserved: reservedNumbers, link: linkNumber ?? sessionNumber, taken: taken)
                if sessionNumber == nil { sessionNumber = t.number }
                jobs[i].number = t.number
                restBase = t.dir
                jobs[i].restDest = rel(t.dir, project)
            }
        case .footage, .broll:
            var t = CCPlan.brollTarget(s, mode: mode, project: project, title: cleanTitle, reserved: reservedNumbers,
                                       link: linkNumber ?? sessionNumber, taken: taken)
            if t.allThere {
                // Card is already complete in a folder: copy into a fresh folder – Anti-duplicate (if on) asks first.
                t = CCPlan.brollTarget(s, mode: mode, project: project, title: cleanTitle, reserved: reservedNumbers,
                                       link: linkNumber ?? sessionNumber, taken: taken, resume: false)
            }
            if sessionNumber == nil { sessionNumber = t.number }
            jobs[i].number = t.number
            base = t.dir
        }
        jobs[i].dest = rel(base, project)
        jobs[i].dirs = [base, restBase].compactMap { $0?.path }
        jobs[i].phase = .copying
        return (base, restBase)
    }

    /// Folders other cards of this run already use (absolute paths).
    private func takenDirs(except id: UUID, project: URL) -> Set<String> {
        Set(jobs.filter { $0.id != id }.flatMap { j in
            [j.dest, j.restDest].filter { !$0.isEmpty && !$0.contains(" + ") }.map { project.appendingPathComponent($0).path } + j.dirs
        })
    }

    /// Several interviews: interview clips → <Title>_Cam / <Title>_Zoom of their project,
    /// B-roll → next free number of that project (shared by all cards of this run in that project).
    private func claimMulti(_ id: UUID, scan s: CCPlan.CardScan, pick: [String: Int]) -> [CCPlan.Part]? {
        guard let i = index(id) else { return nil }
        CCPlan.invalidateCache()
        let k = CCPlan.slotKind(s)
        jobs[i].kind = k
        jobs[i].signature = s.signature
        let us = CCPlan.units(s)
        var parts: [CCPlan.Part] = []
        var shown: [String] = []
        for (t, tg) in jobs[i].targets.enumerated() {
            guard let proj = tg.url else { continue }
            let taken = takenDirs(except: id, project: proj).union(parts.map(\.base.path))
            let iv = us.filter { pick[$0.id] == t * 2 }.flatMap(\.files)
            if !iv.isEmpty {
                let b = CCPlan.dest(k, project: proj, title: tg.clean)
                parts.append(CCPlan.Part(files: iv, base: b, mode: .interview, project: proj))
                shown.append(tg.name + "/" + rel(b, proj))
            }
            let br = us.filter { pick[$0.id] == t * 2 + 1 }.flatMap(\.files)
            if !br.isEmpty {
                // Numbers taken in this run in the same project – also by other interviews there.
                let sameProject = Set(jobs[i].targets.filter { $0.project == tg.project }.map(\.id))
                let reserved = Set(sessionNumbers.filter { sameProject.contains($0.key) }.map(\.value))
                    .union(jobs.flatMap { $0.numbers.filter { sameProject.contains($0.key) }.map(\.value) })
                let r = CCPlan.brollTarget(CCPlan.subset(s, br), mode: .broll, project: proj, title: tg.clean,
                                           reserved: reserved, link: sessionNumbers[tg.id], taken: taken)
                if sessionNumbers[tg.id] == nil { sessionNumbers[tg.id] = r.number }
                jobs[i].numbers[tg.id] = r.number
                parts.append(CCPlan.Part(files: br, base: r.dir, mode: .broll, project: proj))
                shown.append(tg.name + "/" + rel(r.dir, proj))
            }
        }
        jobs[i].dest = shown.joined(separator: " + ")
        jobs[i].dirs = parts.map(\.base.path)
        jobs[i].bytes = parts.flatMap(\.files).reduce(0) { $0 + $1.size }
        jobs[i].phase = .copying
        return parts
    }

    private func showProgress(_ id: UUID, _ done: Int64, _ total: Int64, _ start: Date) {
        guard let i = index(id), jobs[i].phase == .copying else { return }
        jobs[i].progress = Double(done) / Double(total)
        let speed = Double(done) / max(Date().timeIntervalSince(start), 0.1)
        let left = speed > 0 ? Double(total - done) / speed : 0
        let eta = left > 90 ? "\(Int(left / 60)) min" : "\(Int(left)) s"
        jobs[i].speed = "\(fmtBytes(done)) of \(fmtBytes(total)) · \(Int(speed / 1e6)) MB/s · \(eta) left"
    }

    private func finish(_ id: UUID, vol: URL, result r: CCPlan.Result, cancelled: Bool) {
        flags[id] = nil
        defer { endActivityIfIdle(); refreshOverview() }
        guard let i = index(id) else { return }
        let name = jobs[i].kind?.suffix ?? jobs[i].dest.split(separator: "/").last.map(String.init) ?? jobs[i].volume
        if cancelled || !r.failed.isEmpty {
            jobs[i].phase = .failed
            jobs[i].note = cancelled ? "cancelled – \(r.ok) files copied" : "\(r.failed.count) failed: \(r.failed.prefix(3).joined(separator: ", "))"
            message = "\(name) incomplete. Re-insert the card to copy the rest."
            notify("\(name) incomplete", jobs[i].note)
            return
        }
        jobs[i].phase = .done
        jobs[i].progress = 1
        jobs[i].speed = ""
        jobs[i].note = r.skipped > 0 ? "\(r.ok) copied, \(r.skipped) were already there" : "\(r.ok) files copied and verified"
        if autoEject {
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: vol) }
            catch { message = "\(name) done, but ejecting failed: \(error.localizedDescription)" }
        }
        if allDone {
            armed = false
            message = "All cards are in."
            let what = isMulti ? targets.map(\.clean).joined(separator: ", ") : cleanTitle
            notify("Done", "\(what): " + CCKind.allCases.map(\.name).joined(separator: ", ") + " copied.")
        } else {
            let next = mode == .interview ? missingKind.map { " – next: \($0.label)" } ?? "" : ""
            notify("\(name) done", "\(jobs[i].note)\(next)")
        }
    }

    private func endActivityIfIdle() {
        if !busy, proxyPending == 0, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    private func notify(_ title: String, _ body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    // MARK: Preview data

    /// Empty sample folder for screenshots (in the temp directory).
    private static func mockProject() -> String {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("Sample_Project")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.path
    }

    private static let mockOverview: [OverviewRow] = [
        OverviewRow(number: 1, entries: [OverviewEntry(place: "B-Roll", name: "01_FX3_Stadium", files: 212, bytes: 61_000_000_000),
                                         OverviewEntry(place: "SFX", name: "01_Zoom_Stadium", files: 18, bytes: 2_100_000_000)]),
        OverviewRow(number: 2, entries: [OverviewEntry(place: "Footage", name: "02_FX6_Lobby", files: 48, bytes: 120_000_000_000)]),
        OverviewRow(number: nil, entries: [OverviewEntry(place: "Footage", name: "Interview_Max_Cam", files: 9, bytes: 88_000_000_000)]),
    ]

    static func mock() -> CCState {
        let s = CCState(mock: true)
        s.mode = .interview
        s.title = "Interview Max"
        s.project = mockProject()
        s.connected = [Connected(path: "/Volumes/F6_SD", name: "F6_SD", audio: true, used: 21_000_000_000, total: 64_000_000_000, camera: "Zoom"),
                       Connected(path: "/Volumes/Untitled", name: "Untitled", audio: false, used: 212_000_000_000, total: 512_000_000_000, camera: "FX3")]
        s.overview = mockOverview
        s.jobs = [
            Job(volume: "F6_SD", volumePath: "/Volumes/F6_SD", kind: CCPresets.standard.cams[2], camera: "Zoom", dest: "03_Audio/01_Interview/Interview_Max_Zoom",
                count: 14, bytes: 3_400_000_000, progress: 0.71, speed: "2.4 GB of 3.4 GB · 92 MB/s · 11 s left", phase: .copying),
            Job(volume: "Untitled", volumePath: "/Volumes/Untitled", kind: CCPresets.standard.cams[0], camera: "FX3", dest: "02_Footage/01_Footage/Interview_Max_Cam",
                count: 9, bytes: 88_000_000_000, progress: 0.42, speed: "37 GB of 88 GB · 812 MB/s · 1 min left", phase: .copying),
        ]
        s.armed = true
        return s
    }

    static func mockSwap() -> CCState {
        let s = mock()
        for i in s.jobs.indices { s.jobs[i].phase = .done; s.jobs[i].progress = 1; s.jobs[i].speed = "" }
        s.jobs[0].note = "14 files copied and verified"
        s.jobs[1].note = "9 files copied and verified"
        s.connected = []
        if CommandLine.arguments.contains("dup") {
            s.connected = [Connected(path: "/Volumes/FX6_B", name: "FX6_B", audio: false, used: 96_000_000_000, total: 320_000_000_000, camera: "FX6")]
            s.jobs.append(Job(volume: "FX6_B", volumePath: "/Volumes/FX6_B", kind: CCPresets.standard.cams[1], camera: "FX6", dest: "02_Footage/01_Footage/Interview_Max_Cam",
                              count: 12, bytes: 96_000_000_000, phase: .waiting, dupCount: 7, dupWhere: "02_Footage/02_B-Roll/02_FX6_Stadium"))
        }
        if CommandLine.arguments.contains("multi") {
            s.targets = [Target(project: "/Projects/2611_Portrait_Max", title: "Interview Max"), Target(project: "/Projects/2611_Portrait_Anna", title: "Interview Anna")]
            s.multiInterview = true
            s.connected = [Connected(path: "/Volumes/FX3_A", name: "FX3_A", audio: false, used: 140_000_000_000, total: 320_000_000_000, camera: "FX3")]
            let day = Calendar.current.startOfDay(for: Date())
            func clip(_ n: Int, _ min: Int, _ gb: Double) -> CCPlan.Unit {
                let f = MediaFile(url: URL(fileURLWithPath: "/Volumes/FX3_A/C\(String(format: "%04d", n)).MP4"), size: Int64(gb * 1e9),
                                  date: day.addingTimeInterval(Double(min) * 60), hint: "")
                return CCPlan.Unit(id: f.url.lastPathComponent, files: [f], size: f.size, date: f.date)
            }
            var j = Job(volume: "FX3_A", volumePath: "/Volumes/FX3_A", kind: CCPresets.standard.cams[0], camera: "FX3", count: 6, bytes: 140_000_000_000, phase: .waiting)
            j.units = [clip(1, 600, 2.1), clip(2, 612, 61), clip(3, 680, 1.4), clip(4, 702, 48), clip(5, 760, 3.3), clip(6, 765, 0.8)]
            j.targets = s.targets
            j.pick = CCPlan.defaultPick(j.units, targets: 2)
            j.choosing = true
            s.jobs.append(j)
        }
        return s
    }

    static func mockBroll() -> CCState {
        let s = CCState(mock: true)
        s.mode = CommandLine.arguments.contains("footage") ? .footage : .broll
        s.title = "Stadium"
        s.proxyMode = .card
        s.project = mockProject()
        s.overview = mockOverview
        s.connected = [Connected(path: "/Volumes/FX6_A", name: "FX6_A", audio: false, used: 120_000_000_000, total: 320_000_000_000, camera: "FX6"),
                       Connected(path: "/Volumes/128GB", name: "128GB", audio: false, used: 9_800_000_000, total: 128_000_000_000, camera: "Fuji")]
        s.jobs = [
            Job(volume: "Untitled", volumePath: "", camera: "FX3", dest: "02_Footage/02_B-Roll/03_FX3_Stadium",
                count: 212, bytes: 61_000_000_000, phase: .done, number: 3, note: "212 files copied and verified"),
            Job(volume: "FX6_A", volumePath: "/Volumes/FX6_A", camera: "FX6", dest: "02_Footage/02_B-Roll/03_FX6_Stadium",
                count: 48, bytes: 120_000_000_000, progress: 0.63, speed: "76 GB of 120 GB · 905 MB/s · 48 s left", phase: .copying, number: 3),
            Job(volume: "128GB", volumePath: "/Volumes/128GB", camera: "Fuji", dest: "02_Footage/02_B-Roll/03_Fuji_Stadium",
                count: 431, bytes: 9_800_000_000, progress: 0.18, speed: "1.8 GB of 9.8 GB · 88 MB/s · 1 min left", phase: .copying, number: 3),
        ]
        s.sessionNumber = 3
        s.armed = true
        return s
    }
}

// MARK: - UI

struct CCView: View {
    @EnvironmentObject var c: CCState
    @AppStorage(ProxyRender.folderKey) private var proxyFolder = "Proxy"
    @State private var editFolder = false
    @State private var newProject = false
    @State private var newProjectTarget: UUID?
    /// Re-render when presets change in Settings.
    @AppStorage(CCPresets.activeKey) private var presetID = CCPresets.standard.id
    @AppStorage(CCPresets.key) private var presetsData = Data()
    private var presetsJSON: String { String(decoding: presetsData, as: UTF8.self) }

    var body: some View {
        VStack(spacing: 12) {
            setup
            connectedStrip
            ForEach(c.waiting) { decision($0) }
            CCOverall()
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(spacing: 10) {
                        if c.mode == .interview {
                            ForEach(CCKind.allCases) { slotRow($0) }
                        } else {
                            if c.jobs.isEmpty { brollHint }
                            ForEach(c.jobs.reversed()) { jobRow($0) }
                        }
                    }
                    .padding(.bottom, 2)
                }
                .scrollIndicators(.never)
                overviewPanel.frame(width: 250)
            }
            bottomBar
        }
    }

    private func label(_ t: String) -> some View {
        Text(t).font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted).frame(width: 58, alignment: .leading)
    }

    // MARK: Setup

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Button { c.chooseProject() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill").font(.system(size: 16, weight: .semibold, design: .rounded))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("PROJECT").font(Theme.mono(9, .semibold)).opacity(0.6)
                            Text(c.projectURL?.lastPathComponent ?? "Choose project folder …")
                                .font(Theme.ui(14, .semibold)).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(KeyButtonStyle(kind: c.projectURL == nil ? .accent : .plain))
                .disabled(c.busy)
                Button { c.reveal() } label: { Label("Show in Finder", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(KeyButtonStyle()).disabled(c.projectURL == nil)
                Button { newProjectTarget = nil; newProject = true } label: { Label("New project", systemImage: "plus") }
                    .buttonStyle(KeyButtonStyle()).disabled(c.busy)
                optionsMenu
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    label("MODE")
                    HStack(spacing: 10) {
                        ForEach(CCMode.allCases) { m in
                            Button(m.label) { c.mode = m }
                                .buttonStyle(KeyButtonStyle(kind: c.mode == m ? .accent : .plain, compact: true))
                        }
                        Spacer()
                    }
                    .disabled(c.armed || c.busy)
                }
                if c.mode == .interview {   // Footage/B-Roll only use the preset's camera names, no slots
                    GridRow {
                        label("PRESET")
                        presetMenu
                    }
                }
                if c.isMulti {
                    GridRow(alignment: .top) {
                        label("INTERVIEW").padding(.top, 9)
                        interviewList.disabled(c.armed)
                    }
                } else {
                    GridRow {
                        label("TITLE")
                        HStack(spacing: 10) {
                            InsetField(label: c.mode == .interview ? "e.g. Interview Max" : "optional, e.g. Stadium", text: $c.title)
                            if c.mode == .interview { severalButton }
                        }
                        .disabled(c.armed)
                    }
                }
                if !c.isMulti {   // numbers: Footage/B-Roll folders, and the B-roll part of interview cards (per project when several)
                    GridRow {
                        label("NUMBER")
                        numberRow
                    }
                }
            }
        }
        .plate(18)
        .sheet(isPresented: $newProject) { NewProjectSheet(target: newProjectTarget).environmentObject(c) }
    }

    private var severalButton: some View {
        Button { c.multiInterview.toggle() } label: { Label("Several", systemImage: "person.2.fill") }
            .buttonStyle(KeyButtonStyle(kind: c.multiInterview ? .accent : .plain, compact: true))
            .help("Several interviews, each into its own project. Every card then asks which clip goes where.")
    }

    /// Several interviews: one row per interview – its project and its title.
    private var interviewList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(c.targets.enumerated()), id: \.element.id) { n, t in
                HStack(spacing: 10) {
                    Menu {
                        Button("Choose folder …") { c.chooseProject(for: t.id) }
                        Button("New project from template …") { newProjectTarget = t.id; newProject = true }
                        if let main = c.projectURL {
                            Divider()
                            Button("Use \(main.lastPathComponent)") {
                                if let k = c.targets.firstIndex(where: { $0.id == t.id }) { c.targets[k].project = main.path }
                            }
                        }
                    } label: {
                        Label(t.url == nil ? "Choose project …" : t.name, systemImage: "folder.fill")
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .menuIndicator(.hidden)
                    .buttonStyle(KeyButtonStyle(kind: t.url == nil ? .accent : .plain, compact: true))
                    .frame(width: 230, alignment: .leading)
                    .help(t.project)
                    InsetField(label: "title, e.g. Interview Anna", text: Binding(
                        get: { c.targets.first { $0.id == t.id }?.title ?? "" },
                        set: { v in if let k = c.targets.firstIndex(where: { $0.id == t.id }) { c.targets[k].title = v } }))
                    if n == 0 {
                        severalButton
                    } else {
                        Button { c.removeTarget(t.id) } label: { Image(systemName: "minus") }
                            .buttonStyle(KeyButtonStyle(compact: true)).help("Remove this interview")
                    }
                }
            }
            Button { c.addTarget() } label: { Label("Add interview", systemImage: "plus") }
                .buttonStyle(KeyButtonStyle(compact: true))
        }
    }

    /// Event preset: which cameras/recorders exist (interview slots, folder and file names).
    private var presetMenu: some View {
        let active = CCPresets.active
        return HStack(spacing: 10) {
            Menu {
                ForEach(CCPresets.all) { p in
                    Button { presetID = p.id } label: {
                        if p.id == active.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                    }
                }
                Divider()
                SettingsLink { Text("Edit presets & cameras …") }
            } label: {
                Text(active.name)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .buttonStyle(KeyButtonStyle(compact: true))
            Text(active.cams.map(\.name).joined(separator: " · "))
                .font(Theme.mono(10)).foregroundStyle(Theme.muted).lineLimit(1)
            Spacer()
        }
        .disabled(c.armed || c.busy)
        .id(presetsJSON + presetID)
    }

    /// All switches in one menu so the page stays calm.
    private var optionsMenu: some View {
        Menu {
            Toggle("Anti-duplicate check", isOn: $c.antiDuplicate)
            Toggle("Eject when done", isOn: $c.autoEject)
            Divider()
            Picker("Proxies", selection: $c.proxyMode) {
                ForEach(CCProxy.allCases) { m in
                    Text(m == .render && !ProxyRender.available ? "\(m.label) – needs ffmpeg" : m.label).tag(m)
                }
            }
            .disabled(c.armed)
            Button("Proxy folder name: \(CCPlan.proxyFolder) …") { editFolder = true }
                .disabled(c.proxyMode == .off)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                Text("Options")
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .buttonStyle(KeyButtonStyle())
        .help(optionsSummary)
        .popover(isPresented: $editFolder, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Proxy subfolder name").font(Theme.ui(12, .semibold))
                InsetField(label: "Proxy", text: $proxyFolder).frame(width: 200)
                Text("Created inside each footage folder.").font(Theme.ui(11)).foregroundStyle(Theme.muted)
            }
            .padding(14)
        }
    }

    private var optionsSummary: String {
        let proxies: String = {
            switch c.proxyMode {
            case .off: return "no proxies"
            case .card: return "camera proxies → \(CCPlan.proxyFolder)/"
            case .render: return ProxyRender.available ? "ProRes proxies → \(CCPlan.proxyFolder)/" : "ffmpeg missing (brew install ffmpeg)"
            }
        }()
        return ["Anti-duplicate " + (c.antiDuplicate ? "on" : "off"), c.autoEject ? "eject" : "don't eject", proxies].joined(separator: " · ")
    }

    /// Link: new folders get the number of an existing Footage/B-Roll/audio folder.
    private var numberRow: some View {
        let groups = c.groups
        return HStack(spacing: 10) {
            Button("New") { c.linkNumber = nil }
                .buttonStyle(KeyButtonStyle(kind: c.linkNumber == nil ? .accent : .plain, compact: true))
            Menu {
                let topics = CCPlan.topics(groups)
                if topics.isEmpty { Text("No numbered folders yet") }
                ForEach(topics) { t in
                    Button(t.menuTitle) { c.linkNumber = t.number }
                }
            } label: {
                Text(c.linkNumber.map { String(format: "Link to no. %02d", $0) } ?? "Link to existing …")
            }
            .menuStyle(.borderlessButton).fixedSize()
            .buttonStyle(KeyButtonStyle(kind: c.linkNumber != nil ? .accent : .plain, compact: true))
            Spacer()
            Text(numberHint(groups)).font(Theme.mono(10)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
        }
        .disabled(c.armed)
    }

    private func numberHint(_ groups: [CCPlan.Group]) -> String {
        guard let n = c.linkNumber else {
            return c.sessionNumber.map { String(format: "this run: no. %02d – audio gets the same", $0) }
                ?? "next free number · all cards of one run share it"
        }
        guard let t = CCPlan.topics(groups).first(where: { $0.number == n }) else { return "" }
        return "joins " + (t.titles.isEmpty ? "untitled" : t.titles.joined(separator: " / ")) + " · has " + t.sources.joined(separator: ", ")
    }

    // MARK: Connected cards

    private var connectedStrip: some View {
        HStack(spacing: 8) {
            label("CARDS")
            if c.connected.isEmpty {
                Text("No card connected").font(Theme.ui(12)).foregroundStyle(Theme.muted)
            }
            ForEach(c.connected) { card in
                HStack(spacing: 8) {
                    Image(systemName: card.audio ? "waveform" : "sdcard.fill").font(.system(size: 11, weight: .semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(card.name).font(Theme.ui(12, .semibold))
                            Text(card.camera.isEmpty ? "…" : card.camera).font(Theme.ui(11, .semibold)).foregroundStyle(Theme.muted)
                            Text(c.status(of: card)).font(Theme.mono(10)).foregroundStyle(Theme.muted)
                        }
                        if card.total > 0 {
                            HStack(spacing: 6) {
                                GeometryReader { g in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Theme.plateEdge)
                                        Capsule().fill(Theme.accent).frame(width: max(2, g.size.width * card.fill))
                                    }
                                }
                                .frame(width: 60, height: 4)
                                Text("\(fmtBytes(card.used)) of \(fmtBytes(card.total))").font(Theme.mono(9)).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Capsule().fill(Theme.key))
                .overlay(Capsule().strokeBorder(Theme.plateEdge, lineWidth: 1))
            }
            Spacer()
        }
        .padding(.horizontal, 14)
    }

    // MARK: Duplicate decision (always visible, never inside the scroll view)

    @ViewBuilder
    private func decision(_ j: CCState.Job) -> some View {
        if j.choosing { pickPanel(j) } else { dupPanel(j) }
    }

    /// Several interviews: which clip (or Zoom take) belongs to whom.
    private func pickPanel(_ j: CCState.Job) -> some View {
        let rest = j.audio ? "SFX" : "B-Roll"
        func choice(_ v: Int) -> String {
            guard v >= 0, v / 2 < j.targets.count else { return "Don't copy" }
            let t = j.targets[v / 2]
            return "\(t.name) · " + (v % 2 == 0 ? "Interview" : rest)
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.2.fill").font(.system(size: 16, weight: .bold))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(j.volume) · \(j.camera): which \(j.audio ? "take" : "clip") goes where?")
                        .font(Theme.ui(14, .semibold))
                    Text("Suggested: the \(j.targets.count) biggest are the interviews (in recording order), everything else → \(rest) of the closest interview.")
                        .font(Theme.ui(12)).foregroundStyle(Theme.muted)
                }
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(j.units) { u in
                        let who = j.pick[u.id] ?? -1
                        HStack(spacing: 10) {
                            Text(u.id).font(Theme.mono(11, who >= 0 && who % 2 == 0 ? .semibold : .regular))
                                .foregroundStyle(who < 0 ? Theme.muted : Theme.ink).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(u.date.formatted(date: .omitted, time: .shortened)).font(Theme.mono(11)).foregroundStyle(Theme.muted)
                            Text(fmtBytes(u.size)).font(Theme.mono(11)).foregroundStyle(Theme.muted).frame(width: 70, alignment: .trailing)
                            Picker("", selection: Binding(get: { who }, set: { c.setPick(j.id, unit: u.id, to: $0) })) {
                                ForEach(0..<(j.targets.count * 2), id: \.self) { v in Text(choice(v)).tag(v) }
                                Divider()
                                Text(choice(-1)).tag(-1)
                            }
                            .labelsHidden().frame(width: 260)
                        }
                    }
                }
            }
            .frame(height: min(260, CGFloat(j.units.count) * 30))
            HStack(spacing: 8) {
                Button("Copy") { c.answerPick(j.id, go: true) }
                    .buttonStyle(KeyButtonStyle(kind: .accent, compact: true))
                Button("Skip card") { c.answerPick(j.id, go: false) }
                    .buttonStyle(KeyButtonStyle(compact: true))
                Spacer()
            }
        }
        .plate(14)
    }

    private func dupPanel(_ j: CCState.Job) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 16, weight: .bold))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(j.volume): \(j.dupCount) of \(j.count) clips are already in the project")
                        .font(Theme.ui(14, .semibold))
                    Text("in \(j.dupWhere) · target: \(j.dest)")
                        .font(Theme.mono(11)).foregroundStyle(Theme.muted).lineLimit(2).truncationMode(.middle)
                }
            }
            HStack(spacing: 8) {
                Button("Copy new clips only") { c.answerDuplicates(j.id, .onlyNew) }
                    .buttonStyle(KeyButtonStyle(kind: .accent, compact: true))
                Button("Copy everything anyway") { c.answerDuplicates(j.id, .all) }
                    .buttonStyle(KeyButtonStyle(compact: true))
                Button("Skip card") { c.answerDuplicates(j.id, .skip) }
                    .buttonStyle(KeyButtonStyle(compact: true))
                Spacer()
            }
        }
        .plate(14)
    }

    // MARK: Rows

    private func slotRow(_ k: CCKind) -> some View {
        let j = c.slot(k)
        let phase = j?.phase
        let isNext = c.armed && c.missingKind == k
        return row(symbol: phase == .done ? "checkmark" : k.symbol, title: k.label, chip: j?.volume,
                   next: isNext, status: j.map(status) ?? "waiting", failed: phase == .failed,
                   dest: c.destText(k), job: j)
            .opacity(j == nil && !isNext ? 0.6 : 1)
    }

    private func jobRow(_ j: CCState.Job) -> some View {
        row(symbol: j.phase == .done ? "checkmark" : (j.camera == "Zoom" ? "waveform" : "video.fill"),
            title: j.camera.isEmpty ? "Reading card …" : j.camera, chip: j.volume, next: false,
            status: status(j), failed: j.phase == .failed, dest: j.dest.isEmpty ? "…" : j.dest, job: j)
    }

    private var brollHint: some View {
        HStack(spacing: 14) {
            KeyIcon(symbol: "square.stack.3d.down.right.fill", size: 40)
            VStack(alignment: .leading, spacing: 5) {
                Text("Insert cards – each gets its own folder").font(Theme.ui(14, .semibold))
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold, design: .rounded))
                    Text(c.nextBrollText)
                }
                .font(Theme.mono(11)).lineLimit(1).truncationMode(.head)
            }
            Spacer()
        }
        .plate(14)
    }

    private func row(symbol: String, title: String, chip: String?, next: Bool, status: String, failed: Bool,
                     dest: String, job: CCState.Job?) -> some View {
        HStack(spacing: 14) {
            KeyIcon(symbol: symbol, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(title).font(Theme.ui(14, .semibold))
                    if let chip, !chip.isEmpty { Chip(text: chip) }
                    if next { Chip(text: "insert now", accent: true) }
                    Spacer()
                    Text(status).font(Theme.mono(11)).foregroundStyle(failed ? Theme.accent : Theme.muted)
                }
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.system(size: 10, weight: .semibold, design: .rounded))
                    Text(dest)
                }
                .font(Theme.mono(11)).lineLimit(1).truncationMode(.head)
                if let j = job, !j.restDest.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "film.stack").font(.system(size: 10, weight: .semibold, design: .rounded))
                        Text("rest as B-roll → " + j.restDest)
                    }
                    .font(Theme.mono(11)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                }
                if let j = job, j.phase == .waiting {
                    Text("Waiting for your decision above").font(Theme.ui(12, .semibold))
                } else if let j = job, j.phase == .copying {
                    KeyProgress(value: j.progress, segments: 24)
                    if !j.speed.isEmpty { Text(j.speed).font(Theme.mono(10)).foregroundStyle(Theme.muted) }
                } else if let j = job, !j.note.isEmpty {
                    Text(j.note).font(Theme.ui(12)).foregroundStyle(Theme.muted)
                }
                if let j = job, j.proxyTotal > 0, j.phase != .reading {
                    proxyLine(j)
                }
            }
        }
        .plate(14)
    }

    private func proxyLine(_ j: CCState.Job) -> some View {
        let running = j.proxyPending > 0
        let fraction = (Double(j.proxyDone + j.proxyFailed) + (running ? j.proxyProgress : 0)) / Double(max(1, j.proxyTotal))
        return HStack(spacing: 8) {
            Image(systemName: running ? "gearshape.2.fill" : "checkmark")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
            Text("Proxies \(j.proxyDone)/\(j.proxyTotal)" + (j.proxyFailed > 0 ? " · \(j.proxyFailed) failed" : "")
                 + (running ? "" : " · done"))
                .font(Theme.mono(10))
            if running { KeyProgress(value: fraction, segments: 16).frame(maxWidth: 180) }
        }
        .foregroundStyle(j.proxyFailed > 0 ? Theme.accent : Theme.muted)
    }

    private func status(_ j: CCState.Job) -> String {
        switch j.phase {
        case .reading: return "reading …"
        case .waiting: return j.choosing ? "whose clips?" : "duplicates?"
        case .copying: return "\(j.count) files · \(fmtBytes(j.bytes))"
        case .done: return "done · \(fmtBytes(j.bytes))"
        case .failed: return "incomplete"
        }
    }

    // MARK: Project overview

    private var overviewPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("IN PROJECT").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.muted)
                Spacer()
                if c.overviewLoading { ProgressView().controlSize(.mini) }
                Button { c.refreshOverview() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Reload")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if c.overview.isEmpty {
                        Text(c.projectURL == nil ? "No project chosen" : "Nothing copied yet")
                            .font(Theme.ui(12)).foregroundStyle(Theme.muted)
                    }
                    ForEach(c.overview) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.number.map { String(format: "No. %02d", $0) } ?? "Unnumbered")
                                .font(Theme.mono(11, .semibold))
                                .foregroundStyle(r.number != nil && r.number == (c.linkNumber ?? c.sessionNumber) ? Theme.accent : Theme.ink)
                            ForEach(r.entries) { e in
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.name).font(Theme.ui(12)).lineLimit(1).truncationMode(.middle)
                                    Text("\(e.place) · \(e.files) files · \(fmtBytes(e.bytes))")
                                        .font(Theme.mono(9)).foregroundStyle(Theme.muted)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
        }
        .plate(14)
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(hint).font(Theme.ui(12)).foregroundStyle(Theme.muted).lineLimit(2)
                Spacer()
                if c.busy || c.proxyPending > 0 {
                    Button("Cancel all") { c.cancel() }.buttonStyle(KeyButtonStyle())
                } else {
                    Button("Reset") { c.reset() }.buttonStyle(KeyButtonStyle()).disabled(c.jobs.isEmpty)
                }
                Button(c.armed ? "Stop" : "Start") { c.armed.toggle() }
                    .buttonStyle(KeyButtonStyle(kind: c.armed ? .plain : .accent, wide: true))
                    .disabled(!c.armed && (!c.canArm || c.allDone))
                    .keyboardShortcut(.return, modifiers: .command)
            }
            if let m = c.message { Text(m).font(Theme.ui(12)).foregroundStyle(Theme.ink) }
        }
        .plate(14)
    }

    private var hint: String {
        if !c.isMulti && c.projectURL == nil { return "Choose a project folder." }
        if c.mode == .interview && !c.isMulti && c.cleanTitle.isEmpty { return "Enter a title – folder names are built from it." }
        if c.isMulti && !c.multiReady { return "Several interviews: choose a project and a title for every interview." }
        if c.allDone { return "Done. Reset for the next shoot." }
        if !c.waiting.isEmpty { return "A card is waiting for your decision." }
        if c.busy { return "Don't pull cards while copying. More cards can go in in parallel." }
        if c.proxyPending > 0 { return "Proxies are rendered from the copies – cards can already come out." }
        if c.armed { return "Ready – insert cards, several at once is fine. Copying starts immediately." }
        return "Press Start. Cards already inserted are copied too. Nothing is ever deleted from the cards."
    }
}

/// Overall progress. Each finished card turns its own bar green; the panel itself stays neutral
/// until the new card is inserted – then copying starts at once.
struct CCOverall: View {
    @EnvironmentObject var c: CCState
    static let cells = 12
    /// Only set by `--snapshot` (used to be a blink frame); has no effect anymore.
    static var snapshotTick: Int?
    /// Calm green: "next card can go in".
    static let go = Color(hex: 0x22B455)

    var body: some View { content(ready: c.swapReady) }

    private struct Seg: Identifiable { let id: String; let label: String; let phase: CCState.Phase?; let progress: Double; let next: Bool }

    private var segments: [Seg] {
        if c.mode == .interview {
            return CCKind.allCases.map { k in
                let j = c.slot(k)
                return Seg(id: k.id, label: k.suffix, phase: j?.phase, progress: j?.progress ?? 0, next: c.missingKind == k)
            }
        }
        // Footage/B-Roll: the latest cards plus an empty field for the next one
        let js = c.jobs.suffix(5).map { j in
            Seg(id: j.id.uuidString, label: j.number.map { String(format: "%02d %@", $0, j.camera) } ?? j.camera,
                phase: j.phase, progress: j.progress, next: false)
        }
        return js + [Seg(id: "next", label: "NEXT", phase: nil, progress: 0, next: true)]
    }

    private func content(ready: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if ready { Image(systemName: "arrow.down.to.line.circle.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(Self.go) }
                Text(title).font(Theme.ui(ready ? 20 : 16, .heavy))
                Text(subtitle).font(Theme.mono(12)).opacity(0.8)
                Spacer()
                Text(c.mode == .interview ? "\(c.doneCount)/\(CCKind.allCases.count)" : "\(c.doneCount) done")
                    .font(Theme.mono(13, .semibold))
            }
            HStack(spacing: 10) {
                ForEach(segments) { s in
                    VStack(alignment: .leading, spacing: 5) {
                        cells(s, ready: ready).frame(height: 16, alignment: .bottom)
                        Text(s.label.uppercased()).font(Theme.mono(9, .semibold)).opacity(0.75).lineLimit(1)
                    }
                }
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(14)
        .background(panelShape.fill(Theme.plate))
        .overlay(panelShape.strokeBorder(Theme.plateEdge, lineWidth: 1))
        .animation(.easeInOut(duration: 0.3), value: ready)
    }

    private var panelShape: AnyInsettableShape {
        AnyInsettableShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Done = all cells green, while copying up to the progress. The next card's field gets a green outline.
    private func cells(_ s: Seg, ready: Bool) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<Self.cells, id: \.self) { i in
                let on: Bool = {
                    switch s.phase {
                    case .done: return true
                    case .copying: return Double(i) < s.progress * Double(Self.cells)
                    default: return false
                    }
                }()
                let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                // A finished card turns its own bar green; the next slot gets a green outline when it can go in.
                let fill: Color = on ? (s.phase == .done ? Self.go : Theme.accent) : Theme.key
                shape.fill(fill)
                    .overlay(shape.strokeBorder(ready && s.next ? Self.go : Theme.plateEdge,
                                                lineWidth: on ? 0 : (ready && s.next ? 1.5 : 1)))
            }
        }
    }

    private var title: String {
        if c.allDone { return "Done" }
        if c.swapReady { return "Next card in" }
        if c.jobs.contains(where: { $0.phase == .waiting && $0.choosing }) { return "Assign the clips – please decide" }
        if c.jobs.contains(where: { $0.phase == .waiting }) { return "Possible duplicates – please decide" }
        let copying = c.active.filter { $0.phase == .copying }
        if !copying.isEmpty {
            let names = copying.map { $0.kind?.suffix ?? $0.camera }.joined(separator: " + ")
            let p = copying.reduce(0.0) { $0 + $1.progress * Double($1.bytes) } / max(1, Double(copying.reduce(0) { $0 + $1.bytes }))
            return "Copying \(names) · \(Int(p * 100)) %"
        }
        if c.busy { return "Reading card …" }
        if c.armed { return "Insert card" }
        return "Ready"
    }

    private var subtitle: String {
        if c.allDone { return c.cleanTitle }
        if c.mode == .interview, c.armed, let k = c.missingKind { return "missing: \(k.label)" }
        if c.mode.numbered, c.armed { return "next card → new folder" + proxyTail }
        if c.proxyPending > 0 { return "Proxies \(c.proxyDone)/\(c.proxyTotal)" }
        return ""
    }

    private var proxyTail: String {
        c.proxyPending > 0 ? " · Proxies \(c.proxyDone)/\(c.proxyTotal)" : ""
    }
}

/// Type-erased insettable shape for the overall panel.
struct AnyInsettableShape: InsettableShape {
    private let _path: @Sendable (CGRect) -> Path
    private let _inset: @Sendable (CGFloat) -> AnyInsettableShape
    init<S: InsettableShape>(_ s: S) where S: Sendable {
        _path = { s.path(in: $0) }
        _inset = { AnyInsettableShape(s.inset(by: $0)) }
    }
    func path(in rect: CGRect) -> Path { _path(rect) }
    func inset(by amount: CGFloat) -> AnyInsettableShape { _inset(amount) }
}

/// "New project": name + location, created from the template (Settings) or the built-in structure.
struct NewProjectSheet: View {
    @EnvironmentObject var c: CCState
    /// Several interviews: the row that gets the new project (nil = main project).
    var target: UUID? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var parent: URL? = CCPlan.projectsRoot
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New project").font(Theme.ui(17, .bold))
            InsetField(label: "Project name", text: $name)
            HStack(spacing: 8) {
                Text("in").foregroundStyle(Theme.muted)
                Text(parent.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "choose a folder …")
                    .font(Theme.mono(11)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Change …") { pickParent() }.buttonStyle(KeyButtonStyle(compact: true))
            }
            Text(CCPlan.templateFolder.map { "Template: " + $0.lastPathComponent } ?? "Template: built-in folder structure (set your own in Settings)")
                .font(Theme.ui(11)).foregroundStyle(Theme.muted)
            if let error { Text(error).font(Theme.ui(12, .semibold)).foregroundStyle(Theme.accent) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(KeyButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Create") { create() }
                    .buttonStyle(KeyButtonStyle(kind: .accent))
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || parent == nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func pickParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Create project here"
        panel.directoryURL = parent
        if panel.runModal() == .OK, let u = panel.url { parent = u }
    }

    private func create() {
        guard let parent else { return }
        if let e = c.createProject(named: name, in: parent, for: target) { error = e } else { dismiss() }
    }
}
