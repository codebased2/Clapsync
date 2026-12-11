// Premiere Pro / Final Cut Pro 7 XML (xmeml v4) writer.
//  * Audio comes in as ORIGINAL: one stereo stream stays ONE stereo clip linked to its video
//    (never split onto A1/A2); separate streams become separate tracks.
//  * No transitions or audio crossfades are ever written (Premiere can't import them).
//  * Frame rate is written exactly: 23.976 = timebase 24 + ntsc TRUE, 24 = timebase 24 + ntsc FALSE.
import Foundation

struct PlacedClip {
    var media: MediaInfo
    var start: Double                 // seconds on the sequence
    var laneKey = ""                  // clips with the same key share track(s): one camera = one track
    fileprivate var startF = 0
    fileprivate var durF = 0
    fileprivate var lane = 0
    fileprivate var tracks: [(fileTrack: Int, stereo: Bool)] = []
    fileprivate var aBase = 0
    fileprivate var vid = ""
    fileprivate var aids: [String] = []
    init(media: MediaInfo, start: Double) { self.media = media; self.start = start }
}

struct ExportOptions {
    var fps: Rational
    var splitRecorderChannels = false
    var disableCameraAudio = false
    var size: (Int, Int) = (1920, 1080)
}

final class XMLWriter {
    private var out = ""
    private var depth = 0
    private var clipCounter = 1
    private var seqCounter = 1
    private var fileIDs: [URL: Int] = [:]
    private func fileNumber(_ u: URL) -> Int {
        if let n = fileIDs[u] { return n }
        let n = fileIDs.count + 1; fileIDs[u] = n; return n
    }
    private var filesWritten = Set<URL>()
    let opt: ExportOptions

    init(options: ExportOptions) { opt = options }

    private func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    private func pad() -> String { String(repeating: "  ", count: depth) }
    private func open(_ tag: String, _ attrs: [(String, String)] = []) {
        let a = attrs.map { " \($0.0)=\"\(esc($0.1))\"" }.joined()
        out += "\(pad())<\(tag)\(a)>\n"; depth += 1
    }
    private func close(_ tag: String) { depth -= 1; out += "\(pad())</\(tag)>\n" }
    private func leaf(_ tag: String, _ v: String) { out += "\(pad())<\(tag)>\(esc(v))</\(tag)>\n" }
    private func leaf(_ tag: String, _ v: Int) { leaf(tag, String(v)) }
    private func empty(_ tag: String, _ attrs: [(String, String)]) {
        let a = attrs.map { " \($0.0)=\"\(esc($0.1))\"" }.joined()
        out += "\(pad())<\(tag)\(a)/>\n"
    }

    private func rate(_ r: Rational) {
        open("rate"); leaf("timebase", r.timebase); leaf("ntsc", r.isNTSC ? "TRUE" : "FALSE"); close("rate")
    }
    private func timecode(_ r: Rational) {
        open("timecode"); rate(r); leaf("string", "00:00:00:00"); leaf("frame", 0); leaf("displayformat", "NDF"); close("timecode")
    }

    static func pathURL(_ url: URL) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "&?#;"))
        let p = url.standardizedFileURL.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.path
        return "file://localhost" + p
    }

    private func audioTracks(_ m: MediaInfo) -> [(Int, Bool)] {
        var r: [(Int, Bool)] = []
        var idx = 0
        for s in m.audio {
            if s.channels == 2 && !(opt.splitRecorderChannels && m.kind == .audio) {
                idx += 1; r.append((idx, true))
            } else {
                for _ in 0..<max(1, s.channels) { idx += 1; r.append((idx, false)) }
            }
        }
        return r
    }

    func document(projectName: String, sequences: [(String, [PlacedClip])]) -> String {
        out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE xmeml>\n"
        open("xmeml", [("version", "4")])
        open("project"); leaf("name", projectName); open("children")
        for (name, items) in sequences { sequence(name, items) }
        close("children"); close("project")
        close("xmeml")
        return out
    }

    private func sequence(_ name: String, _ input: [PlacedClip]) {
        let fps = opt.fps, f = fps.value
        var items = input
        for k in items.indices {
            items[k].startF = Int((items[k].start * f).rounded())
            items[k].durF = max(1, Int((items[k].media.duration * f).rounded()))
            items[k].tracks = audioTracks(items[k].media).map { (fileTrack: $0.0, stereo: $0.1) }
        }
        items.sort { ($0.startF, $0.media.name) < ($1.startF, $1.media.name) }

        // lane keys in the order the caller supplied them (callers pass clips camera by camera)
        var keyOrder: [String] = []
        for it in input {
            let k = "\(it.media.kind.rawValue)|\(it.laneKey)"
            if !keyOrder.contains(k) { keyOrder.append(k) }
        }
        func pack(_ kind: MediaKind) -> Int {
            var total = 0
            for key in keyOrder where key.hasPrefix("\(kind.rawValue)|") {
                var ends: [Int] = []
                for k in items.indices where "\(items[k].media.kind.rawValue)|\(items[k].laneKey)" == key {
                    if let li = ends.firstIndex(where: { items[k].startF >= $0 }) {
                        items[k].lane = total + li; ends[li] = items[k].startF + items[k].durF
                    } else {
                        items[k].lane = total + ends.count; ends.append(items[k].startF + items[k].durF)
                    }
                }
                total += ends.count
            }
            return total
        }
        let nv = pack(.video), na = pack(.audio)
        var base: [String: Int] = [:]
        var next = 1
        for (kind, n) in [(MediaKind.video, nv), (MediaKind.audio, na)] {
            for lane in 0..<n {
                let w = items.filter { $0.media.kind == kind && $0.lane == lane }.map { $0.tracks.count }.max() ?? 0
                base["\(kind)\(lane)"] = next; next += w
            }
        }
        var trackStereo: [Int: Bool] = [:]
        for k in items.indices {
            items[k].aBase = base["\(items[k].media.kind)\(items[k].lane)"]!
            for t in items[k].tracks {
                let tn = items[k].aBase + t.fileTrack - 1
                trackStereo[tn] = (trackStereo[tn] ?? false) || t.stereo
            }
            items[k].vid = "clipitem-\(clipCounter)"; clipCounter += 1
            items[k].aids = items[k].tracks.map { _ in defer { clipCounter += 1 }; return "clipitem-\(clipCounter)" }
        }
        let seqFrames = items.map { $0.startF + $0.durF }.max() ?? 1
        let nAudioTracks = trackStereo.keys.max() ?? 0

        // index helpers for links
        func vIndex(_ k: Int) -> Int {
            items.indices.filter { items[$0].media.kind == .video && items[$0].lane == items[k].lane }.firstIndex(of: k)! + 1
        }
        func aClips(_ t: Int) -> [(Int, Int)] {    // (item index, track slot) on audio track t, ordered
            var r: [(Int, Int)] = []
            for k in items.indices {
                for (s, tr) in items[k].tracks.enumerated() where items[k].aBase + tr.fileTrack - 1 == t { r.append((k, s)) }
            }
            return r
        }
        func aIndex(_ k: Int, _ t: Int) -> Int { aClips(t).firstIndex { $0.0 == k }! + 1 }

        func links(_ k: Int) {
            let it = items[k]
            if it.media.kind == .video {
                open("link"); leaf("linkclipref", it.vid); leaf("mediatype", "video")
                leaf("trackindex", it.lane + 1); leaf("clipindex", vIndex(k)); close("link")
            }
            for (s, tr) in it.tracks.enumerated() {
                let t = it.aBase + tr.fileTrack - 1
                open("link"); leaf("linkclipref", it.aids[s]); leaf("mediatype", "audio")
                leaf("trackindex", t); leaf("clipindex", aIndex(k, t)); leaf("groupindex", 1); close("link")
            }
        }

        func file(_ m: MediaInfo) {
            let fid = fileNumber(m.url)
            if filesWritten.contains(m.url) { empty("file", [("id", "file-\(fid)")]); return }
            filesWritten.insert(m.url)
            open("file", [("id", "file-\(fid)")])
            leaf("name", m.name)
            leaf("pathurl", XMLWriter.pathURL(m.url))
            let fr = (m.kind == .video ? m.fps : nil) ?? fps
            rate(fr)
            leaf("duration", max(1, Int((m.duration * fr.value).rounded())))
            timecode(fr)
            open("media")
            if m.kind == .video {
                open("video"); open("samplecharacteristics"); rate(fr)
                leaf("width", m.width); leaf("height", m.height); close("samplecharacteristics"); close("video")
            }
            if let a0 = m.audio.first {
                let total = m.audio.reduce(0) { $0 + $1.channels }
                open("audio"); open("samplecharacteristics"); leaf("depth", 16); leaf("samplerate", a0.sampleRate)
                close("samplecharacteristics"); leaf("channelcount", total)
                if total == 2 && m.audio.count == 1 { leaf("layout", "stereo") } else if total == 1 { leaf("layout", "mono") }
                close("audio")
            }
            close("media")
            close("file")
        }

        func clip(_ id: String, _ k: Int, video: Bool, sourceTrack: Int? = nil) {
            let it = items[k]
            var attrs = [("id", id)]
            if let st = sourceTrack, let slot = it.tracks.firstIndex(where: { $0.fileTrack == st }) {
                attrs.append(("premiereChannelType", it.tracks[slot].stereo ? "stereo" : "mono"))
            }
            open("clipitem", attrs)
            leaf("masterclipid", "masterclip-\(fileNumber(it.media.url))")
            leaf("name", it.media.name)
            let enabled = video || !(opt.disableCameraAudio && it.media.kind == .video)
            leaf("enabled", enabled ? "TRUE" : "FALSE")
            leaf("duration", it.durF)
            rate(fps)
            leaf("start", it.startF); leaf("end", it.startF + it.durF)
            leaf("in", 0); leaf("out", it.durF)
            if video { leaf("alphatype", "none") }
            file(it.media)
            if let st = sourceTrack {
                open("sourcetrack"); leaf("mediatype", "audio"); leaf("trackindex", st); close("sourcetrack")
            }
            links(k)
            close("clipitem")
        }

        open("sequence", [("id", "sequence-\(seqCounter)")]); seqCounter += 1
        leaf("name", name)
        leaf("duration", seqFrames)
        rate(fps)
        timecode(fps)
        open("media")
        open("video")
        open("format"); open("samplecharacteristics"); rate(fps)
        leaf("width", opt.size.0); leaf("height", opt.size.1); leaf("anamorphic", "FALSE")
        leaf("pixelaspectratio", "square"); leaf("fielddominance", "none")
        close("samplecharacteristics"); close("format")
        for lane in 0..<nv {
            open("track")
            for k in items.indices where items[k].media.kind == .video && items[k].lane == lane {
                clip(items[k].vid, k, video: true)
            }
            leaf("enabled", "TRUE"); leaf("locked", "FALSE")
            close("track")
        }
        close("video")
        open("audio")
        leaf("numOutputChannels", 2)
        open("format"); open("samplecharacteristics"); leaf("depth", 16); leaf("samplerate", 48000)
        close("samplecharacteristics"); close("format")
        open("outputs")
        for ch in 1...2 {
            open("group"); leaf("index", ch); leaf("numchannels", 1); leaf("downmix", 0)
            open("channel"); leaf("index", ch); close("channel"); close("group")
        }
        close("outputs")
        if nAudioTracks > 0 {
            for t in 1...nAudioTracks {
                let stereo = trackStereo[t] ?? false
                open("track", [("currentExplodedTrackIndex", "0"), ("totalExplodedTrackCount", "1"),
                               ("premiereTrackType", stereo ? "Stereo" : "Mono")])
                for (k, s) in aClips(t) {
                    clip(items[k].aids[s], k, video: false, sourceTrack: items[k].tracks[s].fileTrack)
                }
                leaf("enabled", "TRUE"); leaf("locked", "FALSE")
                if !stereo { leaf("outputchannelindex", (t - 1) % 2 + 1) }
                close("track")
            }
        }
        close("audio")
        close("media")
        close("sequence")
    }
}
