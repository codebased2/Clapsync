import Foundation

struct Rational: Hashable, Comparable {
    var num: Int
    var den: Int
    var value: Double { Double(num) / Double(den) }
    var timebase: Int { Int(value.rounded()) }
    var isNTSC: Bool { den == 1001 }
    var label: String {
        if isNTSC { return String(format: "%.3f", value) }
        if den == 1 { return "\(num)" }
        return String(format: "%.3f", value)
    }
    var longLabel: String { isNTSC ? "\(label) fps (NTSC, drop-frame rate)" : "\(label) fps" }
    static func < (a: Rational, b: Rational) -> Bool { a.value < b.value }

    static let standard: [Rational] = [
        Rational(num: 24000, den: 1001), Rational(num: 24, den: 1), Rational(num: 25, den: 1),
        Rational(num: 30000, den: 1001), Rational(num: 30, den: 1), Rational(num: 48, den: 1),
        Rational(num: 50, den: 1), Rational(num: 60000, den: 1001), Rational(num: 60, den: 1),
        Rational(num: 120, den: 1),
    ]

    /// Snap a measured rate to a standard rate within `tolerance` (fraction), else keep it to 3 decimals.
    static func snap(_ v: Double, tolerance: Double) -> Rational? {
        guard v > 0, v.isFinite else { return nil }
        let best = standard.min { abs($0.value - v) < abs($1.value - v) }!
        if abs(best.value - v) / best.value <= tolerance { return best }
        return nil
    }
}

enum MediaKind: String { case video, audio }

struct AudioStreamInfo: Hashable { var channels: Int; var sampleRate: Int }

struct MediaInfo: Identifiable, Hashable {
    let id = UUID()
    var url: URL
    var kind: MediaKind
    var duration: Double
    var fps: Rational?
    var measuredFPS: Double = 0
    var width = 0
    var height = 0
    var audio: [AudioStreamInfo] = []
    var camera = ""                 // track this clip belongs to (from its folder or filename)
    var recordedAt: Date? = nil       // best guess of recording start, for ordering
    var originalDate: Date? = nil     // recording start, only when the file is provably a camera original
    var name: String { url.lastPathComponent }
    var hasAudio: Bool { !audio.isEmpty }

    var audioSummary: String {
        if audio.isEmpty { return "no audio" }
        if audio.count == 1 {
            let c = audio[0].channels
            return c == 1 ? "mono" : c == 2 ? "stereo" : "\(c) ch"
        }
        return audio.map { $0.channels == 1 ? "mono" : $0.channels == 2 ? "stereo" : "\($0.channels)ch" }
            .joined(separator: " + ")
    }
}

func formatDuration(_ s: Double) -> String {
    let t = Int(s.rounded())
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

// MARK: - Camera naming

enum CameraNaming {
    /// Folder names that say nothing about which camera shot the file (card structures etc.).
    static let generic: Set<String> = ["dcim", "private", "m4root", "clip", "clips", "avchd", "bdmv", "stream",
                                        "contents", "xdroot", "sub", "thmbnl", "general", "media", "card",
                                        "misc", "hvr", "avf_info", "camera", "cameras"]

    static func isGeneric(_ name: String) -> Bool {
        let n = name.lowercased()
        if generic.contains(n) { return true }
        // 100CANON, 101MSDCF, 100GOPRO, 100MEDIA, 100_FUJI ...
        if n.count >= 4, n.prefix(3).allSatisfy({ $0.isNumber }) { return true }
        return false
    }

    /// Name of the deepest folder that holds every file, skipping card folders such as DCIM or CLIP.
    static func projectName(_ urls: [URL]) -> String {
        guard var common = urls.first?.deletingLastPathComponent().standardizedFileURL.pathComponents else { return "Clapsync" }
        for u in urls.dropFirst() {
            let d = u.deletingLastPathComponent().standardizedFileURL.pathComponents
            var n = 0
            while n < min(common.count, d.count) && common[n] == d[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        return common.last { !isGeneric($0) && $0 != "/" && $0 != "Volumes" } ?? "Clapsync"
    }

    /// Leading letters of a file name: A001C003 -> A, IMG_1234 -> IMG, GX010023 -> GX, ZOOM0001 -> ZOOM.
    static func filePrefix(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let letters = base.prefix { $0.isLetter }
        return letters.isEmpty ? "Camera" : letters.uppercased()
    }

    /// Assigns a camera name to every file: the first meaningful folder below the folder all files share,
    /// or the filename prefix when files sit directly in that shared folder.
    static func assign(_ media: inout [MediaInfo]) {
        guard !media.isEmpty else { return }
        let dirs = media.map { $0.url.deletingLastPathComponent().standardizedFileURL.pathComponents }
        var common = dirs[0]
        for d in dirs.dropFirst() {
            var n = 0
            while n < min(common.count, d.count) && common[n] == d[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        for k in media.indices {
            let rel = Array(dirs[k].dropFirst(common.count))
            if let name = rel.first(where: { !isGeneric($0) }) {
                media[k].camera = name
            } else if let first = rel.first {
                media[k].camera = first
            } else {
                media[k].camera = filePrefix(media[k].name)
            }
        }
    }
}

// MARK: - Recording times

enum RecordingClock {
    /// A camera finishes writing a file the moment it stops recording, so for an original
    /// (last modified) - (created) = duration. An exported or re-encoded clip fails that test, and its
    /// date is the day of the export, so it must not be used. Whole half-hour differences are allowed:
    /// memory cards often store local time.
    static func originalStart(created: Date, modified: Date, duration: Double) -> Date? {
        let gap = modified.timeIntervalSince(created)
        // some cameras stamp the start of the recording, a few the end
        for (expected, start) in [(duration, created), (0, created.addingTimeInterval(-duration))] {
            let off = gap - expected
            let zone = (off / 1800).rounded() * 1800
            if abs(off - zone) <= 10 && abs(off) <= 14 * 3600 { return start }
        }
        return nil
    }
}
