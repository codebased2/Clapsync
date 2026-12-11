// Clapsync sync engine: band-limited GCC-PHAT cross-correlation between audio signals,
// confidence (peak-to-sidelobe ratio), clock-drift measurement and grouping into synced clusters.
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

// MARK: - Real FFT (vDSP on macOS, portable fallback elsewhere for tests)

final class RealFFT {
    let n: Int
    let log2n: Int
    var half: Int { n / 2 }
    #if canImport(Accelerate)
    private let setup: FFTSetup
    #endif

    init(n: Int) {
        self.n = n
        var l = 0
        while (1 << l) < n { l += 1 }
        self.log2n = l
        #if canImport(Accelerate)
        setup = vDSP_create_fftsetup(vDSP_Length(l), FFTRadix(kFFTRadix2))!
        #endif
    }

    deinit {
        #if canImport(Accelerate)
        vDSP_destroy_fftsetup(setup)
        #endif
    }

    /// Forward transform of x (zero-padded to n). Writes n/2 bins: re[k], im[k] for k>=1;
    /// re[0] = DC, im[0] = Nyquist (vDSP packed layout). Scale is arbitrary but consistent.
    func forward(_ x: UnsafeBufferPointer<Float>, re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>) {
        let h = half
        re.update(repeating: 0, count: h)
        im.update(repeating: 0, count: h)
        let cnt = min(x.count, n)
        #if canImport(Accelerate)
        if cnt >= 2 {
            x.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: cnt / 2) { p in
                var sc = DSPSplitComplex(realp: re, imagp: im)
                vDSP_ctoz(p, 2, &sc, 1, vDSP_Length(cnt / 2))
            }
        }
        if cnt % 2 == 1 { re[cnt / 2] = x[cnt - 1] }
        var sc = DSPSplitComplex(realp: re, imagp: im)
        vDSP_fft_zrip(setup, &sc, 1, vDSP_Length(log2n), FFTDirection(FFT_FORWARD))
        #else
        var zr = [Double](repeating: 0, count: n), zi = [Double](repeating: 0, count: n)
        for k in 0..<cnt { zr[k] = Double(x[k]) }
        RealFFT.complexFFT(&zr, &zi, inverse: false)
        for k in 0..<h { re[k] = Float(zr[k]); im[k] = Float(zi[k]) }
        re[0] = Float(zr[0]); im[0] = Float(zr[h])
        #endif
    }

    /// Inverse transform of a packed spectrum (destroys re/im). Writes n real samples to out.
    func inverse(re: UnsafeMutablePointer<Float>, im: UnsafeMutablePointer<Float>, out: UnsafeMutablePointer<Float>) {
        let h = half
        #if canImport(Accelerate)
        var sc = DSPSplitComplex(realp: re, imagp: im)
        vDSP_fft_zrip(setup, &sc, 1, vDSP_Length(log2n), FFTDirection(FFT_INVERSE))
        out.withMemoryRebound(to: DSPComplex.self, capacity: h) { p in
            vDSP_ztoc(&sc, 1, p, 2, vDSP_Length(h))
        }
        #else
        var zr = [Double](repeating: 0, count: n), zi = [Double](repeating: 0, count: n)
        zr[0] = Double(re[0]); zr[h] = Double(im[0])
        for k in 1..<h {
            zr[k] = Double(re[k]); zi[k] = Double(im[k])
            zr[n - k] = Double(re[k]); zi[n - k] = -Double(im[k])
        }
        RealFFT.complexFFT(&zr, &zi, inverse: true)
        for k in 0..<n { out[k] = Float(zr[k]) }
        #endif
    }

    #if !canImport(Accelerate)
    static func complexFFT(_ re: inout [Double], _ im: inout [Double], inverse: Bool) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var len = 2
        while len <= n {
            let ang = 2 * Double.pi / Double(len) * (inverse ? 1 : -1)
            let wr = cos(ang), wi = sin(ang)
            var i = 0
            while i < n {
                var cr = 1.0, ci = 0.0
                for k in 0..<(len / 2) {
                    let a = i + k, b = i + k + len / 2
                    let tr = re[b] * cr - im[b] * ci, ti = re[b] * ci + im[b] * cr
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                    let ncr = cr * wr - ci * wi
                    ci = cr * wi + ci * wr; cr = ncr
                }
                i += len
            }
            len <<= 1
        }
    }
    #endif
}

func nextPow2(_ x: Int) -> Int { var n = 2; while n < x { n <<= 1 }; return n }

/// Owned packed spectrum.
final class Spectrum {
    let n: Int
    let re: UnsafeMutablePointer<Float>
    let im: UnsafeMutablePointer<Float>
    init(n: Int) {
        self.n = n
        re = .allocate(capacity: n / 2)
        im = .allocate(capacity: n / 2)
    }
    deinit { re.deallocate(); im.deallocate() }
}

// MARK: - Results

struct SyncEdge {
    var i: Int
    var j: Int
    var offset: Double      // seconds: start(j) - start(i)
    var confidence: Double  // peak-to-sidelobe ratio
    var overlap: Double     // seconds
    var driftPPM: Double? = nil
    var driftMs: Double? = nil
}

struct SyncGroup {
    var members: [Int]            // sorted by position
    var root: Int
    var position: [Int: Double]   // seconds, root = 0 (normalised later so min = 0)
    var tree: [SyncEdge]
    var conflicts: [(Int, Int, Double)]   // pairs whose direct match disagrees with the placement (seconds)
}

struct Match { let lag: Double; let psr: Double; let overlap: Double }

// MARK: - Engine

final class SyncEngine {
    let sr: Double
    let bandLo: Double
    let bandHi: Double
    var threshold: Double = 14
    var minOverlap: Double = 2
    var measureDrift = true
    var maxThreads = max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 1))

    private var fftCache: [Int: RealFFT] = [:]
    private let lock = NSLock()

    init(sampleRate: Double = 4000, band: (Double, Double) = (100, 1900)) {
        sr = sampleRate; bandLo = band.0; bandHi = band.1
    }

    func fft(_ n: Int) -> RealFFT {
        lock.lock(); defer { lock.unlock() }
        if let f = fftCache[n] { return f }
        let f = RealFFT(n: n)
        fftCache[n] = f
        return f
    }

    func spectrum(_ x: UnsafeBufferPointer<Float>, n: Int) -> Spectrum {
        let s = Spectrum(n: n)
        fft(n).forward(x, re: s.re, im: s.im)
        return s
    }

    /// Correlate two signals given x's spectrum. Returns lag (s) such that start(y) - start(x) = lag.
    func correlate(X: Spectrum, lx: Int, y: UnsafeBufferPointer<Float>, minOverlap mo: Double) -> Match? {
        let n = X.n, h = n / 2, ly = y.count
        let f = fft(n)
        let yr = UnsafeMutablePointer<Float>.allocate(capacity: h)
        let yi = UnsafeMutablePointer<Float>.allocate(capacity: h)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { yr.deallocate(); yi.deallocate(); out.deallocate() }
        f.forward(y, re: yr, im: yi)
        // cross spectrum R = X * conj(Y), PHAT-weighted inside the band, written into yr/yi
        let k0 = max(1, Int((bandLo * Double(n) / sr).rounded(.up)))
        let k1 = min(h, Int(bandHi * Double(n) / sr) + 1)
        guard k1 > k0 + 8 else { return nil }
        var sum = 0.0
        for k in k0..<k1 {
            let xr = X.re[k], xi = X.im[k], a = yr[k], b = yi[k]
            let rr = xr * a + xi * b
            let ri = xi * a - xr * b
            yr[k] = rr; yi[k] = ri
            sum += Double((rr * rr + ri * ri).squareRoot())
        }
        let floor = Float(0.001 * sum / Double(k1 - k0)) + 1e-30
        for k in k0..<k1 {
            let m = (yr[k] * yr[k] + yi[k] * yi[k]).squareRoot()
            let w = 1 / (m + floor)
            yr[k] *= w; yi[k] *= w
        }
        for k in 0..<k0 { yr[k] = 0; yi[k] = 0 }
        for k in k1..<h { yr[k] = 0; yi[k] = 0 }
        f.inverse(re: yr, im: yi, out: out)
        return peak(out, n: n, lx: lx, ly: ly, minOv: Int(mo * sr))
    }

    private func peak(_ c: UnsafeMutablePointer<Float>, n: Int, lx: Int, ly: Int, minOv: Int) -> Match? {
        guard lx >= minOv, ly >= minOv, minOv > 0 else { return nil }
        let lagMin = minOv - ly, lagMax = lx - minOv
        guard lagMax > lagMin else { return nil }
        @inline(__always) func val(_ lag: Int) -> Float { abs(lag >= 0 ? c[lag] : c[n + lag]) }
        var best: Float = -1, bestLag = 0
        for lag in lagMin...lagMax {
            let v = val(lag)
            if v > best { best = v; bestLag = lag }
        }
        let ex = Int(0.05 * sr)
        var s = 0.0, s2 = 0.0, cnt = 0
        for lag in lagMin...lagMax where abs(lag - bestLag) > ex {
            let v = Double(val(lag)); s += v; s2 += v * v; cnt += 1
        }
        guard cnt >= 100 else { return nil }
        let mean = s / Double(cnt)
        let sd = max(1e-12, (s2 / Double(cnt) - mean * mean).squareRoot())
        var psr = (Double(best) - mean) / sd
        // ambiguity: the best peak more than 1 s away. Repeated music or a PA can match the wrong moment,
        // so a near-equal second peak makes the match untrustworthy.
        let away = Int(1.0 * sr)
        var second: Float = 0
        for lag in lagMin...lagMax where abs(lag - bestLag) > away {
            let v = val(lag); if v > second { second = v }
        }
        let ratio = best > 0 ? Double(second / best) : 1
        if ratio > 0.7 { psr *= max(0, (1 - ratio) / 0.3) }
        var frac = 0.0
        if bestLag > -(ly - 1), bestLag < lx - 1 {
            let y0 = Double(val(bestLag - 1)), y1 = Double(best), y2 = Double(val(bestLag + 1))
            let den = y0 - 2 * y1 + y2
            if den != 0 { frac = max(-1, min(1, 0.5 * (y0 - y2) / den)) }
        }
        let lag = Double(bestLag) + frac
        let ov = min(lx, bestLag + ly) - max(0, bestLag)
        return Match(lag: lag / sr, psr: psr, overlap: Double(ov) / sr)
    }

    func correlate(_ x: [Float], _ y: [Float], minOverlap mo: Double) -> Match? {
        let n = nextPow2(x.count + y.count - 1)
        let X = x.withUnsafeBufferPointer { spectrum($0, n: n) }
        return y.withUnsafeBufferPointer { correlate(X: X, lx: x.count, y: $0, minOverlap: mo) }
    }

    // MARK: drift

    func estimateDrift(_ e: inout SyncEdge, _ x: [Float], _ y: [Float]) {
        let lx = x.count, ly = y.count
        let a0 = max(0, e.offset)
        let a1 = min(Double(lx) / sr, e.offset + Double(ly) / sr)
        let ov = a1 - a0
        guard ov >= 30 else { return }
        let w = min(30.0, ov / 3)
        let s = Int(0.75 * sr)
        func local(_ t0: Double) -> (Double, Double)? {
            let A = Int(t0 * sr)
            let aEnd = min(lx, A + Int(w * sr))
            let B = max(0, Int(((t0 - e.offset) * sr).rounded()) - s)
            let bEnd = min(ly, B + Int(w * sr) + 2 * s)
            guard aEnd - A > Int(2 * sr), bEnd - B > Int(2 * sr) else { return nil }
            var xa = Array(x[A..<aEnd]), yb = Array(y[B..<bEnd])
            condition(&xa, sampleRate: sr, taper: 0.25)
            condition(&yb, sampleRate: sr, taper: 0.25)
            guard let m = correlate(xa, yb, minOverlap: min(2, w / 2)), m.psr >= 6 else { return nil }
            return (m.lag + Double(A - B) / sr, t0 + w / 2)
        }
        guard let h = local(a0), let t = local(a1 - w), t.1 - h.1 > 1 else { return }
        let dd = t.0 - h.0
        let ppm = dd / (t.1 - h.1) * 1e6
        if abs(ppm) <= 2000 {
            e.driftPPM = ppm
            e.driftMs = dd * 1000 * (ov / (t.1 - h.1))
        }
    }

    // MARK: pairwise matching

    /// Matches all signals. Recorders (audio-only files) are compared with everything; cameras are compared
    /// with each other only when they are not already connected through a recorder or another camera.
    func matchAll(_ sig: [[Float]], isRecorder: [Bool], keys: [String?]? = nil,
                  cache: PairCache? = nil,
                  progress: @escaping (Double, String) -> Void,
                  cancelled: @escaping () -> Bool) -> [SyncEdge] {
        let N = sig.count
        let usable = (0..<N).filter { Double(sig[$0].count) > sr * minOverlap }
        var parent = Array(0..<N)
        func find(_ a: Int) -> Int { var a = a; while parent[a] != a { parent[a] = parent[parent[a]]; a = parent[a] }; return a }
        func unite(_ a: Int, _ b: Int) { parent[find(a)] = find(b) }

        let recs = usable.filter { isRecorder[$0] }.sorted { sig[$0].count > sig[$1].count }
        let cams = usable.filter { !isRecorder[$0] }.sorted { sig[$0].count > sig[$1].count }
        let anchors = recs + cams
        var done = Set<Int>()           // pair keys i*N+j evaluated
        var edges: [SyncEdge] = []
        let totalPairs = max(1, usable.count * (usable.count - 1) / 2)
        var evaluated = 0

        for (ai, a) in anchors.enumerated() {
            if cancelled() { break }
            let anchorIsRec = ai < recs.count
            var cands = usable.filter { $0 != a && !done.contains(min(a, $0) * N + max(a, $0)) }
            _ = anchorIsRec
            for c in cands { done.insert(min(a, c) * N + max(a, c)) }
            // answer from the match cache where possible
            if let cache = cache, let keys = keys, let ka = keys[a] {
                var still: [Int] = []
                for c in cands {
                    guard let kc = keys[c], let ce = cache.get(ka, kc), ce.psr >= threshold || ce.complete else {
                        still.append(c); continue
                    }
                    evaluated += 1
                    guard ce.psr >= threshold else { continue }
                    var e = SyncEdge(i: a, j: c, offset: ce.lag, confidence: ce.psr, overlap: ce.overlap,
                                     driftPPM: ce.driftPPM, driftMs: ce.driftMs)
                    if measureDrift && e.driftPPM == nil {
                        estimateDrift(&e, sig[a], sig[c])
                        var upd = ce; upd.driftPPM = e.driftPPM; upd.driftMs = e.driftMs
                        if e.driftPPM != nil { cache.put(ka, kc, upd) }
                    }
                    edges.append(e)
                    unite(a, c)
                }
                progress(Double(evaluated) / Double(totalPairs), "Matching")
                cands = still
            }
            // group candidates by FFT size
            var byN: [Int: [Int]] = [:]
            for c in cands { byN[nextPow2(sig[a].count + sig[c].count - 1), default: []].append(c) }
            for (n, list) in byN.sorted(by: { $0.key > $1.key }) {
                if cancelled() { break }
                let X = sig[a].withUnsafeBufferPointer { spectrum($0, n: n) }
                let perThreadBytes = Double(n) * 16
                let threads = max(1, min(maxThreads, Int(1.6e9 / perThreadBytes), list.count))
                var results = [SyncEdge?](repeating: nil, count: list.count)
                let rlock = NSLock()
                var next = 0
                DispatchQueue.concurrentPerform(iterations: threads) { _ in
                    while true {
                        rlock.lock()
                        let k = next; next += 1
                        rlock.unlock()
                        if k >= list.count || cancelled() { break }
                        let c = list[k]
                        let (found, complete) = self.match(X: X, x: sig[a], y: sig[c])
                        let ka = keys?[a] ?? nil, kc = keys?[c] ?? nil
                        guard let m = found, m.psr >= threshold else {
                            if let cache = cache, let ka = ka, let kc = kc {
                                cache.put(ka, kc, PairCache.Entry(lag: found?.lag ?? 0, psr: found?.psr ?? 0,
                                                                  overlap: found?.overlap ?? 0, complete: complete))
                            }
                            rlock.lock(); evaluated += 1; rlock.unlock()
                            progress(Double(evaluated) / Double(totalPairs), "Matching")
                            continue
                        }
                        var e = SyncEdge(i: a, j: c, offset: m.lag, confidence: m.psr, overlap: m.overlap)
                        if measureDrift { estimateDrift(&e, sig[a], sig[c]) }
                        if let cache = cache, let ka = ka, let kc = kc {
                            cache.put(ka, kc, PairCache.Entry(lag: m.lag, psr: m.psr, overlap: m.overlap, complete: complete,
                                                              driftPPM: e.driftPPM, driftMs: e.driftMs))
                        }
                        rlock.lock(); results[k] = e; evaluated += 1; rlock.unlock()
                        progress(Double(evaluated) / Double(totalPairs), "Matching")
                    }
                }
                for e in results.compactMap({ $0 }) {
                    edges.append(e)
                    unite(e.i, e.j)
                }
            }
        }
        progress(1, "Matching")
        return edges
    }

    /// Whole-clip match; for long clips that fail (clock drift smears the peak) retry with 90 s chunks.
    /// `complete` is true when every search was tried, so the result is valid for any threshold.
    func match(X: Spectrum, x: [Float], y: [Float]) -> (Match?, complete: Bool) {
        let whole = y.withUnsafeBufferPointer { correlate(X: X, lx: x.count, y: $0, minOverlap: minOverlap) }
        if let w = whole, w.psr >= threshold { return (w, false) }
        let chunk = Int(90 * sr)
        guard y.count > Int(150 * sr) else { return (whole, true) }
        var best = whole
        let starts = [0, (y.count - chunk) / 2, y.count - chunk]
        for st in starts {
            var part = Array(y[st..<(st + chunk)])
            condition(&part, sampleRate: sr, taper: 0.25)
            guard let m = part.withUnsafeBufferPointer({ correlate(X: X, lx: x.count, y: $0, minOverlap: minOverlap) }) else { continue }
            let lag = m.lag - Double(st) / sr
            let lagS = Int(lag * sr)
            let adj = Match(lag: lag, psr: m.psr,
                            overlap: Double(min(x.count, lagS + y.count) - max(0, lagS)) / sr)
            if best == nil || adj.psr > best!.psr { best = adj }
            if adj.psr >= threshold { return (best, false) }
        }
        return (best, true)
    }

    // MARK: grouping

    /// Facts about each clip used to reject impossible placements.
    struct ClipFacts {
        var duration: Double
        var isRecorder: Bool
        var camera: String          // clips with the same camera can't overlap in time
        var recorded: Double?       // recording start from file metadata (epoch seconds), if known
    }

    struct Rejection { var edge: SyncEdge; var reason: String }

    /// Groups clips into sync groups. Matches are used strongest first; a match is refused if it would
    /// make two clips from the same camera overlap, or contradict the clips' recording times
    /// (same camera: more than 5 minutes; different cameras recorded within 30 days: more than 13 hours,
    /// which still allows a camera set to the wrong time zone).
    static func buildGroups(count N: Int, edges: [SyncEdge], facts: [ClipFacts],
                            tolerance: Double = 0.1) -> (groups: [SyncGroup], unsynced: [Int], rejected: [Rejection]) {
        var cluster = Array(0..<N)                    // cluster id of each clip
        var members: [Int: [Int]] = [:]
        for i in 0..<N { members[i] = [i] }
        var pos = [Double](repeating: 0, count: N)    // position within its cluster
        var treeIdx: [Int: [Int]] = [:]               // cluster -> edge indices used
        var rejected: [Rejection] = []

        func conflict(_ a: Int, _ pa: Double, _ b: Int, _ pb: Double) -> String? {
            let fa = facts[a], fb = facts[b]
            let sameCam = fa.camera == fb.camera && fa.isRecorder == fb.isRecorder
            if sameCam {
                let ov = min(pa + fa.duration, pb + fb.duration) - max(pa, pb)
                let duplicate = abs(pa - pb) < 0.5 && abs(fa.duration - fb.duration) < max(1, 0.02 * fa.duration)
                if ov > 0.5 && !duplicate { return "two \(fa.camera) clips would overlap" }
            }
            if let ra = fa.recorded, let rb = fb.recorded {
                let clockGap = abs((ra - pa) - (rb - pb))     // disagreement between sync and recording times
                if sameCam && clockGap > 300 { return "\(fa.camera) recording times disagree by \(Int(clockGap / 60)) min" }
                if !sameCam && abs(ra - rb) < 30 * 86400 && clockGap > 13 * 3600 {
                    return "recording times are \(Int(clockGap / 3600)) hours apart"
                }
            }
            return nil
        }

        let order = edges.indices.sorted { edges[$0].confidence > edges[$1].confidence }
        var sameCluster: [Int] = []
        for k in order {
            let e = edges[k]
            let ci = cluster[e.i], cj = cluster[e.j]
            if ci == cj { sameCluster.append(k); continue }
            let shift = pos[e.i] + e.offset - pos[e.j]     // move cluster cj by this
            var why: String? = nil
            outer: for a in members[ci]! {
                for b in members[cj]! {
                    if let w = conflict(a, pos[a], b, pos[b] + shift) { why = w; break outer }
                }
            }
            if let w = why { rejected.append(Rejection(edge: e, reason: w)); continue }
            // merge the smaller cluster into the larger one
            let (keep, drop, d) = members[ci]!.count >= members[cj]!.count ? (ci, cj, shift) : (cj, ci, -shift)
            for m in members[drop]! { pos[m] += d; cluster[m] = keep }
            members[keep]! += members[drop]!
            members[drop] = nil
            treeIdx[keep, default: []] += (treeIdx[drop] ?? []) + [k]
            treeIdx[drop] = nil
        }

        var groups: [SyncGroup] = []
        var loners: [Int] = []
        for (cid, mem) in members {
            if mem.count == 1 { loners.append(mem[0]); continue }
            let root = mem.max { (facts[$0].isRecorder ? 1 : 0, facts[$0].duration) < (facts[$1].isRecorder ? 1 : 0, facts[$1].duration) }!
            var position: [Int: Double] = [:]
            for m in mem { position[m] = pos[m] - pos[root] }
            var conflicts: [(Int, Int, Double)] = []
            for k in sameCluster where cluster[edges[k].i] == cid {
                let e = edges[k]
                let gap = abs((position[e.j]! - position[e.i]!) - e.offset)
                if gap > 2 {
                    rejected.append(Rejection(edge: e, reason: "matched the same sound at another moment (\(Int(gap)) s off), probably repeated music"))
                } else if gap > tolerance {
                    conflicts.append((e.i, e.j, gap))
                }
            }
            let sorted = mem.sorted { position[$0]! < position[$1]! }
            groups.append(SyncGroup(members: sorted, root: root, position: position,
                                    tree: (treeIdx[cid] ?? []).map { edges[$0] }, conflicts: conflicts))
        }
        loners.sort()
        groups.sort { ($0.members.count, -($0.members.first ?? 0)) > ($1.members.count, -($1.members.first ?? 0)) }
        return (groups, loners, rejected)
    }
}

// MARK: - Signal conditioning

/// Remove DC and taper both ends with a raised cosine so a clip's hard start/stop (and steady hum
/// leaking through those edges) cannot produce a false correlation peak.
func condition(_ x: inout [Float], sampleRate: Double, taper: Double = 1.0) {
    guard !x.isEmpty else { return }
    var mean = 0.0
    for v in x { mean += Double(v) }
    let m = Float(mean / Double(x.count))
    let t = min(Int(taper * sampleRate), x.count / 4)
    x.withUnsafeMutableBufferPointer { p in
        for i in 0..<p.count { p[i] -= m }
        if t > 1 {
            for i in 0..<t {
                let w = Float(0.5 - 0.5 * cos(Double.pi * Double(i) / Double(t)))
                p[i] *= w
                p[p.count - 1 - i] *= w
            }
        }
    }
}

// MARK: - Decimation helper (8 kHz -> 4 kHz, windowed-sinc low-pass)

func decimateBy2(_ x: [Float]) -> [Float] {
    let taps = 31, m = taps / 2
    var h = [Float](repeating: 0, count: taps)
    let fc = 0.45 * 0.5   // cutoff relative to input rate (0.225 * 8k = 1.8 kHz... keeps band)
    var sum: Float = 0
    for i in 0..<taps {
        let t = Double(i - m)
        let sinc = t == 0 ? 2 * fc : sin(2 * Double.pi * fc * t) / (Double.pi * t)
        let w = 0.54 - 0.46 * cos(2 * Double.pi * Double(i) / Double(taps - 1))
        h[i] = Float(sinc * w); sum += h[i]
    }
    for i in 0..<taps { h[i] /= sum }
    let outN = x.count / 2
    var y = [Float](repeating: 0, count: outN)
    x.withUnsafeBufferPointer { xp in
        h.withUnsafeBufferPointer { hp in
            for o in 0..<outN {
                let c = o * 2
                var acc: Float = 0
                let lo = max(0, c - m), hi = min(x.count - 1, c + m)
                var i = lo
                while i <= hi { acc += xp[i] * hp[i - c + m]; i += 1 }
                y[o] = acc
            }
        }
    }
    return y
}
