import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var selection = Set<UUID>()
    @State private var dropTargeted = false
    @State private var showOptions = false

    var body: some View {
        NavigationSplitView {
            MediaList(selection: $selection)
                .navigationSplitViewColumnWidth(min: 290, ideal: 340, max: 480)
        } detail: {
            VStack(spacing: 0) {
                if state.media.isEmpty {
                    DropZone(targeted: dropTargeted)
                } else if let r = state.result {
                    TimelineArea(result: r)
                } else {
                    ReadyView()
                }
                Divider()
                StatusBar()
            }
            .frame(minWidth: 560)
        }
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
                Button { state.sync() } label: { Label("Sync", systemImage: "waveform.path") }
                    .help("Sync by audio waveform (⌘R)")
                    .disabled(state.busy || state.media.count < 2)
                Button { state.showExportSheet = true } label: { Label("Export XML", systemImage: "square.and.arrow.up") }
                    .help("Export a Premiere Pro XML (⌘E)")
                    .disabled(state.busy || (state.result?.groups.isEmpty ?? true))
            }
        }
        .navigationTitle("Clapsync")
        .navigationSubtitle(state.media.isEmpty ? "" : state.projectName)
        .sheet(isPresented: $state.showExportSheet) { ExportSheet() }
        .sheet(item: $state.exported) { ExportDoneSheet(file: $0) }
        .alert("Clapsync", isPresented: Binding(get: { state.alertMessage != nil }, set: { if !$0 { state.alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(state.alertMessage ?? "") }
    }
}

// MARK: - Empty / ready states

struct DropZone: View {
    @EnvironmentObject var state: AppState
    var targeted: Bool
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 64, weight: .light))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
            Text("Drop your shoot here").font(.title2.weight(.semibold))
            Text("Camera clips, audio recorder files, or whole card folders.\nClapsync lines them up by their sound and builds a Premiere Pro XML.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Choose Files…") { state.openPanel() }
                .controlSize(.large)
                .keyboardShortcut("o")
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.35))
                .padding(24)
        )
    }
}

struct ReadyView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.path").font(.system(size: 54, weight: .light)).foregroundStyle(.secondary)
            Text(state.busy ? "Working…" : "Ready to sync").font(.title2.weight(.semibold))
            if !state.busy {
                Text("\(state.media.count) files loaded. Frame rate: \(state.rateSummary)")
                    .foregroundStyle(.secondary)
                Button { state.sync() } label: { Label("Sync Now", systemImage: "waveform.path") }
                    .controlSize(.large)
                    .keyboardShortcut("r")
                    .disabled(state.media.count < 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension AppState {
    var rateSummary: String {
        let r = detectedRates
        if r.isEmpty { return "no video" }
        return r.map { "\($0.1)× \($0.0.longLabel)" }.joined(separator: ", ")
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
                Text("No media yet").foregroundStyle(.tertiary)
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
                    .background(Circle().fill(groupPalette[(g - 1) % groupPalette.count]))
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
    let result: SyncResult
    let laneH: CGFloat = 34
    let labelW: CGFloat = 170

    var body: some View {
        let lay = state.timeline()
        GeometryReader { geo in
            let baseW = max(300, geo.size.width - labelW - 30)
            let width = baseW * CGFloat(pow(300.0, state.zoom))
            let pps = lay.length > 0 ? width / CGFloat(lay.length) : 1
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 0) {
                        // track names
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear.frame(height: 22)
                            ForEach(lay.lanes) { lane in
                                HStack(spacing: 6) {
                                    Image(systemName: lane.kind == .video ? "video.fill" : "waveform")
                                        .foregroundStyle(.secondary).font(.system(size: 11))
                                    Text(lane.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text("\(lane.clips.count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .frame(width: labelW, height: laneH)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
                            }
                        }
                        // tracks
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 4) {
                                ZStack(alignment: .topLeading) {
                                    Ruler(length: lay.length).frame(width: width, height: 22)
                                    ForEach(result.groups) { g in
                                        if let st = lay.groupStarts[g.index] {
                                            Text("\(g.index)")
                                                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                                .padding(.horizontal, 4).padding(.vertical, 1)
                                                .background(Capsule().fill(groupPalette[(g.index - 1) % groupPalette.count]))
                                                .offset(x: CGFloat(st) * pps, y: 9)
                                                .help("Sync group \(g.index): \(g.items.count) clips")
                                        }
                                    }
                                }
                                ForEach(lay.lanes) { lane in
                                    ZStack(alignment: .topLeading) {
                                        Rectangle().fill(Color.secondary.opacity(0.06)).frame(width: width, height: laneH)
                                        ForEach(lane.clips) { c in
                                            if let m = state.info(c.id) {
                                                ClipBar(m: m, clip: c, item: state.resultItem(c.id), pps: pps)
                                                    .offset(x: CGFloat(c.start) * pps, y: 2)
                                            }
                                        }
                                    }
                                    .frame(width: width, height: laneH, alignment: .topLeading)
                                }
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, 20)
                        }
                    }
                    Warnings(result: result)
                    if !result.unreadable.isEmpty || (!state.includeUnsynced && !result.unsynced.isEmpty) {
                        UnsyncedList(ids: result.unsynced, unreadable: result.unreadable)
                    }
                }
                .padding(16)
            }
        }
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
                DisclosureGroup("\(result.rejected.count) sound match\(result.rejected.count == 1 ? "" : "es") ignored because they were impossible (camera overlapping itself, or recording times that don't fit)") {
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

    var body: some View {
        let w = max(4, CGFloat(m.duration) * pps)
        let tint: Color = clip.group.map { groupPalette[($0 - 1) % groupPalette.count] } ?? .gray
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4).fill(tint.opacity(clip.group == nil ? 0.10 : 0.22))
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(tint.opacity(0.85), style: StrokeStyle(lineWidth: 1, dash: clip.group == nil ? [4, 3] : []))
            Waveform(env: state.envelopes[m.id] ?? []).fill(tint.opacity(0.6)).padding(.vertical, 3)
            if w > 60 {
                HStack(spacing: 4) {
                    Text(m.name).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                    if let d = item?.driftMs, abs(d) > 1000 / state.effectiveFPS.value {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 9))
                    }
                }
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 3))
                .padding(.leading, 3)
            }
        }
        .frame(width: w, height: 30)
        .help(tooltip)
    }

    var tooltip: String {
        var s = "\(m.name)  (\(m.camera))"
        if let g = clip.group, let it = item {
            s += "\nSync group \(g), \(String(format: "%.3f", it.start)) s into the group"
            if let c = it.confidence, let to = it.matchedTo { s += "\nMatched to \(to), confidence \(Int(c))" }
            if let d = it.driftMs { s += String(format: "\nClock drift %+.0f ms over the overlap", d) }
        } else {
            s += "\nNot synced (no reliable audio match)"
        }
        s += "\nTimeline \(Ruler(length: 0).timeLabel(clip.start)) · \(formatDuration(m.duration)) long"
        return s
    }
}

struct Waveform: Shape {
    let env: [Float]
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard env.count > 1 else { return p }
        let mid = r.midY, h = r.height / 2
        let n = env.count
        let cols = max(2, min(n, Int(r.width)))
        var top: [CGPoint] = []
        for c in 0..<cols {
            let a = c * n / cols, b = max(a + 1, (c + 1) * n / cols)
            var v: Float = 0
            for k in a..<min(b, n) { v = max(v, env[k]) }
            top.append(CGPoint(x: r.minX + CGFloat(c) / CGFloat(cols - 1) * r.width, y: mid - CGFloat(v) * h))
        }
        p.move(to: CGPoint(x: r.minX, y: mid))
        for pt in top { p.addLine(to: pt) }
        for pt in top.reversed() { p.addLine(to: CGPoint(x: pt.x, y: mid + (mid - pt.y))) }
        p.closeSubpath()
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
            Text("No reliable audio match. They are exported to a separate \"Unsynced\" sequence so nothing is lost.")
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
    var body: some View {
        HStack(spacing: 12) {
            if state.busy {
                ProgressView(value: state.progress).frame(width: 180)
                Text(state.status).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Cancel") { state.cancel() }.controlSize(.small)
            } else {
                Text(state.status).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if state.result != nil {
                    Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                    Slider(value: $state.zoom, in: 0...1).frame(width: 140).controlSize(.small)
                    Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(.bar)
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
                    Text("\(Int(state.threshold))").monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $state.threshold, in: 9...30, step: 1)
                Text("Lower finds matches in noisy or very short clips but risks wrong matches. Unrelated audio scores about 7–9; real matches usually 20+. Default 14.")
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
            Text("In Premiere Pro: File › Import…, choose this XML. Each sync group becomes its own sequence.")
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
