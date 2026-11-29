import Foundation

/// Render proxies: ProRes 422 Proxy, at most 720 lines high, all audio tracks, timecode kept.
/// Same file name as the clip (just .mov) so Premiere/Resolve match them automatically.
/// Needs ffmpeg (Homebrew). Rendered from the finished copy, not from the card –
/// so the card can come out while proxies are still rendering.
enum ProxyRender {
    static let ffmpeg: String? = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static var ffprobe: String? {
        guard let f = ffmpeg else { return nil }
        let p = (f as NSString).deletingLastPathComponent + "/ffprobe"
        return FileManager.default.isExecutableFile(atPath: p) ? p : nil
    }

    static var available: Bool { ffmpeg != nil }

    /// Name of the proxy subfolder (editable on both pages, stored once).
    static let folderKey = "proxy.folder"
    static var folderName: String {
        let raw = UserDefaults.standard.string(forKey: folderKey) ?? ""
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return clean.isEmpty || clean.hasPrefix(".") ? "Proxy" : clean
    }

    /// Is this a clip a proxy gets rendered from?
    static func isClip(_ u: URL) -> Bool { CCPlan.videoExt.contains(u.pathExtension.lowercased()) }

    /// Clip „FX6_A001C001.MXF“ → „<dir>/FX6_A001C001.mov“
    static func target(for clip: URL, in dir: URL) -> URL {
        dir.appendingPathComponent(clip.deletingPathExtension().lastPathComponent + ".mov")
    }

    /// Duration in seconds (for the progress display), 0 if unknown.
    static func duration(_ u: URL) -> Double {
        Double(probe(u, ["-show_entries", "format=duration"])) ?? 0
    }

    /// Video-Codec des Clips („h264“, „hevc“ …).
    static func codec(_ u: URL) -> String {
        probe(u, ["-select_streams", "v:0", "-show_entries", "stream=codec_name"])
    }

    private static func probe(_ u: URL, _ args: [String]) -> String {
        guard let probe = ffprobe else { return "" }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: probe)
        p.arguments = ["-v", "error"] + args + ["-of", "default=nw=1:nk=1", u.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// Renders a proxy via a .part file. If the proxy already exists, nothing happens.
    /// Hardware encoder (VideoToolbox) first, software encoder on failure.
    @discardableResult
    static func render(_ src: URL, to dst: URL, flag: CancelFlag, progress: (Double) -> Void = { _ in }) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) { progress(1); return true }
        guard let ff = ffmpeg else { return false }
        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dst.appendingPathExtension("part")
        let total = duration(src)
        // HEVC (FX3 XAVC HS) decodes ~2× faster in hardware; H.264 (XAVC S / XAVC-I) is faster in software.
        let hw = codec(src) == "hevc" ? ["-hwaccel", "videotoolbox"] : []
        for enc in ["prores_videotoolbox", "prores_ks"] {
            if flag.cancelled { break }
            try? fm.removeItem(at: tmp)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ff)
            p.arguments = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error",
                           ] + hw + ["-i", src.path,
                           "-map", "0:v:0", "-map", "0:a?",
                           "-vf", "scale=-2:'min(720,ih)'",
                           "-c:v", enc, "-profile:v", "0",
                           "-c:a", "pcm_s16le",
                           "-map_metadata", "0",
                           "-progress", "pipe:1", "-nostats",
                           "-f", "mov", tmp.path]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { continue }
            let h = out.fileHandleForReading
            while true {
                let d = h.availableData
                if d.isEmpty { break }
                if flag.cancelled { p.terminate() }
                // „out_time_us=12345678“
                for line in String(decoding: d, as: UTF8.self).split(separator: "\n") where line.hasPrefix("out_time_us=") {
                    if total > 0, let us = Double(line.dropFirst(12)) { progress(min(1, us / 1e6 / total)) }
                }
            }
            p.waitUntilExit()
            if flag.cancelled { break }
            if p.terminationStatus == 0, (try? fm.moveItem(at: tmp, to: dst)) != nil { progress(1); return true }
        }
        try? fm.removeItem(at: tmp)
        return false
    }
}
