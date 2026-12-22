import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    func reset() { lock.lock(); value = false; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = -1.0
    private let sink: (Double) -> Void
    init(_ sink: @escaping (Double) -> Void) { self.sink = sink }
    func report(_ p: Double) {
        lock.lock()
        let fire = p - last >= 0.004 || p >= 1
        if fire { last = p }
        lock.unlock()
        if fire { sink(p) }
    }
}

struct SyncResult {
    struct Item: Identifiable {
        var id: UUID              // media id
        var start: Double
        var agreement: Double?    // share of the overlap that agrees with this placement, 0...1
        var windows: Int?         // how many places were checked
        var driftMs: Double?
        var matchedTo: String?
    }
    struct Group: Identifiable {
        let id = UUID()
        var index: Int
        var items: [Item]
        var length: Double
        var warnings: [String]
    }
    var groups: [Group] = []
    var unsynced: [UUID] = []
    var unreadable: [UUID: String] = [:]
    var rejected: [String] = []       // matches refused because they were physically impossible
    var elapsed: Double = 0
}

struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
    let fps: Rational
    let sequences: Int
}


@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var media: [MediaInfo] = []
    @Published var thumbnails: [UUID: NSImage] = [:]
    @Published var envelopes: [UUID: [Float]] = [:]
    @Published var result: SyncResult?
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var status = "Drop camera clips and audio recordings to begin."
    @Published var strictness: Double = 0.5       // share of the overlap that has to agree
    @Published var matching = false               // comparing waveforms right now
    @Published var measureDrift = true
    @Published var useCache = true                // keep analysis + matches in ClapsyncTemp folders
    @Published var cacheBytes: Int64 = 0
    @Published var splitRecorderChannels = false
    @Published var disableCameraAudio = false
    @Published var stereoStyle: StereoStyle = .premiereNative
    @Published var includeUnsynced = true
    @Published var sequenceFPS: Rational? = nil      // nil = match the clips
    @Published var showExportSheet = false
    @Published var exported: ExportedFile?
    @Published var alertMessage: String?
    @Published var zoom: Double = 0               // 0...1, exponential
    @Published var oneTimeline = true             // PluralEyes style: one sequence, one track per camera

    private var signals: [UUID: [Float]] = [:]
    private var work: Task<Void, Never>?
    private let cancelFlag = CancelFlag()

    // MARK: derived

    func info(_ id: UUID) -> MediaInfo? { media.first { $0.id == id } }

    var detectedRates: [(Rational, Int)] {
        var c: [Rational: Int] = [:]
        for m in media where m.kind == .video { if let f = m.fps { c[f, default: 0] += 1 } }
        return c.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map { ($0.key, $0.value) }
    }
    var autoFPS: Rational { detectedRates.first?.0 ?? Rational(num: 24000, den: 1001) }
    var effectiveFPS: Rational { sequenceFPS ?? autoFPS }

    var commonSize: (Int, Int) {
        var c: [String: Int] = [:]
        for m in media where m.kind == .video && m.width > 0 { c["\(m.width)x\(m.height)", default: 0] += 1 }
        guard let best = c.max(by: { $0.value < $1.value })?.key else { return (1920, 1080) }
        let p = best.split(separator: "x").compactMap { Int($0) }
        return (p[0], p[1])
    }

    var projectName: String {
        guard let first = media.first else { return "Clapsync" }
        let folder = first.url.deletingLastPathComponent().lastPathComponent
        return folder.isEmpty ? "Clapsync" : folder
    }

    func groupIndex(of id: UUID) -> Int? {
        result?.groups.first { g in g.items.contains { $0.id == id } }?.index
    }

    // MARK: adding / removing

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowedContentTypes = [.movie, .audio, .audiovisualContent, .folder]
        p.message = "Choose camera clips, audio recordings, or whole shoot folders"
        p.prompt = "Add"
        if p.runModal() == .OK { add(p.urls) }
    }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var found = false
        let lock = NSLock()
        var urls: [URL] = []
        let group = DispatchGroup()
        for pr in providers where pr.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            found = true
            group.enter()
            pr.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var u: URL?
                if let d = item as? Data { u = URL(dataRepresentation: d, relativeTo: nil) }
                else if let x = item as? URL { u = x }
                if let u = u { lock.lock(); urls.append(u); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in self?.add(urls) }
        return found
    }

    func add(_ urls: [URL]) {
        guard !busy else { return }
        let files = MediaIO.expand(urls)
        let existing = Set(media.map { $0.url.standardizedFileURL.path })
        let new = files.filter { !existing.contains($0.standardizedFileURL.path) }
        guard !new.isEmpty else {
            if files.isEmpty && !urls.isEmpty { alertMessage = "No video or audio files found in what you dropped." }
            return
        }
        busy = true
        progress = 0
        status = "Reading \(new.count) file\(new.count == 1 ? "" : "s")…"
        work = Task {
            var skipped: [String] = []
            for (i, u) in new.enumerated() {
                do {
                    let m = try await MediaIO.probe(u)
                    media.append(m)
                    if m.kind == .video { loadThumbnail(m) }
                } catch {
                    skipped.append("• " + (error.localizedDescription))
                }
                progress = Double(i + 1) / Double(new.count)
            }
            media.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
            CameraNaming.assign(&media)
            result = nil
            busy = false
            refreshCacheSize()
            status = summaryLine()
            if !skipped.isEmpty {
                alertMessage = "Skipped \(skipped.count) file\(skipped.count == 1 ? "" : "s"):\n" + skipped.prefix(12).joined(separator: "\n")
                    + (skipped.count > 12 ? "\n…" : "")
            }
        }
    }

    private func loadThumbnail(_ m: MediaInfo) {
        Task {
            if let img = await MediaIO.thumbnail(m.url) { thumbnails[m.id] = img }
        }
    }

    func remove(_ ids: Set<UUID>) {
        guard !busy, !ids.isEmpty else { return }
        media.removeAll { ids.contains($0.id) }
        CameraNaming.assign(&media)
        for id in ids { signals[id] = nil; envelopes[id] = nil; thumbnails[id] = nil }
        result = nil
        status = summaryLine()
    }

    func clear() {
        guard !busy else { return }
        media = []; signals = [:]; envelopes = [:]; thumbnails = [:]; result = nil
        status = "Drop camera clips and audio recordings to begin."
    }

    func refreshCacheSize() {
        let urls = media.map { $0.url }
        Task.detached { let b = ClapCache.sizeOnDisk(for: urls); await MainActor.run { AppState.shared.cacheBytes = b } }
    }

    func clearCache() {
        guard !busy else { return }
        ClapCache.clear(for: media.map { $0.url })
        cacheBytes = 0
        status = "Sync cache deleted. The next Sync reads every file again."
    }

    func cancel() {
        cancelFlag.set()
        status = "Cancelling…"
    }

    func summaryLine() -> String {
        if media.isEmpty { return "Drop camera clips and audio recordings to begin." }
        let v = media.filter { $0.kind == .video }.count, a = media.count - v
        let cams = cameraOrder.count
        if let r = result {
            let n = r.groups.count, synced = r.groups.reduce(0) { $0 + $1.items.count }
            var s = "\(n) sync group\(n == 1 ? "" : "s") · \(synced) of \(media.count) clips synced"
            if !r.unsynced.isEmpty { s += " · \(r.unsynced.count) without a match" }
            return s + String(format: " · %.1f s", r.elapsed)
        }
        var s = "\(v) video clip\(v == 1 ? "" : "s")"
        if a > 0 { s += ", \(a) audio file\(a == 1 ? "" : "s")" }
        s += " on \(cams) track\(cams == 1 ? "" : "s") · press Sync"
        return s
    }

    // MARK: sync

    func sync() {
        guard !busy else { return }
        guard media.count >= 2 else { alertMessage = "Add at least two files with audio."; return }
        busy = true
        progress = 0
        cancelFlag.reset()
        let items = media
        let need = items.filter { signals[$0.id] == nil }
        var have: [UUID: [Float]] = [:]
        for m in items { if let s = signals[m.id] { have[m.id] = s } }
        let strict = strictness, drift = measureDrift, cacheOn = useCache
        let flag = cancelFlag
        let t0 = Date()
        status = need.isEmpty ? "Matching waveforms…" : "Reading audio (0 of \(need.count))…"

        work = Task {
            // 1. decode what we don't have yet (4 at a time, off the main thread)
            var failed: [UUID: String] = [:]
            var done = 0, fromCache = 0
            await withTaskGroup(of: (UUID, Analysis?, String?).self) { group in
                var next = 0
                func launch() {
                    guard next < need.count, !flag.isSet else { return }
                    let m = need[next]; next += 1
                    group.addTask {
                        do { return (m.id, try await MediaIO.analyse(m, useCache: cacheOn), nil) }
                        catch { return (m.id, nil, error.localizedDescription) }
                    }
                }
                for _ in 0..<4 { launch() }
                while let res = await group.next() {
                    let (id, an, err) = res
                    done += 1
                    if let an = an {
                        have[id] = an.signal; signals[id] = an.signal; envelopes[id] = an.envelope
                        if an.fromCache { fromCache += 1 }
                    } else { failed[id] = err ?? "unreadable" }
                    progress = need.isEmpty ? 0.3 : 0.3 * Double(done) / Double(need.count)
                    status = "Reading audio (\(done) of \(need.count)\(fromCache > 0 ? ", \(fromCache) from cache" : ""))…"
                    launch()
                }
            }
            if flag.isSet { finishCancelled(); return }

            // 2. match (background threads)
            status = "Matching waveforms…"
            matching = true
            let sigs = items.map { have[$0.id] ?? [] }
            let urls = items.map { $0.url }
            let throttle = ProgressThrottle { p in Task { @MainActor in AppState.shared.progress = 0.3 + 0.7 * p } }
            let (edges, groups, loners, rejected) = await Task.detached(priority: .userInitiated) { () -> ([SyncEdge], [SyncGroup], [Int], [SyncEngine.Rejection]) in
                let eng = SyncEngine(sampleRate: MediaIO.analysisRate)
                eng.minAgreement = strict
                var keys: [String?] = urls.map { _ in nil }
                var cache: PairCache? = nil
                if cacheOn {
                    keys = urls.map { ClapCache.fileKey($0) }
                    let reg = zip(keys, urls).compactMap { k, u in k.map { (key: $0, url: u) } }
                    PairCache.shared.register(reg)
                    cache = PairCache.shared
                }
                let facts = items.map { m in
                    SyncEngine.ClipFacts(duration: m.duration, isRecorder: m.kind == .audio, camera: m.camera,
                                         recorded: m.originalDate?.timeIntervalSince1970)
                }
                let edges = eng.matchAll(sigs, facts: facts, keys: keys, cache: cache,
                                         progress: { p, _ in throttle.report(p) }, cancelled: { flag.isSet })
                cache?.save()
                let (g, l, rej) = SyncEngine.buildGroups(count: sigs.count, edges: edges, facts: facts)
                return (edges, g, l, rej)
            }.value
            _ = edges
            matching = false
            if flag.isSet { finishCancelled(); return }

            var r = makeResult(items: items, groups: groups, loners: loners, drift: drift)
            r.rejected = rejected.map { "\(items[$0.edge.i].name) ↔ \(items[$0.edge.j].name): \($0.reason)" }
            for (id, why) in failed { r.unreadable[id] = why }
            r.elapsed = Date().timeIntervalSince(t0)
            result = r
            progress = 1
            busy = false
            status = summaryLine()
            refreshCacheSize()
            if r.groups.isEmpty {
                alertMessage = "No matches found. Check that the clips were recorded at the same time and have audible sound, or lower Match strictness in Options."
            }
        }
    }

    private func finishCancelled() {
        busy = false
        matching = false
        progress = 0
        status = "Cancelled. " + summaryLine()
    }

    private func makeResult(items: [MediaInfo], groups: [SyncGroup], loners: [Int], drift: Bool) -> SyncResult {
        var r = SyncResult()
        let fps = effectiveFPS.value
        for (gi, g) in groups.enumerated() {
            let t0 = g.position.values.min() ?? 0
            // walk the placement tree from the root to know which match placed each clip
            var placedBy: [Int: SyncEdge] = [:]
            var reached: Set<Int> = [g.root]
            var changed = true
            while changed {
                changed = false
                for e in g.tree {
                    if reached.contains(e.i) && !reached.contains(e.j) { placedBy[e.j] = e; reached.insert(e.j); changed = true }
                    else if reached.contains(e.j) && !reached.contains(e.i) { placedBy[e.i] = e; reached.insert(e.i); changed = true }
                }
            }
            var warnings: [String] = []
            var its: [SyncResult.Item] = []
            for k in g.members {
                let m = items[k]
                var it = SyncResult.Item(id: m.id, start: g.position[k]! - t0)
                if let e = placedBy[k] {
                    it.agreement = e.agreement
                    it.windows = e.windows
                    let other = e.i == k ? e.j : e.i
                    it.matchedTo = items[other].name
                    if drift, let d = e.driftMs {
                        it.driftMs = d
                        if abs(d) / 2 > 1000 / fps {
                            warnings.append("\(items[e.j].name) drifts \(Int(d.rounded())) ms against \(items[e.i].name) over \(Int(e.overlap / 60)) min. Sync is exact in the middle, so each end is about \(Int(abs(d) / 2)) ms off.")
                        }
                    }
                }
                its.append(it)
            }
            for (a, b, gap) in g.conflicts {
                warnings.append("\(items[a].name) and \(items[b].name) also match each other \(Int(gap * 1000)) ms differently. Check this group.")
            }
            let len = g.members.map { g.position[$0]! - t0 + items[$0].duration }.max() ?? 0
            r.groups.append(SyncResult.Group(index: gi + 1, items: its, length: len, warnings: warnings))
        }
        r.unsynced = loners.map { items[$0].id }
        return r
    }

    // MARK: export

    func chooseExportLocation() {
        guard result != nil else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.xml]
        p.nameFieldStringValue = "\(projectName) sync.xml"
        p.directoryURL = media.first?.url.deletingLastPathComponent()
        p.message = "Save the Premiere Pro XML"
        if p.runModal() == .OK, let url = p.url { export(to: url) }
    }

    // MARK: timeline layout (shared by the window and the XML)

    struct LaneClip: Identifiable, Equatable {
        var id: UUID            // media id
        var start: Double       // seconds on the combined timeline
        var group: Int?         // sync group index, nil = unsynced
    }
    struct Lane: Identifiable {
        var id: String { name }
        var name: String
        var kind: MediaKind
        var clips: [LaneClip]
    }
    struct TimelineLayout {
        var lanes: [Lane] = []
        var length: Double = 0
        var groupStarts: [Int: Double] = [:]
    }

    /// Camera names in display order: cameras first, then audio recorders.
    var cameraOrder: [(name: String, kind: MediaKind)] {
        var seen = Set<String>()
        var out: [(name: String, kind: MediaKind)] = []
        for kind in [MediaKind.video, .audio] {
            let names = Set(media.filter { $0.kind == kind }.map { $0.camera })
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for n in names where !seen.contains("\(kind)|\(n)") { seen.insert("\(kind)|\(n)"); out.append((name: n, kind: kind)) }
        }
        return out
    }

    func timeline() -> TimelineLayout {
        let gap = 2.0
        var lay = TimelineLayout()
        // before the first sync every clip is loose, end to end on its camera's track
        let r = result ?? SyncResult(unsynced: media.map { $0.id })
        let showLoose = includeUnsynced || result == nil
        // order sync groups by when they were recorded
        func when(_ g: SyncResult.Group) -> Date {
            let clips = g.items.compactMap { info($0.id) }
            return clips.compactMap { $0.originalDate }.min() ?? clips.compactMap { $0.recordedAt }.min() ?? .distantFuture
        }
        let ordered = r.groups.sorted { (when($0), $0.index) < (when($1), $1.index) }
        var placed: [(UUID, Double, Int?)] = []
        var offset = 0.0
        for g in ordered {
            lay.groupStarts[g.index] = offset
            for it in g.items { placed.append((it.id, offset + it.start, g.index)) }
            offset += g.length + gap
        }
        if showLoose {
            var cursor: [String: Double] = [:]
            let loose = r.unsynced.compactMap { info($0) }
                .sorted { ($0.originalDate ?? $0.recordedAt ?? .distantFuture, $0.name) < ($1.originalDate ?? $1.recordedAt ?? .distantFuture, $1.name) }
            for m in loose {
                let key = "\(m.kind)|\(m.camera)"
                let s = cursor[key] ?? offset
                placed.append((m.id, s, nil))
                cursor[key] = s + m.duration + gap
            }
        }
        // one lane per camera; a camera only gets a second lane if two of its clips overlap
        let camerasWithBoth = Set(media.filter { $0.kind == .video }.map { $0.camera })
            .intersection(media.filter { $0.kind == .audio }.map { $0.camera })
        for cam in cameraOrder {
            let clips = placed.filter { p in info(p.0).map { $0.camera == cam.name && $0.kind == cam.kind } ?? false }
                .sorted { $0.1 < $1.1 }
            if clips.isEmpty { continue }
            var subs: [[LaneClip]] = []
            var ends: [Double] = []
            for c in clips {
                let dur = info(c.0)?.duration ?? 0
                if let li = ends.firstIndex(where: { c.1 >= $0 - 0.001 }) {
                    subs[li].append(LaneClip(id: c.0, start: c.1, group: c.2)); ends[li] = c.1 + dur
                } else {
                    subs.append([LaneClip(id: c.0, start: c.1, group: c.2)]); ends.append(c.1 + dur)
                }
            }
            var base = cam.name
            if cam.kind == .audio && camerasWithBoth.contains(cam.name) { base += " audio" }
            for (i, sub) in subs.enumerated() {
                lay.lanes.append(Lane(name: i == 0 ? base : "\(base) (\(i + 1))", kind: cam.kind, clips: sub))
            }
        }
        lay.length = placed.map { p in p.1 + (info(p.0)?.duration ?? 0) }.max() ?? 0
        return lay
    }

    func export(to url: URL) {
        guard let r = result else { return }
        let fps = effectiveFPS
        var seqs: [(String, [PlacedClip])] = []
        if oneTimeline {
            var clips: [PlacedClip] = []
            for lane in timeline().lanes {
                for c in lane.clips {
                    guard let m = info(c.id) else { continue }
                    var p = PlacedClip(media: m, start: c.start)
                    p.laneKey = lane.name
                    clips.append(p)
                }
            }
            seqs.append(("\(projectName) Synced", clips))
        } else {
            let camOrder = cameraOrder.map { $0.name }
            func sorted(_ c: [PlacedClip]) -> [PlacedClip] {
                c.sorted { (camOrder.firstIndex(of: $0.laneKey) ?? 0, $0.start) < (camOrder.firstIndex(of: $1.laneKey) ?? 0, $1.start) }
            }
            for g in r.groups {
                let clips = g.items.compactMap { it -> PlacedClip? in
                    guard let m = info(it.id) else { return nil }
                    var p = PlacedClip(media: m, start: it.start); p.laneKey = m.camera; return p
                }
                seqs.append(("\(projectName) Sync \(g.index)", sorted(clips)))
            }
            if includeUnsynced && !r.unsynced.isEmpty {
                var t = 0.0
                var clips: [PlacedClip] = []
                for id in r.unsynced {
                    if let m = info(id) { var p = PlacedClip(media: m, start: t); p.laneKey = "unsynced"; clips.append(p); t += m.duration + 2 }
                }
                seqs.append(("\(projectName) Unsynced", clips))
            }
        }
        let opt = ExportOptions(fps: fps, splitRecorderChannels: splitRecorderChannels,
                                disableCameraAudio: disableCameraAudio, stereoStyle: stereoStyle, size: commonSize)
        let xml = XMLWriter(options: opt).document(projectName: projectName, sequences: seqs)
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            exported = ExportedFile(url: url, fps: fps, sequences: seqs.count)
        } catch {
            alertMessage = "Couldn't save the XML: \(error.localizedDescription)"
        }
    }

    static func premiereApp() -> URL? {
        let ws = NSWorkspace.shared
        for v in stride(from: 32, through: 20, by: -1) {
            if let u = ws.urlForApplication(withBundleIdentifier: "com.adobe.PremierePro.\(v)") { return u }
        }
        let apps = URL(fileURLWithPath: "/Applications")
        if let list = try? FileManager.default.contentsOfDirectory(at: apps, includingPropertiesForKeys: nil) {
            for d in list.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) where d.lastPathComponent.hasPrefix("Adobe Premiere Pro") {
                if let inner = try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil),
                   let app = inner.first(where: { $0.pathExtension == "app" && $0.lastPathComponent.contains("Premiere") }) { return app }
            }
        }
        return nil
    }
}
