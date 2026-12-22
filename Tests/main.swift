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
let facts = (0..<sigs.count).map { SyncEngine.ClipFacts(duration: Double(sigs[$0].count) / 4000, isRecorder: isRec[$0], camera: "cam\($0)", recorded: nil) }
let edges = eng.matchAll(sigs, facts: facts, progress: { _, _ in }, cancelled: { false })
print("time", String(format: "%.2f", Date().timeIntervalSince(t)))
for e in edges {
    print(e.i, e.j, String(format: "off %.4f agree %.0f%% of %d, overlap %.1f, drift %@", e.offset, e.agreement * 100, e.windows, e.overlap,
                           e.driftPPM.map { String(format: "%.1fppm %.1fms", $0, e.driftMs!) } ?? "-"))
}
let (g, l, rej) = SyncEngine.buildGroups(count: sigs.count, edges: edges, facts: facts)
print("rejected", rej.map { "\($0.edge.i)-\($0.edge.j): \($0.reason)" })
for gg in g { print(gg.members.map { "\($0)@\(String(format: "%.3f", gg.position[$0]!))" }, gg.conflicts.map { "\($0.0)-\($0.1)" }) }
print("unsynced", l)
