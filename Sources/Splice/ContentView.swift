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
        HStack(spacing: 14) {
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

            if model.shuttleRate != 0, abs(model.shuttleRate) != 1 {
                Text("\(model.shuttleRate < 0 ? "◀" : "▶") \(Int(abs(model.shuttleRate)))×")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.orange)
            }

            Divider().frame(height: 16)

            Text("\(timeString(model.playheadEdit)) / \(timeString(model.editDuration))")
                .font(.body.monospacedDigit())

            Spacer()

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
        ("⌘E", "Export"),
        ("Drag segment edge", "Fine trim"),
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
