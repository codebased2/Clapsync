// Reading media on macOS: probing with AVFoundation (ffprobe fallback) and decoding audio for analysis.
import AppKit
import AVFoundation
import CoreMedia
import Foundation

enum MediaError: LocalizedError {
    case noAudio(String), unreadable(String, String)
    var errorDescription: String? {
        switch self {
        case .noAudio(let n): return "\(n) has no audio track"
        case .unreadable(let n, let why): return "\(n) could not be read (\(why))"
        }
    }
}

enum MediaIO {
    static let videoExt: Set<String> = ["mov", "mp4", "m4v", "mxf", "avi", "mts", "m2ts", "3gp", "mkv", "webm", "mpg", "mpeg", "braw", "crm"]
    static let audioExt: Set<String> = ["wav", "bwf", "aif", "aiff", "aifc", "mp3", "m4a", "caf", "aac", "flac", "ogg", "opus"]
    static let decodeRate = 8000.0
    static let analysisRate = 4000.0

    static func isMedia(_ url: URL) -> Bool {
        let e = url.pathExtension.lowercased()
        return videoExt.contains(e) || audioExt.contains(e)
    }

    /// Expand folders (recursively) into media files; hidden files are skipped.
    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let en = fm.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey],
                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                    for case let f as URL in en {
                        if f.lastPathComponent == ClapCache.folderName { en.skipDescendants(); continue }
                        if isMedia(f) { out.append(f) }
                    }
                }
            } else if isMedia(u) {
                out.append(u)
            }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: probe

    static func probe(_ url: URL) async throws -> MediaInfo {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let atracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let vtracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        if atracks.isEmpty {
            if FFmpeg.available, let m = try? FFmpeg.probe(url) { return m }
            throw vtracks.isEmpty ? MediaError.unreadable(url.lastPathComponent, "format not supported") : MediaError.noAudio(url.lastPathComponent)
        }
        let dur = try await asset.load(.duration)
        var m = MediaInfo(url: url, kind: vtracks.isEmpty ? .audio : .video, duration: dur.seconds)
        if let item = try? await asset.load(.creationDate), let d = try? await item.load(.dateValue) {
            m.recordedAt = d
            if let mod = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                m.originalDate = RecordingClock.originalStart(created: d, modified: mod, duration: dur.seconds)
            }
        } else {
            m.recordedAt = fileDate(url, duration: dur.seconds)
        }
        for t in atracks {
            let descs = try await t.load(.formatDescriptions)
            if let d = descs.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                m.audio.append(AudioStreamInfo(channels: max(1, Int(asbd.mChannelsPerFrame)), sampleRate: Int(asbd.mSampleRate)))
            } else {
                m.audio.append(AudioStreamInfo(channels: 2, sampleRate: 48000))
            }
        }
        if let v = vtracks.first {
            let (nominal, minDur, size, tf) = try await v.load(.nominalFrameRate, .minFrameDuration, .naturalSize, .preferredTransform)
            m.measuredFPS = Double(nominal)
            var fps: Rational? = nil
            if minDur.isValid, minDur.value > 0 {
                fps = Rational.snap(Double(minDur.timescale) / Double(minDur.value), tolerance: 0.0005)
            }
            if fps == nil { fps = Rational.snap(Double(nominal), tolerance: 0.005) }
            if fps == nil, nominal > 0 { fps = Rational(num: Int((Double(nominal) * 1000).rounded()), den: 1000) }
            m.fps = fps
            let r = CGRect(origin: .zero, size: size).applying(tf)
            m.width = Int(abs(r.width).rounded()); m.height = Int(abs(r.height).rounded())
        }
        return m
    }

    /// Recording start guessed from the file: modification time (end of recording) minus duration.
    static func fileDate(_ url: URL, duration: Double) -> Date? {
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        if let mod = v?.contentModificationDate { return mod.addingTimeInterval(-duration) }
        return v?.creationDate
    }

    static func thumbnail(_ url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 192, height: 108)
        gen.requestedTimeToleranceBefore = .positiveInfinity
        gen.requestedTimeToleranceAfter = .positiveInfinity
        guard let cg = try? await gen.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    // MARK: decode

    static func analyse(_ m: MediaInfo, useCache: Bool = true) async throws -> Analysis {
        if useCache, let a = ClapCache.loadAnalysis(for: m.url, sampleRate: Int(analysisRate)) { return a }
        var raw: [Float]
        do {
            raw = try await decodeAV(m.url)
            if raw.isEmpty { throw MediaError.noAudio(m.name) }
        } catch {
            guard FFmpeg.available else { throw error }
            raw = try FFmpeg.decode(m.url, sampleRate: decodeRate)
        }
        let env = envelope(raw)
        var sig = decimateBy2(raw)
        raw = []
        condition(&sig, sampleRate: analysisRate)
        let a = Analysis(signal: sig, envelope: env)
        if useCache { ClapCache.saveAnalysis(a, for: m.url, sampleRate: Int(analysisRate)) }
        return a
    }

    static func envelope(_ x: [Float], points: Int = 1200) -> [Float] {
        guard !x.isEmpty else { return [] }
        let n = min(points, max(1, x.count / 16))
        let step = Double(x.count) / Double(n)
        var e = [Float](repeating: 0, count: n)
        var mx: Float = 1e-9
        x.withUnsafeBufferPointer { p in
            for i in 0..<n {
                let a = Int(Double(i) * step), b = min(x.count, Int(Double(i + 1) * step))
                var pk: Float = 0
                var k = a
                while k < b { pk = max(pk, abs(p[k])); k += 1 }
                e[i] = pk; mx = max(mx, pk)
            }
        }
        // soft-normalise so quiet recordings are still visible
        return e.map { min(1, sqrt($0 / mx)) }
    }

    private static func pcmSettings(mono: Bool) -> [String: Any] {
        var s: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: decodeRate,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        if mono { s[AVNumberOfChannelsKey] = 1 }
        return s
    }

    static func decodeAV(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw MediaError.noAudio(url.lastPathComponent) }
        var maxCh = 0
        for t in tracks {
            let descs = try await t.load(.formatDescriptions)
            if let d = descs.first, let a = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                maxCh = max(maxCh, Int(a.mChannelsPerFrame))
            }
        }
        if maxCh <= 2 {
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcmSettings(mono: true))
            return try drain(reader, out, url)
        }
        // multichannel (e.g. 4-8 ch recorder/camera): decode each track at native width and mix down here
        var sum: [Float] = []
        for t in tracks {
            let reader = try AVAssetReader(asset: asset)
            let out = AVAssetReaderTrackOutput(track: t, outputSettings: pcmSettings(mono: false))
            let x = try drain(reader, out, url)
            if sum.count < x.count { sum += [Float](repeating: 0, count: x.count - sum.count) }
            for i in 0..<x.count { sum[i] += x[i] }
        }
        return sum
    }

    private static func drain(_ reader: AVAssetReader, _ out: AVAssetReaderOutput, _ url: URL) throws -> [Float] {
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw MediaError.unreadable(url.lastPathComponent, "cannot decode audio") }
        reader.add(out)
        guard reader.startReading() else {
            throw MediaError.unreadable(url.lastPathComponent, reader.error?.localizedDescription ?? "reader failed")
        }
        var result: [Float] = []
        var tmp: [Float] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
            var channels = 1
            if let fd = CMSampleBufferGetFormatDescription(sb),
               let a = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                channels = max(1, Int(a.mChannelsPerFrame))
            }
            let len = CMBlockBufferGetDataLength(bb)
            let count = len / 4
            if tmp.count < count { tmp = [Float](repeating: 0, count: count) }
            let st = tmp.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: count * 4, destination: $0.baseAddress!) }
            guard st == 0 else { continue }
            if channels == 1 {
                result.append(contentsOf: tmp[0..<count])
            } else {
                let frames = count / channels
                result.reserveCapacity(result.count + frames)
                for f in 0..<frames {
                    var s: Float = 0
                    for c in 0..<channels { s += tmp[f * channels + c] }
                    result.append(s / Float(channels))
                }
            }
        }
        if reader.status == .failed {
            throw MediaError.unreadable(url.lastPathComponent, reader.error?.localizedDescription ?? "decode failed")
        }
        return result
    }
}

// MARK: - Optional ffmpeg fallback (formats AVFoundation can't open, e.g. AVCHD .MTS)

enum FFmpeg {
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]
    static func find(_ name: String) -> String? {
        dirs.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var available: Bool { find("ffmpeg") != nil && find("ffprobe") != nil }

    static func run(_ exe: String, _ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw MediaError.unreadable(args.last ?? "", "ffmpeg failed") }
        return data
    }

    static func probe(_ url: URL) throws -> MediaInfo {
        let data = try run(find("ffprobe")!, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path])
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw MediaError.unreadable(url.lastPathComponent, "ffprobe") }
        let streams = j["streams"] as? [[String: Any]] ?? []
        let fmt = j["format"] as? [String: Any] ?? [:]
        let v = streams.first { ($0["codec_type"] as? String) == "video" && (($0["disposition"] as? [String: Any])?["attached_pic"] as? Int ?? 0) == 0 }
        let a = streams.filter { ($0["codec_type"] as? String) == "audio" }
        guard !a.isEmpty else { throw MediaError.noAudio(url.lastPathComponent) }
        var m = MediaInfo(url: url, kind: v == nil ? .audio : .video, duration: Double(fmt["duration"] as? String ?? "0") ?? 0)
        m.recordedAt = MediaIO.fileDate(url, duration: m.duration)
        m.audio = a.map { AudioStreamInfo(channels: $0["channels"] as? Int ?? 2, sampleRate: Int($0["sample_rate"] as? String ?? "48000") ?? 48000) }
        if let v = v {
            m.width = v["width"] as? Int ?? 0; m.height = v["height"] as? Int ?? 0
            for key in ["avg_frame_rate", "r_frame_rate"] {
                let parts = (v[key] as? String ?? "0/0").split(separator: "/").compactMap { Double($0) }
                if parts.count == 2, parts[1] > 0, parts[0] > 0 {
                    let r = parts[0] / parts[1]
                    m.measuredFPS = r
                    m.fps = Rational.snap(r, tolerance: 0.005) ?? Rational(num: Int((r * 1000).rounded()), den: 1000)
                    break
                }
            }
        }
        return m
    }

    static func decode(_ url: URL, sampleRate: Double) throws -> [Float] {
        let data = try run(find("ffmpeg")!, ["-v", "error", "-nostdin", "-i", url.path, "-vn", "-ac", "1", "-ar", String(Int(sampleRate)), "-f", "f32le", "-"])
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
