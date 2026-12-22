// Clapsync sync engine: finds candidate offsets by whitened cross-correlation, checks each one across the
// whole overlap, measures clock drift and groups the clips that match.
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
        for k in 0..<(cnt / 2) { re[k] = x[2 * k]; im[k] = x[2 * k + 1] }
        if cnt % 2 == 1 { re[cnt / 2] = x[cnt - 1] }
        portable(re, im, inverse: false)
        split(re, im, inverse: false)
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
        split(re, im, inverse: true)
        portable(re, im, inverse: true)
        for k in 0..<h { out[2 * k] = re[k]; out[2 * k + 1] = im[k] }
        #endif
    }

    #if !canImport(Accelerate)
    private lazy var tw: (c: [Float], s: [Float]) = {
        var c = [Float](repeating: 0, count: half), s = c
        for k in 0..<half { let a = 2 * Double.pi * Double(k) / Double(n); c[k] = Float(cos(a)); s[k] = Float(-sin(a)) }
        return (c, s)
    }()

    /// Complex FFT of length n/2, in place.
    private func portable(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>, inverse: Bool) {
        let m = half
        if m < 2 { return }
        var j = 0
        for i in 1..<m {
            var bit = m >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j |= bit
            if i < j { swap(&re[i], &re[j]); swap(&im[i], &im[j]) }
        }
        let sg: Float = inverse ? -1 : 1
        tw.c.withUnsafeBufferPointer { cp in tw.s.withUnsafeBufferPointer { sp in
            // recursive order keeps big transforms in cache
            func pass(_ base: Int, _ len: Int) {
                if len < 2 { return }
                let hl = len / 2, step = n / len
                if len > 4096 { pass(base, hl); pass(base + hl, hl) } else {
                    var l = 2
                    while l < len {
                        let q = l / 2, st = n / l
                        var i = base
                        while i < base + len { butterflies(i, q, st); i += l }
                        l <<= 1
                    }
                }
                butterflies(base, hl, step)
            }
            func butterflies(_ i: Int, _ q: Int, _ st: Int) {
                for k in 0..<q {
                    let c = cp[k * st], s = sp[k * st] * sg
                    let a = i + k, b = a + q
                    let tr = re[b] * c - im[b] * s, ti = re[b] * s + im[b] * c
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                }
            }
            pass(0, m)
        } }
    }

    /// Convert between the half-length complex spectrum and the packed real spectrum.
    private func split(_ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>, inverse: Bool) {
        let m = half
        let r0 = re[0], i0 = im[0]
        re[0] = r0 + i0; im[0] = r0 - i0
        if inverse { re[0] *= 0.5; im[0] *= 0.5 }
        var k = 1
        while k <= m / 2 {
            let j = m - k
            let er = 0.5 * (re[k] + re[j]), ei = 0.5 * (im[k] - im[j])
            let or = 0.5 * (im[k] + im[j]), oi = 0.5 * (re[j] - re[k])
            if !inverse {
                let c = tw.c[k], s = tw.s[k]
                let tr = or * c - oi * s, ti = or * s + oi * c
                re[k] = er + tr; im[k] = ei + ti
                re[j] = er - tr; im[j] = ti - ei
            } else {
                // X[k] = E + W*O, X[m-k]* = E - W*O
                let dr = 0.5 * (re[k] - re[j]), di = 0.5 * (im[k] + im[j])
                let c = tw.c[k], s = -tw.s[k]
                let zr = dr * c - di * s, zi = dr * s + di * c      // O
                re[k] = er - zi; im[k] = ei + zr
                re[j] = er + zi; im[j] = zr - ei
            }
            k += 1
        }
    }
    #endif
}

/// Lets worker threads write separate elements of one array.
struct SendablePointer<T>: @unchecked Sendable { let p: UnsafeMutablePointer<T>; init(_ p: UnsafeMutablePointer<T>) { self.p = p } }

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
    var offset: Double          // seconds: start(j) - start(i), measured at the middle of the overlap
    var confidence: Double      // evidence: agreeing windows x agreement (used to rank matches)
    var overlap: Double         // seconds
    var agreement: Double = 1   // share of the overlap's windows that agree on this offset, 0...1
    var windows: Int = 0        // windows checked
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

/// A possible offset between two signals and how well it survived checking.
struct Match {
    var lag: Double             // start(y) - start(x), seconds
    var peak: Double            // height of the correlation peak over the noise (x RMS)
    var overlap: Double = 0
    var agree: Int = 0
    var windows: Int = 0
    var slope: Double = 0       // clock drift, seconds per second
    var agreement: Double { windows > 0 ? Double(agree) / Double(windows) : 0 }
    var evidence: Double { Double(agree) * agreement }
}

// MARK: - Engine
//
// How a match is made:
//   1. level:  each signal is divided by its own running loudness, so one bang can't dominate;
//   2. search: whitened cross-correlation (GCC-PHAT) of the two files gives a few candidate offsets;
//   3. check:  the overlap at each candidate is cut into windows and every window is asked, on its own,
//              where it lines up. A real match agrees from end to end. A shared thump, a loop or the
//              same song at another moment only agrees here and there.

final class SyncEngine {
    let sr: Double
    let bandLo: Double
    let bandHi: Double
    /// Share of the overlap that has to agree. Real matches are typically 0.9+, wrong ones below 0.3.
    var minAgreement: Double = 0.5
    var minOverlap: Double = 3
    var candidates = 6
    var maxThreads = max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 1))

    private var fftCache: [Int: RealFFT] = [:]
    private let lock = NSLock()

    init(sampleRate: Double = 4000, band: (Double, Double) = (100, 1800)) {
        sr = sampleRate; bandLo = band.0; bandHi = band.1
    }

    func fft(_ n: Int) -> RealFFT {
        lock.lock(); defer { lock.unlock() }
        if let f = fftCache[n] { return f }
        let f = RealFFT(n: n)
        fftCache[n] = f
        return f
    }

    func accept(_ m: Match) -> Bool {
        if m.windows >= 6 { return m.agree >= 5 && m.agreement >= minAgreement }
        // very short overlaps: every window must agree and the peak itself must be clear
        return m.windows >= 3 && m.agree == m.windows && m.peak >= 8
    }

    // MARK: 1. level

    /// Divide by the running RMS (0.5 s) and limit peaks.
    func level(_ x: [Float]) -> [Float] {
        let n = x.count
        guard n > 16 else { return x }
        var mean = 0.0
        for v in x { mean += Double(v) }
        mean /= Double(n)
        let half = max(1, Int(0.25 * sr))
        var total = 0.0
        for v in x { let d = Double(v) - mean; total += d * d }
        let floorRMS = 0.02 * (total / Double(n)).squareRoot() + 1e-9
        var out = [Float](repeating: 0, count: n)
        var acc = 0.0, cnt = 0
        x.withUnsafeBufferPointer { p in
            for i in 0..<min(half, n) { let d = Double(p[i]) - mean; acc += d * d; cnt += 1 }
            for i in 0..<n {
                if i + half < n { let d = Double(p[i + half]) - mean; acc += d * d; cnt += 1 }
                if i - half - 1 >= 0 { let d = Double(p[i - half - 1]) - mean; acc -= d * d; cnt -= 1 }
                let r = (max(0, acc) / Double(max(1, cnt))).squareRoot()
                out[i] = Float(max(-3, min(3, (Double(p[i]) - mean) / (r + floorRMS))))
            }
        }
        return out
    }

    // MARK: 2. search

    private func bandBins(_ n: Int) -> (Int, Int) {
        (max(1, Int((bandLo * Double(n) / sr).rounded(.up))), min(n / 2, Int(bandHi * Double(n) / sr) + 1))
    }

    /// Whitened spectrum: every frequency in the band gets equal weight, the rest is zero.
    func whiteSpectrum(_ x: UnsafeBufferPointer<Float>, n: Int) -> Spectrum {
        let s = Spectrum(n: n)
        fft(n).forward(x, re: s.re, im: s.im)
        let (k0, k1) = bandBins(n)
        var sum = 0.0
        for k in k0..<k1 { sum += Double((s.re[k] * s.re[k] + s.im[k] * s.im[k]).squareRoot()) }
        let eps = Float(0.001 * sum / Double(max(1, k1 - k0))) + 1e-20
        for k in 0..<k0 { s.re[k] = 0; s.im[k] = 0 }
        for k in k0..<k1 {
            let w = 1 / ((s.re[k] * s.re[k] + s.im[k] * s.im[k]).squareRoot() + eps)
            s.re[k] *= w; s.im[k] *= w
        }
        for k in k1..<(n / 2) { s.re[k] = 0; s.im[k] = 0 }
        return s
    }

    /// The best few offsets of y against x (given x's white spectrum), at least 0.25 s apart.
    func search(X: Spectrum, lx: Int, y: UnsafeBufferPointer<Float>) -> [Match] {
        let n = X.n, h = n / 2, ly = y.count
        let mo = Int(min(minOverlap, 2) * sr)
        guard lx > mo, ly > mo else { return [] }
        let Y = whiteSpectrum(y, n: n)
        let (k0, k1) = bandBins(n)
        for k in k0..<k1 {
            let xr = X.re[k], xi = X.im[k], a = Y.re[k], b = Y.im[k]
            Y.re[k] = xr * a + xi * b
            Y.im[k] = xi * a - xr * b
        }
        let out = UnsafeMutablePointer<Float>.allocate(capacity: n)
        defer { out.deallocate() }
        fft(n).inverse(re: Y.re, im: Y.im, out: out)
        _ = h
        let lo = mo - ly, hi = lx - mo            // allowed lags
        let block = max(1, Int(0.25 * sr))
        var best: [(v: Float, lag: Int)] = []
        var energy = 0.0
        var lag = lo
        while lag < hi {
            let end = min(hi, lag + block)
            var bv: Float = -1, bl = lag
            var e: Float = 0
            for l in lag..<end {
                let v = abs(l >= 0 ? out[l] : out[n + l])
                e += v * v
                if v > bv { bv = v; bl = l }
            }
            energy += Double(e)
            best.append((bv, bl))
            lag = end
        }
        let rms = Float((energy / Double(max(1, hi - lo))).squareRoot()) + 1e-30
        best.sort { $0.v > $1.v }
        var res: [Match] = []
        for b in best {
            if res.count >= candidates { break }
            if res.contains(where: { abs($0.lag * sr - Double(b.lag)) < Double(block) }) { continue }
            res.append(Match(lag: Double(b.lag) / sr, peak: Double(b.v / rms)))
        }
        return res
    }

    // MARK: 3. check

    /// Ask windows across the whole overlap where they line up, and count how many agree with `m.lag`
    /// (allowing for a small, steady clock drift). Updates the offset, drift and agreement.
    func verify(_ m: Match, _ x: [Float], _ y: [Float]) -> Match {
        var r = m
        let lagS = Int((m.lag * sr).rounded())
        let a = max(0, lagS), b = min(x.count, lagS + y.count)
        r.overlap = Double(max(0, b - a)) / sr
        r.agree = 0; r.windows = 0; r.slope = 0
        guard r.overlap >= minOverlap else { return r }
        let W = Int(min(4, max(1, r.overlap / 3)) * sr)
        let search = Int(sr)                                   // each window may look 1 s either way
        let total = (b - a) / W
        guard total >= 3 else { return r }
        let count = min(total, 120)
        let n = nextPow2(W + 2 * search)
        let f = fft(n)
        let (k0, k1) = bandBins(n)
        let X = Spectrum(n: n), Y = Spectrum(n: n)
        let out = UnsafeMutablePointer<Float>.allocate(capacity: n)
        var xb = [Float](repeating: 0, count: W + 2 * search)
        defer { out.deallocate() }

        var ts: [Double] = [], ds: [Double] = []                // window centre, offset from m.lag
        ts.reserveCapacity(count); ds.reserveCapacity(count)

        func vote(_ w: Int) {
            let s = a + w * W                                    // window start in x
            for i in 0..<xb.count {
                let p = s - search + i
                xb[i] = p >= 0 && p < x.count ? x[p] : 0
            }
            xb.withUnsafeBufferPointer { f.forward($0, re: X.re, im: X.im) }
            y.withUnsafeBufferPointer { yp in
                f.forward(UnsafeBufferPointer(rebasing: yp[(s - lagS)..<(s - lagS + W)]), re: Y.re, im: Y.im)
            }
            for k in 0..<k0 { Y.re[k] = 0; Y.im[k] = 0 }
            for k in k0..<k1 {
                let rr = X.re[k] * Y.re[k] + X.im[k] * Y.im[k]
                let ri = X.im[k] * Y.re[k] - X.re[k] * Y.im[k]
                let w = 1 / ((rr * rr + ri * ri).squareRoot() + 1e-12)
                Y.re[k] = rr * w; Y.im[k] = ri * w
            }
            for k in k1..<(n / 2) { Y.re[k] = 0; Y.im[k] = 0 }
            f.inverse(re: Y.re, im: Y.im, out: out)
            var bv: Float = -1, bi = 0
            for i in 0...(2 * search) { let v = abs(out[i]); if v > bv { bv = v; bi = i } }
            var frac = 0.0
            if bi > 0 && bi < 2 * search {
                let y0 = Double(abs(out[bi - 1])), y1 = Double(bv), y2 = Double(abs(out[bi + 1]))
                let den = y0 - 2 * y1 + y2
                if den != 0 { frac = max(-0.5, min(0.5, 0.5 * (y0 - y2) / den)) }
            }
            ts.append(Double(s + W / 2) / sr)
            ds.append((Double(bi - search) + frac) / sr)
        }

        // a quick look at 12 windows rules out most wrong candidates
        let order = (0..<count).map { count == 1 ? 0 : $0 * (total - 1) / (count - 1) }
        if count > 24 {
            let quick = (0..<12).map { order[$0 * (count - 1) / 11] }
            for w in quick { vote(w) }
            let q = consensus(ts, ds, span: r.overlap)
            if q.count < 4 {
                r.agree = q.count; r.windows = 12
                return r
            }
            ts.removeAll(keepingCapacity: true); ds.removeAll(keepingCapacity: true)
        }
        for w in order { vote(w) }
        let c = consensus(ts, ds, span: r.overlap)
        r.agree = c.count
        r.windows = ts.count
        r.slope = c.slope
        r.lag = m.lag + (Double(lagS) / sr - m.lag) + c.offset
        return r
    }

    /// Largest set of windows whose offsets sit on one line d = offset + slope * (t - middle).
    private func consensus(_ t: [Double], _ d: [Double], span: Double) -> (count: Int, offset: Double, slope: Double) {
        guard !t.isEmpty else { return (0, 0, 0) }
        let tol = 0.025, near = 0.25
        let mid = (t.min()! + t.max()!) / 2
        let slopes: [Double] = span < 120 ? [0] : (-20...20).map { Double($0) * 10e-6 }
        var best = (count: 0, offset: 0.0, slope: 0.0)
        for s in slopes.sorted(by: { abs($0) < abs($1) }) {
            let r = zip(t, d).map { $1 - s * ($0 - mid) }.filter { abs($0) <= near }.sorted()
            var lo = 0
            for hi in r.indices {
                while r[hi] - r[lo] > 2 * tol { lo += 1 }
                if hi - lo + 1 > best.count { best = (hi - lo + 1, r[(lo + hi) / 2], s) }
            }
        }
        // refine with a straight-line fit through the agreeing windows
        var st = 0.0, sd = 0.0, stt = 0.0, std = 0.0, n = 0.0
        for (ti, di) in zip(t, d) where abs(di - best.offset - best.slope * (ti - mid)) <= tol {
            let u = ti - mid
            st += u; sd += di; stt += u * u; std += u * di; n += 1
        }
        if n >= 3 {
            let den = n * stt - st * st
            if span >= 120 && den > 1e-6 {
                best.slope = (n * std - st * sd) / den
                best.offset = (sd - best.slope * st) / n
            } else {
                best.slope = 0
                best.offset = sd / n
            }
        }
        return best
    }

    // MARK: pairs

    /// Full comparison of two levelled signals. `x` should be the longer one.
    func match(X: Spectrum, x: [Float], y: [Float]) -> Match? {
        var best: Match? = nil
        func consider(_ list: [Match]) -> Bool {
            for c in list {
                let v = verify(c, x, y)
                if best == nil || v.evidence > best!.evidence { best = v }
                if accept(v) && v.agreement > 0.8 { return true }
            }
            return best.map { accept($0) } ?? false
        }
        let whole = y.withUnsafeBufferPointer { search(X: X, lx: x.count, y: $0) }
        if consider(whole) { return best }
        // long files: clock drift can blur the peak, and partly overlapping files dilute it
        let chunk = Int(90 * sr)
        if y.count > Int(150 * sr) {
            for st in [0, (y.count - chunk) / 2, y.count - chunk] {
                let part = y.withUnsafeBufferPointer { p in
                    search(X: X, lx: x.count, y: UnsafeBufferPointer(rebasing: p[st..<(st + chunk)]))
                }
                let shifted = part.prefix(3).map { Match(lag: $0.lag - Double(st) / sr, peak: $0.peak) }
                if consider(shifted) { return best }
            }
        }
        return best
    }

    /// Convenience for two raw signals.
    func compare(_ x: [Float], _ y: [Float]) -> Match? {
        let a = level(x), b = level(y)
        let X = a.withUnsafeBufferPointer { whiteSpectrum($0, n: nextPow2(a.count + b.count)) }
        return match(X: X, x: a, y: b)
    }

    private func edge(_ a: Int, _ c: Int, _ m: Match) -> SyncEdge {
        var e = SyncEdge(i: a, j: c, offset: m.lag, confidence: m.evidence, overlap: m.overlap,
                         agreement: m.agreement, windows: m.windows)
        if m.overlap >= 120 { e.driftPPM = m.slope * 1e6; e.driftMs = m.slope * m.overlap * 1000 }
        return e
    }

    /// Matches all signals, longest first. Once two clips are placed in the same group their relation is
    /// known, so later pairs are only checked at the predicted offset instead of searched from scratch.
    func matchAll(_ raw: [[Float]], facts: [ClipFacts], keys: [String?]? = nil,
                  cache: PairCache? = nil,
                  progress: @escaping (Double, String) -> Void,
                  cancelled: @escaping () -> Bool) -> [SyncEdge] {
        let N = raw.count
        var sig = [[Float]](repeating: [], count: N)
        sig.withUnsafeMutableBufferPointer { buf in
            let base = SendablePointer(buf.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: N) { i in
                let v = self.level(raw[i])
                base.p[i] = v
            }
        }
        let usable = (0..<N).filter { Double(sig[$0].count) > sr * minOverlap }
        let anchors = usable.sorted { (sig[$0].count, $1) > (sig[$1].count, $0) }
        let totalPairs = max(1, usable.count * (usable.count - 1) / 2)
        var evaluated = 0
        var edges: [SyncEdge] = []

        for (ai, a) in anchors.enumerated() {
            if cancelled() { break }
            // where everything stands so far
            var place: [Int: (g: Int, p: Double)] = [:]
            for (gi, g) in SyncEngine.buildGroups(count: N, edges: edges, facts: facts).groups.enumerated() {
                for (k, p) in g.position { place[k] = (gi, p) }
            }
            enum Job { case check(Double), full }
            var jobs: [(c: Int, job: Job)] = []
            for c in anchors[(ai + 1)...] {
                let fa = facts[a], fc = facts[c]
                if fa.camera == fc.camera && fa.isRecorder == fc.isRecorder
                    && abs(fa.duration - fc.duration) > max(1, 0.02 * fa.duration) {
                    evaluated += 1; continue                       // one camera can't record two clips at once
                }
                if let pa = place[a], let pc = place[c], pa.g == pc.g {
                    let lag = pc.p - pa.p
                    if min(fa.duration, lag + fc.duration) - max(0, lag) < minOverlap { evaluated += 1; continue }
                    jobs.append((c, .check(lag))); continue
                }
                if let cache = cache, let ka = keys?[a] ?? nil, let kc = keys?[c] ?? nil, let e = cache.get(ka, kc) {
                    let m = Match(lag: e.lag, peak: e.peak, overlap: e.overlap, agree: e.agree, windows: e.windows, slope: e.slope)
                    if accept(m) { edges.append(edge(a, c, m)) }
                    evaluated += 1; continue
                }
                jobs.append((c, .full))
            }
            progress(Double(evaluated) / Double(totalPairs), "Matching")
            if jobs.isEmpty { continue }

            // one spectrum of the anchor per transform size, largest first
            var byN: [Int: [Int]] = [:]
            for (k, j) in jobs.enumerated() {
                if case .full = j.job { byN[nextPow2(sig[a].count + sig[j.c].count), default: []].append(k) }
                else { byN[0, default: []].append(k) }
            }
            for (n, list) in byN.sorted(by: { $0.key > $1.key }) {
                if cancelled() { break }
                let X = n > 0 ? sig[a].withUnsafeBufferPointer { whiteSpectrum($0, n: n) } : nil
                let threads = max(1, min(maxThreads, n > 0 ? Int(1.6e9 / (Double(n) * 8)) : maxThreads, list.count))
                var results = [SyncEdge?](repeating: nil, count: list.count)
                let rlock = NSLock()
                var next = 0
                DispatchQueue.concurrentPerform(iterations: threads) { _ in
                    while true {
                        rlock.lock()
                        let k = next; next += 1
                        rlock.unlock()
                        if k >= list.count || cancelled() { break }
                        let j = jobs[list[k]]
                        var found: Match? = nil
                        switch j.job {
                        case .check(let lag):
                            let v = self.verify(Match(lag: lag, peak: 0), sig[a], sig[j.c])
                            if v.windows >= 6 && self.accept(v) { found = v }
                        case .full:
                            if let X = X, let m = self.match(X: X, x: sig[a], y: sig[j.c]) {
                                if let cache = cache, let ka = keys?[a] ?? nil, let kc = keys?[j.c] ?? nil {
                                    cache.put(ka, kc, PairCache.Entry(lag: m.lag, peak: m.peak, overlap: m.overlap,
                                                                      agree: m.agree, windows: m.windows, slope: m.slope))
                                }
                                if self.accept(m) { found = m }
                            }
                        }
                        rlock.lock()
                        if let m = found { results[k] = self.edge(a, j.c, m) }
                        evaluated += 1
                        let p = Double(evaluated) / Double(totalPairs)
                        rlock.unlock()
                        progress(p, "Matching")
                    }
                }
                edges += results.compactMap { $0 }
            }
        }
        progress(1, "Matching")
        return edges
    }

    // MARK: grouping

    /// Facts about each clip used to reject impossible placements.
    struct ClipFacts {
        var duration: Double
        var isRecorder: Bool
        var camera: String          // clips with the same camera can't overlap in time
        var recorded: Double?       // recording start (epoch seconds), only if the file is a camera original:
                                    // a re-exported clip carries its export date, which says nothing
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
