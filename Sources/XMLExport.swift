// Premiere Pro / Final Cut Pro 7 XML (xmeml v4) writer.
//
// Audio follows the layout Premiere Pro itself writes (and reads back) in FCP7 XML:
//  * A file with ONE stereo stream (iPhone .MOV, most cameras, stereo WAV) becomes ONE stereo clip.
//    In the XML, Premiere spells a stereo track as an "exploded" pair: two <track>s marked
//    premiereTrackType="Stereo" with currentExplodedTrackIndex 0 and 1 (totalExplodedTrackCount 2),
//    holding the left (<sourcetrack> 1) and right (<sourcetrack> 2) halves of the clip, each marked
//    premiereChannelType="stereo", on a sequence with explodedTracks="true". Premiere joins the pair
//    back into a single stereo track with a single stereo clip on import.
//  * Mono and multichannel files get one mono track per channel, and the file lists each channel
//    as its own <audio> with <audiochannel><sourcechannel>; otherwise Premiere plays channel 1 only.
//  * Clip <in>/<out>/<duration> count frames at the clip's own rate (so 25p clips stay correct in a
//    23.976 sequence); <start>/<end> count sequence frames.
//  * No transitions or audio crossfades are ever written (Premiere can't import audio crossfades).
//  * Frame rate is exact: 23.976 = timebase 24 + ntsc TRUE, 24 = timebase 24 + ntsc FALSE.
import Foundation

enum StereoStyle: String, CaseIterable {
    case premiereNative   // exploded stereo pair: the way Premiere writes it (default)
    case singleTrack      // one track per stereo clip with sourcetrack 1 (older method)
}

struct PlacedClip {
    var media: MediaInfo
    var start: Double                 // seconds on the sequence
    var laneKey = ""                  // clips with the same key share track(s): one camera = one track
    init(media: MediaInfo, start: Double) { self.media = media; self.start = start }
}

struct ExportOptions {
    var fps: Rational
    var splitRecorderChannels = false
    var disableCameraAudio = false
    var stereoStyle: StereoStyle = .premiereNative
    var size: (Int, Int) = (1920, 1080)
}

final class XMLWriter {
    let opt: ExportOptions
    private var out = ""
    private var depth = 0
    private var clipCounter = 1
    private var seqCounter = 1
    private var fileIDs: [URL: Int] = [:]
    private var filesWritten = Set<URL>()

    init(options: ExportOptions) { opt = options }

    // MARK: writing helpers

    private func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    private func pad() -> String { String(repeating: "  ", count: depth) }
    private func attrs(_ a: [(String, String)]) -> String { a.map { " \($0.0)=\"\(esc($0.1))\"" }.joined() }
    private func open(_ tag: String, _ a: [(String, String)] = []) { out += "\(pad())<\(tag)\(attrs(a))>\n"; depth += 1 }
    private func close(_ tag: String) { depth -= 1; out += "\(pad())</\(tag)>\n" }
    private func leaf(_ tag: String, _ v: String) { out += "\(pad())<\(tag)>\(esc(v))</\(tag)>\n" }
    private func leaf(_ tag: String, _ v: Int) { leaf(tag, String(v)) }
    private func empty(_ tag: String, _ a: [(String, String)]) { out += "\(pad())<\(tag)\(attrs(a))/>\n" }
    private func rate(_ r: Rational) {
        open("rate"); leaf("timebase", r.timebase); leaf("ntsc", r.isNTSC ? "TRUE" : "FALSE"); close("rate")
    }
    private func fileNumber(_ u: URL) -> Int {
        if let n = fileIDs[u] { return n }
        let n = fileIDs.count + 1; fileIDs[u] = n; return n
    }

    static func pathURL(_ url: URL) -> String {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "&?#;"))
        let p = url.standardizedFileURL.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? url.path
        return "file://localhost" + p
    }

    // MARK: audio layout

    /// One audio clipitem: which channel of the file it plays, and whether it is half of a stereo pair.
    struct Chan { var source: Int; var pair: Int?; var stereoSingle = false }

    /// The file is one stereo stream that should stay a stereo clip.
    func isStereoFile(_ m: MediaInfo) -> Bool {
        m.audio.count == 1 && m.audio[0].channels == 2 && !(opt.splitRecorderChannels && m.kind == .audio)
    }

    func channels(_ m: MediaInfo) -> [Chan] {
        if isStereoFile(m) {
            switch opt.stereoStyle {
            case .premiereNative: return [Chan(source: 1, pair: 0), Chan(source: 2, pair: 1)]
            case .singleTrack: return [Chan(source: 1, pair: nil, stereoSingle: true)]
            }
        }
        let total = m.audio.reduce(0) { $0 + max(1, $1.channels) }
        return (0..<total).map { Chan(source: $0 + 1, pair: nil) }
    }

    /// Clips can share audio tracks only if their channel layout is the same.
    private func layoutSignature(_ c: [Chan]) -> String {
        if c.first?.stereoSingle == true { return "S1" }
        if c.first?.pair != nil { return "S2" }
        return "M\(c.count)"
    }

    // MARK: document

    func document(projectName: String, sequences: [(String, [PlacedClip])]) -> String {
        out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE xmeml>\n"
        open("xmeml", [("version", "4")])
        open("project"); leaf("name", projectName); open("children")
        for (name, items) in sequences { sequence(name, items) }
        close("children"); close("project")
        close("xmeml")
        return out
    }

    private struct Item {
        var clip: PlacedClip
        var startF = 0              // sequence frames
        var lenF = 0                // sequence frames
        var srcRate: Rational
        var srcDurF = 0             // source frames
        var chans: [Chan] = []
        var vLane = -1              // video track index (0-based), -1 = none
        var aTrack0 = -1            // first audio track index (0-based)
        var vid = ""
        var aids: [String] = []
        var m: MediaInfo { clip.media }
    }

    private func sequence(_ name: String, _ input: [PlacedClip]) {
        let fps = opt.fps
        var items: [Item] = input.map { c in
            let src = (c.media.kind == .video ? c.media.fps : nil) ?? fps
            var it = Item(clip: c, srcRate: src)
            it.startF = Int((c.start * fps.value).rounded())
            it.lenF = max(1, Int((c.media.duration * fps.value).rounded()))
            it.srcDurF = max(1, Int((c.media.duration * src.value).rounded()))
            it.chans = channels(c.media)
            return it
        }
        // keep the caller's camera order, then time
        var keyOrder: [String] = []
        for c in input where !keyOrder.contains(c.laneKey) { keyOrder.append(c.laneKey) }
        items.sort { (keyOrder.firstIndex(of: $0.clip.laneKey)!, $0.startF, $0.m.name)
            < (keyOrder.firstIndex(of: $1.clip.laneKey)!, $1.startF, $1.m.name) }

        // pack clips sharing a key into as few lanes as possible
        func pack(_ indices: [Int]) -> [[Int]] {
            var lanes: [[Int]] = [], ends: [Int] = []
            for k in indices.sorted(by: { items[$0].startF < items[$1].startF }) {
                if let li = ends.firstIndex(where: { items[k].startF >= $0 }) {
                    lanes[li].append(k); ends[li] = items[k].startF + items[k].lenF
                } else { lanes.append([k]); ends.append(items[k].startF + items[k].lenF) }
            }
            return lanes
        }

        // video: one or more lanes per camera
        var videoLanes: [[Int]] = []
        for key in keyOrder {
            let idx = items.indices.filter { items[$0].m.kind == .video && items[$0].clip.laneKey == key }
            videoLanes += pack(idx)
        }
        for (li, lane) in videoLanes.enumerated() { for k in lane { items[k].vLane = li } }

        // audio: cameras' own sound first (in camera order), then recorders; per layout
        struct ATrack { var kind: Chan; var clips: [(item: Int, chan: Int)] }
        var aTracks: [ATrack] = []
        for kind in [MediaKind.video, .audio] {
            for key in keyOrder {
                let idx = items.indices.filter { items[$0].m.kind == kind && items[$0].clip.laneKey == key && !items[$0].chans.isEmpty }
                var sigs: [String] = []
                for k in idx where !sigs.contains(layoutSignature(items[k].chans)) { sigs.append(layoutSignature(items[k].chans)) }
                for sig in sigs {
                    for lane in pack(idx.filter { layoutSignature(items[$0].chans) == sig }) {
                        let width = items[lane[0]].chans.count
                        let base = aTracks.count
                        for c in 0..<width {
                            aTracks.append(ATrack(kind: items[lane[0]].chans[c],
                                                  clips: lane.map { (item: $0, chan: c) }))
                        }
                        for k in lane { items[k].aTrack0 = base }
                    }
                }
            }
        }

        // ids
        for k in items.indices {
            if items[k].m.kind == .video { items[k].vid = "clipitem-\(clipCounter)"; clipCounter += 1 }
            items[k].aids = items[k].chans.map { _ in defer { clipCounter += 1 }; return "clipitem-\(clipCounter)" }
        }
        func vClipIndex(_ k: Int) -> Int { videoLanes[items[k].vLane].firstIndex(of: k)! + 1 }
        func aClipIndex(_ k: Int, _ c: Int) -> Int {
            aTracks[items[k].aTrack0 + c].clips.firstIndex { $0.item == k }! + 1
        }

        func links(_ k: Int) {
            let it = items[k]
            let stereoPair = it.chans.first?.pair != nil
            if it.vLane < 0 && !stereoPair { return }        // mono audio-only clips aren't linked
            if it.vLane >= 0 {
                open("link"); leaf("linkclipref", it.vid); leaf("mediatype", "video")
                leaf("trackindex", it.vLane + 1); leaf("clipindex", vClipIndex(k)); close("link")
            }
            for c in it.chans.indices {
                open("link"); leaf("linkclipref", it.aids[c]); leaf("mediatype", "audio")
                leaf("trackindex", it.aTrack0 + c + 1); leaf("clipindex", aClipIndex(k, c))
                leaf("groupindex", 1); close("link")
            }
        }

        func file(_ it: Item) {
            let m = it.m
            let fid = "file-\(fileNumber(m.url))"
            if filesWritten.contains(m.url) { empty("file", [("id", fid)]); return }
            filesWritten.insert(m.url)
            open("file", [("id", fid)])
            leaf("name", m.name)
            leaf("pathurl", XMLWriter.pathURL(m.url))
            rate(it.srcRate)
            leaf("duration", it.srcDurF)
            if m.kind == .video {
                open("timecode"); rate(it.srcRate); leaf("string", "00:00:00:00"); leaf("frame", 0)
                leaf("displayformat", "NDF"); close("timecode")
            }
            open("media")
            if m.kind == .video {
                open("video"); open("samplecharacteristics"); rate(it.srcRate)
                leaf("width", m.width); leaf("height", m.height); close("samplecharacteristics"); close("video")
            }
            if let a0 = m.audio.first {
                func characteristics() {
                    open("samplecharacteristics"); leaf("depth", 16); leaf("samplerate", a0.sampleRate); close("samplecharacteristics")
                }
                if isStereoFile(m) || m.audio.reduce(0, { $0 + $1.channels }) == 1 {
                    open("audio"); characteristics()
                    leaf("channelcount", isStereoFile(m) ? 2 : 1)
                    if opt.stereoStyle == .singleTrack && isStereoFile(m) { leaf("layout", "stereo") }
                    close("audio")
                } else {
                    // each channel described as its own mono audio, so Premiere plays every channel
                    let total = m.audio.reduce(0) { $0 + max(1, $1.channels) }
                    for ch in 1...max(1, total) {
                        open("audio"); characteristics(); leaf("channelcount", 1)
                        open("audiochannel"); leaf("sourcechannel", ch); close("audiochannel")
                        close("audio")
                    }
                }
            }
            close("media")
            close("file")
        }

        func clipitem(_ id: String, _ k: Int, audioChan: Int?) {
            let it = items[k]
            var a = [("id", id)]
            if let c = audioChan, it.chans[c].pair != nil || it.chans[c].stereoSingle {
                a.append(("premiereChannelType", "stereo"))
            }
            open("clipitem", a)
            leaf("masterclipid", "masterclip-\(fileNumber(it.m.url))")
            leaf("name", it.m.name)
            let on = audioChan == nil || !(opt.disableCameraAudio && it.m.kind == .video)
            leaf("enabled", on ? "TRUE" : "FALSE")
            leaf("duration", it.srcDurF)
            rate(it.srcRate)
            leaf("start", it.startF); leaf("end", it.startF + it.lenF)
            leaf("in", 0); leaf("out", it.srcDurF)
            if audioChan == nil { leaf("alphatype", "none") }
            file(it)
            if let c = audioChan {
                open("sourcetrack"); leaf("mediatype", "audio"); leaf("trackindex", it.chans[c].source); close("sourcetrack")
            }
            links(k)
            close("clipitem")
        }

        let seqFrames = items.map { $0.startF + $0.lenF }.max() ?? 1
        let exploded = aTracks.contains { $0.kind.pair != nil }
        open("sequence", [("id", "sequence-\(seqCounter)")] + (exploded ? [("explodedTracks", "true")] : []))
        seqCounter += 1
        leaf("name", name)
        leaf("duration", seqFrames)
        rate(fps)
        open("timecode"); rate(fps); leaf("string", "00:00:00:00"); leaf("frame", 0); leaf("displayformat", "NDF"); close("timecode")
        open("media")
        open("video")
        open("format"); open("samplecharacteristics"); rate(fps)
        leaf("width", opt.size.0); leaf("height", opt.size.1); leaf("anamorphic", "FALSE")
        leaf("pixelaspectratio", "square"); leaf("fielddominance", "none")
        close("samplecharacteristics"); close("format")
        for lane in videoLanes {
            open("track")
            for k in lane { clipitem(items[k].vid, k, audioChan: nil) }
            leaf("enabled", "TRUE"); leaf("locked", "FALSE")
            close("track")
        }
        close("video")
        open("audio")
        open("format"); open("samplecharacteristics"); leaf("depth", 16); leaf("samplerate", 48000)
        close("samplecharacteristics"); close("format")
        leaf("numOutputChannels", 2)
        open("outputs")
        for ch in 1...2 {
            open("group"); leaf("index", ch); leaf("numchannels", 1); leaf("downmix", 0)
            open("channel"); leaf("index", ch); close("channel"); close("group")
        }
        close("outputs")
        for t in aTracks {
            if let p = t.kind.pair {
                open("track", [("premiereTrackType", "Stereo"), ("currentExplodedTrackIndex", "\(p)"),
                               ("totalExplodedTrackCount", "2")])
            } else if t.kind.stereoSingle {
                open("track", [("premiereTrackType", "Stereo")])
            } else {
                open("track")
            }
            for c in t.clips { clipitem(items[c.item].aids[c.chan], c.item, audioChan: c.chan) }
            leaf("enabled", "TRUE"); leaf("locked", "FALSE")
            if let p = t.kind.pair { leaf("outputchannelindex", p + 1) }
            close("track")
        }
        close("audio")
        close("media")
        close("sequence")
    }
}
