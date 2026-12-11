// On-disk caches so a shoot is only analysed once, like PluralEyes' sync files.
//
// Every folder that holds media gets a `ClapsyncTemp` folder next to the clips:
//
//   CamA/
//   ├── A001C001.mov
//   ├── A001C002.mov
//   └── ClapsyncTemp/
//       ├── A001C001.mov.clap     analysis audio (4 kHz) + waveform for that clip, ~28 MB per hour
//       ├── A001C002.mov.clap
//       └── matches.json          results of comparing these clips with others
//
// A .clap file stores the size and modification date of the clip it came from; if the clip changes,
// the cache is ignored and rebuilt. Because the cache travels with the footage, moving or copying the
// folder (or the whole drive) keeps it. If a folder can't be written to (locked card, read-only volume),
// the files go to ~/Library/Caches/Clapsync instead. Deleting ClapsyncTemp folders is always safe.
import Foundation

struct Analysis {
    var signal: [Float]      // 4 kHz, conditioned, for matching
    var envelope: [Float]    // 0...1 peak envelope for drawing
    var fromCache = false
}

enum ClapCache {
    static let folderName = "ClapsyncTemp"
    /// Bump when the analysis changes in a way that invalidates old .clap files.
    static let formatVersion: UInt32 = 2
    static let engineVersion = "e2"

    static var fallbackRoot: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Clapsync", isDirectory: true)
    }

    /// The ClapsyncTemp folder beside a media file.
    static func tempDir(for media: URL) -> URL {
        media.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
    }

    /// Stable identity of a media file: name, byte size, modification time (16 hex digits).
    static func fileKey(_ url: URL) -> String? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = v.fileSize, let mod = v.contentModificationDate else { return nil }
        let s = "\(url.lastPathComponent)|\(size)|\(Int64((mod.timeIntervalSince1970 * 1000).rounded()))"
        return String(format: "%016llx", fnv1a(s))
    }

    static func fnv1a(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }

    /// Writes data into `dir` (created if needed); returns false if the folder isn't writable.
    @discardableResult
    static func write(_ d: Data, to dir: URL, name: String) -> Bool {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try d.write(to: dir.appendingPathComponent(name), options: .atomic)
            return true
        } catch { return false }
    }

    static func folderSize(_ dir: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// All cache folders used by these media files (ClapsyncTemp folders that exist, plus the fallback).
    static func cacheFolders(for media: [URL]) -> [URL] {
        var dirs = Set(media.map { tempDir(for: $0).standardizedFileURL })
        dirs.insert(fallbackRoot)
        return dirs.filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { $0.path < $1.path }
    }

    static func sizeOnDisk(for media: [URL]) -> Int64 {
        cacheFolders(for: media).reduce(0) { $0 + folderSize($1) }
    }

    /// Deletes the ClapsyncTemp folders beside these files and the fallback cache.
    static func clear(for media: [URL]) {
        for d in cacheFolders(for: media) { try? FileManager.default.removeItem(at: d) }
        PairCache.shared.reset()
    }

    // MARK: analysis files (.clap)
    //
    // Layout (little-endian):
    //   "CLAP" | UInt32 version | 16-byte file key (ASCII hex) | UInt32 sampleRate | UInt64 sampleCount |
    //   Float32 scale | UInt32 envelopeCount | Int16 samples[sampleCount] | UInt8 envelope[envelopeCount]
    static let headerSize = 44

    static func loadAnalysis(for url: URL, sampleRate: Int) -> Analysis? {
        guard let key = fileKey(url) else { return nil }
        let candidates = [tempDir(for: url).appendingPathComponent(url.lastPathComponent + ".clap"),
                          fallbackRoot.appendingPathComponent("Analysis/\(key).clap")]
        for file in candidates {
            if let a = readClap(file, key: key, sampleRate: sampleRate) { return a }
        }
        return nil
    }

    private static func readClap(_ file: URL, key: String, sampleRate: Int) -> Analysis? {
        guard let d = try? Data(contentsOf: file, options: .mappedIfSafe), d.count >= headerSize else { return nil }
        func u32(_ o: Int) -> UInt32 { d.subdata(in: o..<o + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
        guard d.prefix(4) == Data("CLAP".utf8), u32(4) == formatVersion,
              String(data: d.subdata(in: 8..<24), encoding: .ascii) == key,
              Int(u32(24)) == sampleRate else { return nil }
        let n = Int(d.subdata(in: 28..<36).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
        let scale = d.subdata(in: 36..<40).withUnsafeBytes { $0.loadUnaligned(as: Float32.self) }
        let ne = Int(u32(40))
        guard d.count == headerSize + n * 2 + ne else { return nil }
        var sig = [Float](repeating: 0, count: n)
        d.withUnsafeBytes { raw in
            let base = raw.baseAddress!.advanced(by: headerSize)
            for i in 0..<n { sig[i] = Float(base.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) * scale }
        }
        let e0 = headerSize + n * 2
        let env = d.subdata(in: e0..<(e0 + ne)).map { Float($0) / 255 }
        return Analysis(signal: sig, envelope: env, fromCache: true)
    }

    static func saveAnalysis(_ a: Analysis, for url: URL, sampleRate: Int) {
        guard let key = fileKey(url) else { return }
        let peak = a.signal.reduce(Float(0)) { max($0, abs($1)) }
        let scale: Float32 = peak > 0 ? peak / 32767 : 1
        var d = Data(capacity: headerSize + a.signal.count * 2 + a.envelope.count)
        d.append(contentsOf: Array("CLAP".utf8))
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(formatVersion)
        d.append(contentsOf: Array(key.utf8))
        put(UInt32(sampleRate)); put(UInt64(a.signal.count)); put(scale); put(UInt32(a.envelope.count))
        var q = [Int16](repeating: 0, count: a.signal.count)
        for i in 0..<a.signal.count { q[i] = Int16(max(-32767, min(32767, (a.signal[i] / scale).rounded()))) }
        q.withUnsafeBytes { d.append(contentsOf: $0) }
        d.append(contentsOf: a.envelope.map { UInt8(max(0, min(255, ($0 * 255).rounded()))) })
        if !write(d, to: tempDir(for: url), name: url.lastPathComponent + ".clap") {
            write(d, to: fallbackRoot.appendingPathComponent("Analysis", isDirectory: true), name: "\(key).clap")
        }
    }
}

// MARK: - Match cache (matches.json in each ClapsyncTemp folder)

final class PairCache: @unchecked Sendable {
    static let shared = PairCache()

    struct Entry: Codable {
        var lag: Double          // start(b) - start(a), seconds
        var psr: Double          // confidence (0 = no valid overlap)
        var overlap: Double
        var complete: Bool       // true if every search was tried, so the result holds for any threshold
        var driftPPM: Double?
        var driftMs: Double?
    }

    private var map: [String: Entry] = [:]       // "engine|keyA|keyB"
    private var dirOfKey: [String: URL] = [:]    // file key -> its ClapsyncTemp folder
    private var loadedDirs = Set<URL>()
    private var dirtyDirs = Set<URL>()
    private let lock = NSLock()

    private func key(_ a: String, _ b: String) -> String { "\(ClapCache.engineVersion)|\(a)|\(b)" }

    /// Tell the cache where each file lives and read the matches.json files beside them.
    func register(_ files: [(key: String, url: URL)]) {
        lock.lock(); defer { lock.unlock() }
        for f in files {
            let dir = ClapCache.tempDir(for: f.url).standardizedFileURL
            dirOfKey[f.key] = dir
            for d in [dir, ClapCache.fallbackRoot] where !loadedDirs.contains(d) {
                loadedDirs.insert(d)
                if let data = try? Data(contentsOf: d.appendingPathComponent("matches.json")),
                   let m = try? JSONDecoder().decode([String: Entry].self, from: data) {
                    map.merge(m) { old, _ in old }
                }
            }
        }
    }

    /// Result for files a→b (lag = start(b) - start(a)), whichever order it was stored in.
    func get(_ a: String, _ b: String) -> Entry? {
        lock.lock(); defer { lock.unlock() }
        if let e = map[key(a, b)] { return e }
        if var e = map[key(b, a)] {
            e.lag = -e.lag
            e.driftPPM = e.driftPPM.map { -$0 }
            e.driftMs = e.driftMs.map { -$0 }
            return e
        }
        return nil
    }

    func put(_ a: String, _ b: String, _ e: Entry) {
        lock.lock(); defer { lock.unlock() }
        map[key(b, a)] = nil
        map[key(a, b)] = e
        for k in [a, b] { if let d = dirOfKey[k] { dirtyDirs.insert(d) } }
    }

    /// Writes each changed folder's matches.json (the pairs that involve a file in that folder).
    func save() {
        lock.lock(); defer { lock.unlock() }
        for dir in dirtyDirs {
            var sub: [String: Entry] = [:]
            for (k, e) in map {
                let parts = k.split(separator: "|")
                guard parts.count == 3 else { continue }
                if dirOfKey[String(parts[1])] == dir || dirOfKey[String(parts[2])] == dir { sub[k] = e }
            }
            guard let data = try? JSONEncoder().encode(sub) else { continue }
            if !ClapCache.write(data, to: dir, name: "matches.json") {
                // read-only folder: keep these results in the fallback cache instead
                var fb: [String: Entry] = [:]
                let fbFile = ClapCache.fallbackRoot.appendingPathComponent("matches.json")
                if let d = try? Data(contentsOf: fbFile), let m = try? JSONDecoder().decode([String: Entry].self, from: d) { fb = m }
                fb.merge(sub) { _, new in new }
                if let d = try? JSONEncoder().encode(fb) { ClapCache.write(d, to: ClapCache.fallbackRoot, name: "matches.json") }
            }
        }
        dirtyDirs = []
    }

    func reset() {
        lock.lock(); map = [:]; dirOfKey = [:]; loadedDirs = []; dirtyDirs = []; lock.unlock()
    }
}
