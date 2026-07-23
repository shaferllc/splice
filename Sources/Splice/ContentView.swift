import AVKit
import SwiftUI

// MARK: - AVPlayerView wrapper

struct PlayerContainerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .none
        v.showsFullScreenToggleButton = false
        v.videoGravity = .resizeAspect
        v.player = player
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    var body: some View {
        Group {
            if model.doc != nil {
                EditorView()
            } else {
                WelcomeView()
            }
        }
        .sheet(isPresented: $model.showSilenceSheet) {
            SilenceSheet()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.installKeyMonitor() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url: url)
            return true
        }
        .alert("Splice", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $model.showExportSheet) {
            ExportSheet()
        }
        .navigationTitle(model.doc.map { $0.url.lastPathComponent } ?? "Splice")
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "scissors")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)
            Text("Splice")
                .font(.largeTitle.weight(.semibold))
            Text("Open a clip, chop it, ship it.")
                .foregroundStyle(.secondary)
            Button("Open File…") { model.presentOpenPanel() }
                .controlSize(.large)
                .padding(.top, 6)
            Text("…or drop a video or audio file anywhere in this window")
                .font(.callout)
                .foregroundStyle(.tertiary)
            if model.isLoading {
                ProgressView().padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Editor

struct EditorView: View {
    @EnvironmentObject var model: AppModel

    private var stripHeight: CGFloat {
        guard let doc = model.doc else { return 60 }
        if doc.hasVideo && doc.hasAudio { return 84 }
        if doc.hasVideo { return 56 }
        return 64
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let doc = model.doc {
                    if doc.hasVideo {
                        PlayerContainerView(player: model.player)
                    } else {
                        BigWaveformView()
                    }
                }
                if model.isLoading {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)

            TransportBar()

            TimelineStrip()
                .frame(height: stripHeight)
                .background(StripStyle.background)
        }
    }
}

// MARK: - Transport

struct TransportBar: View {
    @EnvironmentObject var model: AppModel
    @State private var showHelp = false

    var body: some View {
        HStack(spacing: 12) {
            Button { model.step(by: -model.frameStep) } label: {
                Image(systemName: "backward.frame.fill")
            }
            .help("Step back (←, ⇧← for 1s)")

            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 22)
            }
            .help("Play / Pause (Space)")

            Button { model.step(by: model.frameStep) } label: {
                Image(systemName: "forward.frame.fill")
            }
            .help("Step forward (→, ⇧→ for 1s)")

            Button { model.toggleLoop() } label: {
                Image(systemName: "repeat")
                    .foregroundStyle(model.loopPlayback ? Color.accentColor : Color.secondary)
            }
            .help(model.loopPlayback
                  ? "Looping the selection (⌘L to stop)"
                  : "Loop playback of the in/out selection (⌘L)")

            Menu {
                ForEach(AppModel.speedOptions, id: \.self) { s in
                    Button {
                        model.setSpeed(s)
                    } label: {
                        Text(AppModel.speedLabel(s) + (s == model.playbackSpeed ? "  ✓" : ""))
                    }
                }
            } label: {
                Text(AppModel.speedLabel(model.playbackSpeed))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(model.playbackSpeed == 1 ? Color.secondary : Color.accentColor)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Preview speed — exports always run at 1×")

            if model.shuttleRate != 0, abs(Double(model.shuttleRate) - model.playbackSpeed) > 0.001 {
                Text("\(model.shuttleRate < 0 ? "◀" : "▶") \(Int(abs(model.shuttleRate)))×")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.orange)
            }

            Divider().frame(height: 16)

            Text("\(timeString(model.playheadEdit)) / \(timeString(model.editDuration))")
                .font(.body.monospacedDigit())

            Spacer(minLength: 8)

            if let toast = model.toast {
                Text(toast)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }

            if let i = model.markIn {
                Text("IN \(timeString(i))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(StripStyle.selection)
            }
            if let o = model.markOut {
                Text("OUT \(timeString(o))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(StripStyle.selection)
            }

            Text("\(model.segments.count) segment\(model.segments.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider().frame(height: 16)

            if model.doc?.hasVideo == true {
                Button { model.saveFrame() } label: {
                    Image(systemName: "camera")
                }
                .help("Save the frame at the playhead as a PNG (⇧⌘S)")
            }

            ZoomControls()

            Button { showHelp.toggle() } label: {
                Image(systemName: "questionmark.circle")
            }
            .help("Keyboard shortcuts")
            .popover(isPresented: $showHelp, arrowEdge: .bottom) {
                ShortcutHelp()
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .animation(.easeInOut(duration: 0.15), value: model.toast)
    }
}

struct ZoomControls: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            Button { model.zoomOut() } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .disabled(!model.isZoomed)
            .help("Zoom out (⌘−)")

            Button { model.zoomToFit() } label: {
                Text(model.isZoomed ? String(format: "%.0f×", model.zoom) : "Fit")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 26)
            }
            .disabled(!model.isZoomed)
            .help("Zoom to fit the whole clip (⌘0)")

            Button { model.zoomIn() } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .disabled(model.zoom >= model.maxZoom - 0.001)
            .help("Zoom in (⌘+, or ⌘-scroll over the timeline)")
        }
    }
}

struct ShortcutHelp: View {
    private let rows: [(String, String)] = [
        ("Space", "Play / Pause"),
        ("← →", "Step one frame (audio: 0.05s)"),
        ("⇧← ⇧→", "Step one second"),
        ("J / K / L", "Shuttle back / pause / forward"),
        ("I / O", "Set in / out point"),
        ("⌘T", "Trim to selection"),
        ("⌫", "Cut selection out, or delete selected segment"),
        ("S", "Split segment at playhead"),
        ("Esc", "Clear selection and marks"),
        ("⌘Z / ⇧⌘Z", "Undo / Redo"),
        ("⌘L", "Loop the in/out selection"),
        ("⌘K", "Remove silence…"),
        ("⇧⌘S / ⇧⌘C", "Save / copy frame at playhead"),
        ("⌘+ / ⌘− / ⌘0", "Zoom in / out / fit"),
        ("⌘9", "Zoom to selection"),
        ("⌘E", "Export"),
        ("Drag segment edge", "Fine trim"),
        ("⌘-scroll", "Zoom timeline; scroll to pan"),
    ]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(rows, id: \.0) { row in
                GridRow {
                    Text(row.0).font(.callout.monospaced()).bold()
                    Text(row.1).font(.callout)
                }
            }
        }
        .padding(16)
    }
}

// MARK: - Remove silence sheet

struct SilenceSheet: View {
    @EnvironmentObject var model: AppModel

    private var stats: (count: Int, duration: Double) { model.silenceRemovalStats }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Remove Silence").font(.title3.bold())
            Text("Quiet stretches get cut out and the gaps closed. The spans marked in red on the timeline are what goes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            slider("Quieter than",
                   value: $model.silenceThresholdDB,
                   range: -70 ... -15,
                   step: 1,
                   readout: "\(Int(model.silenceThresholdDB)) dB")

            slider("Lasting at least",
                   value: $model.silenceMinLength,
                   range: 0.1...5,
                   step: 0.1,
                   readout: String(format: "%.1f s", model.silenceMinLength))

            slider("Leave a breath of",
                   value: $model.silencePadding,
                   range: 0...0.5,
                   step: 0.01,
                   readout: String(format: "%.2f s", model.silencePadding))

            Group {
                if stats.count == 0 {
                    Label("Nothing that quiet, that long. Try a higher threshold.", systemImage: "waveform")
                        .foregroundStyle(.secondary)
                } else {
                    Label("\(stats.count) silent span\(stats.count == 1 ? "" : "s") · removes \(timeString(stats.duration)) of \(timeString(model.editDuration))",
                          systemImage: "scissors")
                }
            }
            .font(.callout)

            HStack {
                Spacer()
                Button("Cancel") { model.cancelSilenceRemoval() }
                    .keyboardShortcut(.cancelAction)
                Button("Remove") { model.applySilenceRemoval() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(stats.count == 0)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onChange(of: model.silenceThresholdDB) { _, _ in model.detectSilence() }
        .onChange(of: model.silenceMinLength) { _, _ in model.detectSilence() }
        .onChange(of: model.silencePadding) { _, _ in model.detectSilence() }
    }

    private func slider(_ title: String, value: Binding<Double>,
                        range: ClosedRange<Double>, step: Double, readout: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(readout).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}

// MARK: - Export sheet

struct ExportSheet: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.exportState {
            case .running:
                running
            case .done(let url):
                done(url)
            case .failed(let message):
                failed(message)
            case .idle:
                options
            }
        }
        .padding(20)
        .frame(width: 400)
        .interactiveDismissDisabled(model.exportState == .running)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export").font(.title3.bold())

            Picker("Format", selection: $model.exportFormat) {
                ForEach(model.availableFormats) { f in
                    Text(f.label).tag(f)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if let doc = model.doc, doc.hasVideo, doc.hasAudio, model.exportFormat != .audioOnly {
                Toggle("Mute audio (export video only)", isOn: $model.exportMuteAudio)
            }

            Text("\(timeString(model.editDuration)) · \(model.segments.count) segment\(model.segments.count == 1 ? "" : "s")")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel") { model.showExportSheet = false }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") { model.startExport() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Exporting…").font(.title3.bold())
            ProgressView(value: model.exportProgress)
            HStack {
                Text("\(Int(model.exportProgress * 100))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel Export") { model.cancelExport() }
            }
        }
    }

    private func done(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Export complete", systemImage: "checkmark.circle.fill")
                .font(.title3.bold())
                .foregroundStyle(.green)
            Text(url.lastPathComponent)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack {
                Spacer()
                Button("Reveal in Finder") { model.revealInFinder(url) }
                Button("Done") {
                    model.showExportSheet = false
                    model.exportState = .idle
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Export failed", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.bold())
                .foregroundStyle(.orange)
            Text(message).font(.callout)
            HStack {
                Spacer()
                Button("Close") {
                    model.showExportSheet = false
                    model.exportState = .idle
                }
                Button("Try Again") { model.exportState = .idle }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
