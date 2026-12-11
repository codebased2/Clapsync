import Foundation
// usage: enginetest rec1.f32 ... (files named *.rec.f32 are recorders); raw float32 mono @ 4 kHz
let args = Array(CommandLine.arguments.dropFirst())
var sigs: [[Float]] = []
var isRec: [Bool] = []
for a in args {
    let d = try! Data(contentsOf: URL(fileURLWithPath: a))
    var x: [Float] = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }; condition(&x, sampleRate: 4000); sigs.append(x)
    isRec.append(a.contains(".rec."))
}
let eng = SyncEngine()
let t = Date()
let edges = eng.matchAll(sigs, isRecorder: isRec, progress: { _, _ in }, cancelled: { false })
print("time", String(format: "%.2f", Date().timeIntervalSince(t)))
for e in edges {
    print(e.i, e.j, String(format: "off %.4f psr %.1f ov %.1f drift %@", e.offset, e.confidence, e.overlap,
                           e.driftPPM.map { String(format: "%.1fppm %.1fms", $0, e.driftMs!) } ?? "-"))
}
let (g, l) = SyncEngine.buildGroups(count: sigs.count, edges: edges, durations: sigs.map { Double($0.count) / 4000 }, isRecorder: isRec)
for gg in g { print(gg.members.map { "\($0)@\(String(format: "%.3f", gg.position[$0]!))" }, gg.conflicts.map { "\($0.0)-\($0.1)" }) }
print("unsynced", l)
