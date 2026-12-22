import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Look

enum Theme {
    static let back = Color(red: 0.086, green: 0.094, blue: 0.122)
    static let panel = Color(red: 0.120, green: 0.130, blue: 0.165)
    static let text = Color(red: 0.92, green: 0.93, blue: 0.95)
    static let dim = Color(red: 0.58, green: 0.61, blue: 0.68)
    static let blue = Color(red: 0.25, green: 0.56, blue: 0.98)
    static let green = Color(red: 0.20, green: 0.68, blue: 0.40)
    static let orange = Color(red: 0.96, green: 0.55, blue: 0.20)
    static let loose = Color(red: 0.45, green: 0.47, blue: 0.52)
    static let cameras: [Color] = [
        blue, orange,
        Color(red: 0.62, green: 0.40, blue: 0.95), Color(red: 0.12, green: 0.72, blue: 0.62),
        Color(red: 0.93, green: 0.33, blue: 0.50), Color(red: 0.80, green: 0.70, blue: 0.15),
    ]
}

extension AppState {
    /// One colour per camera; audio recorders are green.
    func color(camera: String, kind: MediaKind) -> Color {
        if kind == .audio { return Theme.green }
        let cams = cameraOrder.filter { $0.kind == .video }.map { $0.name }
        return Theme.cameras[(cams.firstIndex(of: camera) ?? 0) % Theme.cameras.count]
    }
}

struct FilledButton: ButtonStyle {
    var color: Color = Theme.blue
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(configuration.isPressed ? 0.7 : 1)))
            .opacity(isEnabled ? 1 : 0.35)
    }
}

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var selection = Set<UUID>()
    @State private var dropTargeted = false
    @State private var showOptions = false
    @State private var columns = NavigationSplitViewVisibility.detailOnly

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            MediaList(selection: $selection)
                .navigationSplitViewColumnWidth(min: 260, ideal: 320, max: 460)
        } detail: {
            VStack(spacing: 0) {
                if state.media.isEmpty {
                    DropZone(targeted: dropTargeted)
                } else {
                    TimelineArea()
                }
                StatusBar()
            }
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
            .padding(10)
            .frame(minWidth: 620)
            .background(Theme.back)
        }
        .preferredColorScheme(.dark)
        .tint(Theme.blue)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { state.handleDrop($0) }
        .onDeleteCommand { state.remove(selection); selection = [] }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { state.openPanel() } label: { Label("Add Media", systemImage: "plus") }
                    .help("Add clips, recordings or folders (⌘O)")
                    .disabled(state.busy)
                Button { showOptions.toggle() } label: { Label("Options", systemImage: "slider.horizontal.3") }
                    .help("Sync options")
                    .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                        OptionsPanel().padding(16).frame(width: 360).onAppear { state.refreshCacheSize() }
                    }
            }
        }
        .navigationTitle(state.media.isEmpty ? "Clapsync" : state.projectName)
        .sheet(isPresented: $state.showExportSheet) { ExportSheet() }
        .sheet(item: $state.exported) { ExportDoneSheet(file: $0) }
        .alert("Clapsync", isPresented: Binding(get: { state.alertMessage != nil }, set: { if !$0 { state.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(state.alertMessage ?? "") }
    }
}

// MARK: - Empty state

struct DropZone: View {
    @EnvironmentObject var state: AppState
    var targeted: Bool
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform")
                .font(.system(size: 60, weight: .light))
                .foregroundColor(targeted ? Theme.blue : Theme.dim)
            Text("Drop your shoot here").font(.system(size: 20, weight: .bold)).foregroundColor(Theme.text)
            Text("Camera clips, audio recordings or whole card folders")
                .foregroundColor(Theme.dim)
            Button("Choose Files…") { state.openPanel() }.buttonStyle(FilledButton())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(targeted ? Theme.blue : Theme.dim.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                .padding(18)
        )
    }
}

// MARK: - Media list

struct MediaList: View {
    @EnvironmentObject var state: AppState
    @Binding var selection: Set<UUID>
    var body: some View {
        List(selection: $selection) {
            ForEach(Array(state.cameraOrder.enumerated()), id: \.offset) { pair in
                let cam = pair.element
                let items = state.media.filter { $0.camera == cam.name && $0.kind == cam.kind }
                Section {
                    ForEach(items) { MediaRow(m: $0).tag($0.id) }
                } header: {
                    Label("\(cam.name) · \(items.count)", systemImage: cam.kind == .video ? "video" : "waveform")
                }
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: UUID.self) { ids in
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(state.media.filter { ids.contains($0.id) }.map { $0.url })
            }
            Button("Remove") { state.remove(ids); selection.subtract(ids) }.disabled(state.busy)
        }
        .overlay {
            if state.media.isEmpty {
                Text("No media yet").foregroundColor(Theme.dim)
            }
        }
    }
}

struct MediaRow: View {
    @EnvironmentObject var state: AppState
    let m: MediaInfo
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.75))
                if let img = state.thumbnails[m.id] {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: m.kind == .video ? "video" : "waveform")
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .frame(width: 64, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 2) {
                Text(m.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            badge
        }
        .padding(.vertical, 2)
        .help(m.url.path)
    }

    var detail: String {
        var p: [String] = []
        if m.kind == .video {
            p.append(m.fps.map { "\($0.label) fps" } ?? "? fps")
            if m.width > 0 { p.append("\(m.width)×\(m.height)") }
        }
        p.append(m.audioSummary)
        p.append(formatDuration(m.duration))
        return p.joined(separator: " · ")
    }

    @ViewBuilder var badge: some View {
        if let r = state.result {
            if let g = state.groupIndex(of: m.id) {
                Text("\(g)")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(state.color(camera: m.camera, kind: m.kind)))
                    .help("Synced in group \(g)")
            } else if r.unreadable[m.id] != nil {
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red).help(r.unreadable[m.id] ?? "")
            } else {
                Image(systemName: "questionmark.circle").foregroundStyle(.secondary).help("No match found")
            }
        }
    }
}

// MARK: - Timeline

struct TimelineArea: View {
    @EnvironmentObject var state: AppState
    let laneH: CGFloat = 52
    let labelW: CGFloat = 132

    var body: some View {
        let lay = state.timeline()
        GeometryReader { geo in
            let baseW = max(300, geo.size.width - labelW - 54)
            let width = baseW * CGFloat(pow(80.0, state.zoom))
            let pps = lay.length > 0 ? width / CGFloat(lay.length) : 1
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Color.clear.frame(width: labelW, height: 24)
                            ForEach(lay.lanes) { lane in LaneLabel(lane: lane).frame(width: labelW, height: laneH) }
                        }
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topLeading) {
                                    Ruler(length: lay.length).frame(width: width, height: 24)
                                    ForEach(state.result?.groups ?? []) { g in
                                        if let st = lay.groupStarts[g.index] {
                                            Text("\(g.index)")
                                                .font(.system(size: 9, weight: .bold)).foregroundColor(Theme.back)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(Capsule().fill(Theme.text))
                                                .offset(x: CGFloat(st) * pps, y: 11)
                                                .help("Sync group \(g.index): \(g.items.count) clips")
                                        }
                                    }
                                }
                                ForEach(lay.lanes) { lane in
                                    LaneTrack(lane: lane, width: width, height: laneH, pps: pps)
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                if state.matching { ScanLine(width: width).padding(.top, 30) }
                            }
                            .padding(.bottom, 10)
                        }
                    }
                    if let r = state.result {
                        Warnings(result: r)
                        if !r.unreadable.isEmpty || (!state.includeUnsynced && !r.unsynced.isEmpty) {
                            UnsyncedList(ids: r.unsynced, unreadable: r.unreadable)
                        }
                    }
                }
                .padding(18)
            }
        }
    }
}

struct LaneLabel: View {
    let lane: AppState.Lane
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: lane.kind == .video ? "play.fill" : "music.note")
                .font(.system(size: 10)).foregroundColor(Theme.text)
            Text(lane.name).font(.system(size: 12.5, weight: .bold)).foregroundColor(Theme.text)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
        .help("\(lane.name): \(lane.clips.count) clip\(lane.clips.count == 1 ? "" : "s")")
    }
}

struct LaneTrack: View {
    @EnvironmentObject var state: AppState
    let lane: AppState.Lane
    let width: CGFloat
    let height: CGFloat
    let pps: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.035)).frame(width: width, height: height)
            ForEach(Array(lane.clips.enumerated()), id: \.element.id) { pair in
                let c = pair.element
                if let m = state.info(c.id) {
                    ClipBar(m: m, clip: c, item: state.resultItem(c.id), pps: pps, height: height - 6)
                        .offset(x: CGFloat(c.start) * pps, y: 3)
                        // clips glide from their loose position to the synced one, one after another
                        .animation(.spring(response: 0.65, dampingFraction: 0.82).delay(Double(min(pair.offset, 12)) * 0.07), value: c)
                }
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}

/// Soft blue sweep while waveforms are being compared.
struct ScanLine: View {
    let width: CGFloat
    var body: some View {
        TimelineView(.animation) { tl in
            let phase = tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.4) / 2.4
            LinearGradient(colors: [Theme.blue.opacity(0), Theme.blue.opacity(0.28)], startPoint: .leading, endPoint: .trailing)
                .frame(width: 90)
                .offset(x: CGFloat(phase) * width - 90)
        }
        .frame(width: width, alignment: .leading)
        .clipped()
        .allowsHitTesting(false)
    }
}

struct Warnings: View {
    let result: SyncResult
    var body: some View {
        let all = result.groups.flatMap { g in g.warnings.map { "Group \(g.index): \($0)" } }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(all, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .frame(maxWidth: 900, alignment: .leading)
            }
            if !result.rejected.isEmpty {
                DisclosureGroup("\(result.rejected.count) sound match\(result.rejected.count == 1 ? "" : "es") ignored (they would overlap a camera with itself, or don't fit the recording times)") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(result.rejected.prefix(200).enumerated()), id: \.offset) { pair in
                            Text(pair.element).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: 900, alignment: .leading)
                }
                .font(.caption)
            }
        }
    }
}

extension AppState {
    func resultItem(_ id: UUID) -> SyncResult.Item? {
        for g in result?.groups ?? [] { if let it = g.items.first(where: { $0.id == id }) { return it } }
        return nil
    }
}

struct Ruler: View {
    let length: Double
    var body: some View {
        Canvas { ctx, size in
            guard length > 0 else { return }
            let pps = size.width / length
            let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
            let step = steps.first { $0 * pps >= 70 } ?? 7200
            var t = 0.0
            while t <= length {
                let x = t * pps
                ctx.stroke(Path { p in p.move(to: CGPoint(x: x, y: size.height - 6)); p.addLine(to: CGPoint(x: x, y: size.height)) },
                           with: .color(.secondary.opacity(0.6)), lineWidth: 1)
                ctx.draw(Text(timeLabel(t)).font(.system(size: 9.5).monospacedDigit()).foregroundColor(.secondary),
                         at: CGPoint(x: x + 2, y: 0), anchor: .topLeading)
                t += step
            }
        }
    }
    func timeLabel(_ t: Double) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct ClipBar: View {
    @EnvironmentObject var state: AppState
    let m: MediaInfo
    let clip: AppState.LaneClip
    let item: SyncResult.Item?
    let pps: CGFloat
    let height: CGFloat

    var body: some View {
        let w = max(4, CGFloat(m.duration) * pps)
        let synced = clip.group != nil
        let tint = synced ? state.color(camera: m.camera, kind: m.kind) : Theme.loose
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.20))
            Waveform(env: state.envelopes[m.id] ?? []).fill(tint.opacity(0.75)).padding(.vertical, 4).padding(.horizontal, 2)
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(tint.opacity(0.95), style: StrokeStyle(lineWidth: 1.5, dash: synced ? [] : [5, 4]))
            if w > 70 {
                HStack(spacing: 4) {
                    Text(m.name).font(.system(size: 10.5, weight: .bold)).foregroundColor(Theme.text)
                        .lineLimit(1).truncationMode(.middle)
                    if let d = item?.driftMs, abs(d) / 2 > 1000 / state.effectiveFPS.value {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(Theme.orange).font(.system(size: 9))
                    }
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.back.opacity(0.78)))
                .padding(4)
            }
        }
        .frame(width: w, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .help(tooltip)
    }

    var tooltip: String {
        var s = "\(m.name)  (\(m.camera))"
        if let g = clip.group, let it = item {
            s += "\nSync group \(g), \(String(format: "%.3f", it.start)) s into the group"
            if let a = it.agreement, let n = it.windows, let to = it.matchedTo {
                s += "\nMatched to \(to): \(Int((a * 100).rounded()))% of \(n) checks agree"
            }
            if let d = it.driftMs { s += String(format: "\nClock drift %+.0f ms over the overlap", d) }
        } else if state.result != nil {
            s += "\nNot synced (no reliable audio match)"
        }
        s += "\nTimeline \(Ruler(length: 0).timeLabel(clip.start)) · \(formatDuration(m.duration)) long"
        return s
    }
}

/// Mirrored bars, one every 3 points.
struct Waveform: Shape {
    let env: [Float]
    func path(in r: CGRect) -> Path {
        var p = Path()
        let n = env.count
        guard n > 1, r.width > 2 else { return p }
        let cols = max(2, min(n, Int(r.width / 3)))
        let step = r.width / CGFloat(cols)
        for c in 0..<cols {
            let a = c * n / cols, b = min(n, max(a + 1, (c + 1) * n / cols))
            var v: Float = 0
            for k in a..<b { v = max(v, env[k]) }
            let h = max(1, CGFloat(v) * r.height)
            p.addRect(CGRect(x: r.minX + CGFloat(c) * step, y: r.midY - h / 2, width: max(1, step * 0.68), height: h))
        }
        return p
    }
}

struct UnsyncedList: View {
    @EnvironmentObject var state: AppState
    let ids: [UUID]
    let unreadable: [UUID: String]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(Color.secondary).frame(width: 10, height: 10)
                Text("Not synced").font(.headline)
                Text("\(ids.count) clip\(ids.count == 1 ? "" : "s")").foregroundStyle(.secondary).font(.subheadline)
            }
            Text("No reliable audio match. They sit at the end of their camera's track.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(ids, id: \.self) { id in
                if let m = state.info(id) {
                    HStack(spacing: 6) {
                        Image(systemName: m.kind == .video ? "video" : "waveform").foregroundStyle(.secondary)
                        Text(m.name).font(.system(size: 12))
                        if let why = unreadable[id] { Text("· \(why)").font(.caption).foregroundStyle(.red) }
                    }
                }
            }
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @EnvironmentObject var state: AppState
    private var done: Bool { !state.busy && !(state.result?.groups.isEmpty ?? true) }

    var body: some View {
        HStack(spacing: 12) {
            if state.busy {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(Theme.blue).frame(width: max(8, 180 * CGFloat(min(1, max(0, state.progress)))))
                }
                .frame(width: 180, height: 8)
            } else if done {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(Theme.green)
            }
            Text(state.status)
                .font(.system(size: 12, weight: done ? .bold : .regular))
                .foregroundColor(done ? Theme.green : Theme.dim)
                .lineLimit(1)
            Spacer(minLength: 8)
            if !state.media.isEmpty {
                Image(systemName: "minus.magnifyingglass").foregroundColor(Theme.dim)
                Slider(value: $state.zoom, in: 0...1).frame(width: 110).controlSize(.small)
                Image(systemName: "plus.magnifyingglass").foregroundColor(Theme.dim)
            }
            if state.busy {
                Button("Cancel  ⌘.") { state.cancel() }.buttonStyle(FilledButton(color: Color.white.opacity(0.16)))
            } else {
                Button("Sync  ⌘R") { state.sync() }
                    .buttonStyle(FilledButton(color: done ? Color.white.opacity(0.16) : Theme.blue))
                    .disabled(state.media.count < 2)
                if done {
                    Button("Export XML  ⌘E") { state.showExportSheet = true }.buttonStyle(FilledButton())
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
        .padding(10)
    }
}

// MARK: - Options

struct OptionsPanel: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Sync Options").font(.headline)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Match strictness")
                    Spacer()
                    Text("\(Int(state.strictness * 100))%").monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $state.strictness, in: 0.35...0.8, step: 0.05)
                Text("How much of the shared sound has to line up. Real matches are usually above 90%, wrong ones below 30%. Lower it only for very noisy clips. Default 50%.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle("Keep a sync cache next to the media", isOn: $state.useCache)
            Text("Saves each clip's analysis in a ClapsyncTemp folder beside it, so syncing again (or after adding clips) skips files that were already read and pairs already compared. About 28 MB per hour of media.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Cache for this shoot: \(ByteCountFormatter.string(fromByteCount: state.cacheBytes, countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Delete Cache") { state.clearCache() }.controlSize(.small).disabled(state.busy || state.cacheBytes == 0)
            }
            Divider()
            Toggle("Measure clock drift", isOn: $state.measureDrift)
            Text("Warns when a camera's clock runs fast or slow by more than a frame over a long take.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if state.result != nil {
                Text("Changing options takes effect the next time you press Sync.").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Export

struct ExportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Premiere Pro XML").font(.title3.weight(.semibold))

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Frame rates in your clips").font(.subheadline.weight(.semibold))
                    if state.detectedRates.isEmpty {
                        Text("No video clips (audio only).").foregroundStyle(.secondary)
                    }
                    ForEach(state.detectedRates, id: \.0) { pair in
                        Text("\(pair.1) clip\(pair.1 == 1 ? "" : "s") at \(pair.0.longLabel)").font(.system(size: 12.5))
                    }
                    if state.detectedRates.count > 1 {
                        Label("Mixed frame rates. Clips at other rates are placed correctly in time but not conformed.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Divider()
                    Picker("Sequence frame rate", selection: Binding(
                        get: { state.sequenceFPS?.label ?? "auto" },
                        set: { v in state.sequenceFPS = v == "auto" ? nil : Rational.standard.first { $0.label == v } })) {
                        Text("Match clips (\(state.autoFPS.label))").tag("auto")
                        Divider()
                        ForEach(Rational.standard, id: \.self) { r in Text(r.longLabel).tag(r.label) }
                    }
                    Text(state.effectiveFPS.isNTSC
                         ? "Written as timebase \(state.effectiveFPS.timebase), NTSC on (\(state.effectiveFPS.label) fps)."
                         : "Written as timebase \(state.effectiveFPS.timebase), NTSC off (exactly \(state.effectiveFPS.label) fps).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Layout", selection: $state.oneTimeline) {
                        Text("One timeline, one track per camera").tag(true)
                        Text("A separate sequence for each sync group").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    Divider()
                    Picker("Stereo audio", selection: $state.stereoStyle) {
                        Text("Premiere native (recommended)").tag(StereoStyle.premiereNative)
                        Text("Single track (older method)").tag(StereoStyle.singleTrack)
                    }
                    Text("Both give one stereo clip per camera clip in Premiere. Premiere native writes stereo the way Premiere's own XML does; try the older method only if audio doesn't come in.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Toggle("Split 2-channel recorder files into two mono tracks", isOn: $state.splitRecorderChannels)
                    Text("Use this when your recorder puts boom and lav on separate channels. Camera audio is never split: a single stereo stream stays one stereo clip linked to its video.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Toggle("Disable camera audio in the sequence", isOn: $state.disableCameraAudio)
                    Toggle("Include clips with no match (at the end, on their camera's track)", isOn: $state.includeUnsynced)
                    Text("No audio crossfades or transitions are written.").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export…") {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { state.chooseExportLocation() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
    }
}

struct ExportDoneSheet: View {
    @Environment(\.dismiss) var dismiss
    let file: ExportedFile
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 28)).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("XML exported").font(.title3.weight(.semibold))
                    Text("\(file.sequences) sequence\(file.sequences == 1 ? "" : "s") at \(file.fps.longLabel)")
                        .foregroundStyle(.secondary)
                }
            }
            Text(file.url.path)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
            Text("In Premiere Pro: File › Import…, choose this XML.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                Button(copied ? "Copied" : "Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(file.url.path, forType: .string)
                    copied = true
                }
                if let app = AppState.premiereApp() {
                    Button("Open in Premiere Pro") {
                        NSWorkspace.shared.open([file.url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
    }
}
