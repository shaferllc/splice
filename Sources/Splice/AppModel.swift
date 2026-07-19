import AVFoundation
import AppKit
import SwiftUI

// MARK: - Core types

/// One kept span of the source file, in source-time seconds.
struct Segment: Identifiable, Equatable, Sendable {
    let id: UUID
    var start: Double
    var end: Double

    init(id: UUID = UUID(), start: Double, end: Double) {
        self.id = id
        self.start = start
        self.end = end
    }

    var duration: Double { max(0, end - start) }
}

struct TrimPreview: Equatable {
    var index: Int
    var leadingEdge: Bool
    var delta: Double // seconds, in source time
}

struct EditSnapshot {
    var segments: [Segment]
    var markIn: Double?
    var markOut: Double?
}

struct SpliceError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Everything we know about the open file. The file IS the session.
struct LoadedClip {
    let url: URL
    let asset: AVURLAsset
    let duration: Double
    let videoTrack: AVAssetTrack?
    let audioTrack: AVAssetTrack?
    let videoRange: CMTimeRange?
    let audioRange: CMTimeRange?
    let frameRate: Double
    let naturalSize: CGSize
    let preferredTransform: CGAffineTransform

    var hasVideo: Bool { videoTrack != nil }
    var hasAudio: Bool { audioTrack != nil }

    /// Natural size with rotation applied (portrait videos etc.).
    var displaySize: CGSize {
        let r = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let w = abs(r.width), h = abs(r.height)
        return (w > 1 && h > 1) ? CGSize(width: w, height: h) : CGSize(width: 16, height: 9)
    }
}

enum ExportState: Equatable {
    case idle
    case running
    case done(URL)
    case failed(String)
}

enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case sameAsSource
    case h1080
    case h720
    case audioOnly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sameAsSource: return "Same as source (no re-encode when possible)"
        case .h1080: return "H.264 1080p (.mp4)"
        case .h720: return "H.264 720p (.mp4)"
        case .audioOnly: return "Audio only (.m4a)"
        }
    }
}

// MARK: - App model

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    static let minSegmentLength = 0.05

    // Document
    @Published private(set) var doc: LoadedClip?
    @Published var isLoading = false
    @Published var errorMessage: String?

    // Edit state
    @Published var segments: [Segment] = []
    @Published var selectedSegmentID: UUID?
    @Published var markIn: Double?
    @Published var markOut: Double?
    @Published var trimPreview: TrimPreview?
    @Published private(set) var undoStack: [EditSnapshot] = []
    @Published private(set) var redoStack: [EditSnapshot] = []

    // Playback
    let player = AVPlayer()
    @Published var playheadEdit: Double = 0
    @Published var isPlaying = false
    @Published var shuttleRate: Float = 0
    var isScrubbing = false

    // Media strips
    @Published var thumbnails: [CGImage?] = []
    @Published var waveform: WaveformData?
    @Published var mediaRevision = 0

    // Export
    @Published var showExportSheet = false
    @Published var exportState: ExportState = .idle
    @Published var exportProgress: Double = 0
    @Published var exportFormat: ExportFormat = .sameAsSource
    @Published var exportMuteAudio = false
    var exportSession: AVAssetExportSession?
    var progressTask: Task<Void, Never>?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var keyMonitor: Any?
    private var thumbTask: Task<Void, Never>?
    private var waveTask: Task<Void, Never>?

    private init() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.doc != nil else { return }
                if !self.isScrubbing {
                    self.playheadEdit = time.seconds.isFinite ? max(0, time.seconds) : 0
                }
                // Keep UI state honest if playback stopped on its own.
                if self.player.rate == 0, self.isPlaying {
                    self.isPlaying = false
                    self.shuttleRate = 0
                }
            }
        }
    }

    // MARK: Derived

    var editDuration: Double { segments.reduce(0) { $0 + $1.duration } }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Segments with any in-flight edge-trim preview applied (for display).
    var displaySegments: [Segment] {
        guard let p = trimPreview else { return segments }
        return segmentsApplying(p)
    }

    /// The active in/out selection in edit time, if meaningful.
    var selectionRange: (lo: Double, hi: Double)? {
        guard markIn != nil || markOut != nil else { return nil }
        let lo = markIn ?? 0
        let hi = markOut ?? editDuration
        guard hi - lo > 0.01 else { return nil }
        return (lo, hi)
    }

    func segmentIndex(atEdit t: Double) -> (index: Int, offset: Double)? {
        var e0 = 0.0
        for (i, seg) in segments.enumerated() {
            let e1 = e0 + seg.duration
            if t >= e0 && t < e1 { return (i, t - e0) }
            e0 = e1
        }
        if let last = segments.indices.last, abs(t - e0) < 0.001 {
            return (last, segments[last].duration)
        }
        return nil
    }

    func editStart(ofSegmentIndex idx: Int) -> Double {
        segments.prefix(idx).reduce(0) { $0 + $1.duration }
    }

    func editToSource(_ t: Double) -> Double {
        guard let (i, off) = segmentIndex(atEdit: t) else { return 0 }
        return segments[i].start + off
    }

    // MARK: Opening files

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a video or audio clip to splice"
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url)
        }
    }

    func open(url: URL) {
        if exportState == .running {
            errorMessage = "An export is in progress. Cancel it or let it finish before opening another file."
            return
        }
        Task { await load(url: url) }
    }

    private func load(url: URL) async {
        isLoading = true
        defer { isLoading = false }
        pause()

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let (isPlayable, hasProtected, duration) = try await asset.load(.isPlayable, .hasProtectedContent, .duration)
            if hasProtected {
                throw SpliceError("\"\(url.lastPathComponent)\" is copy-protected (DRM) and can't be edited.")
            }
            if !isPlayable {
                throw SpliceError("\"\(url.lastPathComponent)\" isn't in a format Splice can play.")
            }
            let vTrack = try await asset.loadTracks(withMediaType: .video).first
            let aTrack = try await asset.loadTracks(withMediaType: .audio).first
            guard vTrack != nil || aTrack != nil else {
                throw SpliceError("No playable video or audio tracks were found in \"\(url.lastPathComponent)\".")
            }

            var fps = 0.0
            var size = CGSize(width: 16, height: 9)
            var transform = CGAffineTransform.identity
            var vRange: CMTimeRange?
            var aRange: CMTimeRange?
            if let vTrack {
                let (nfr, ns, pt, tr) = try await vTrack.load(.nominalFrameRate, .naturalSize, .preferredTransform, .timeRange)
                fps = Double(nfr)
                size = ns
                transform = pt
                vRange = tr
            }
            if let aTrack {
                aRange = try await aTrack.load(.timeRange)
            }

            let secs = duration.seconds
            guard secs.isFinite, secs > 0.01 else {
                throw SpliceError("Couldn't determine the duration of \"\(url.lastPathComponent)\".")
            }

            thumbTask?.cancel()
            waveTask?.cancel()

            doc = LoadedClip(url: url, asset: asset, duration: secs,
                             videoTrack: vTrack, audioTrack: aTrack,
                             videoRange: vRange, audioRange: aRange,
                             frameRate: fps, naturalSize: size, preferredTransform: transform)
            segments = [Segment(start: 0, end: secs)]
            undoStack = []
            redoStack = []
            markIn = nil
            markOut = nil
            selectedSegmentID = nil
            trimPreview = nil
            playheadEdit = 0
            thumbnails = []
            waveform = nil
            mediaRevision += 1
            exportState = .idle

            rebuildPlayerItem(seekTo: 0)
            startThumbnailLoad()
            startWaveformLoad()
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch let e as SpliceError {
            errorMessage = e.message
        } catch {
            errorMessage = "Couldn't open \"\(url.lastPathComponent)\": \(error.localizedDescription)"
        }
    }

    // MARK: Composition / playback of the EDIT

    /// Build a composition of only the kept segments. Playback and export both use this,
    /// so what you preview is exactly what ships.
    func makeComposition(includeAudio: Bool) -> AVComposition? {
        guard let doc, !segments.isEmpty else { return nil }
        let comp = AVMutableComposition()
        var vDst: AVMutableCompositionTrack?
        var aDst: AVMutableCompositionTrack?
        if doc.videoTrack != nil {
            vDst = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            vDst?.preferredTransform = doc.preferredTransform
        }
        if includeAudio, doc.audioTrack != nil {
            aDst = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        var cursor = CMTime.zero
        for seg in segments {
            let range = CMTimeRange(start: CMTime(seconds: seg.start, preferredTimescale: 600),
                                    end: CMTime(seconds: seg.end, preferredTimescale: 600))
            if let vt = doc.videoTrack, let vDst, let vRange = doc.videoRange {
                let r = range.intersection(vRange)
                if r.duration > .zero {
                    try? vDst.insertTimeRange(r, of: vt, at: cursor)
                }
            }
            if let at = doc.audioTrack, let aDst, let aRange = doc.audioRange {
                let r = range.intersection(aRange)
                if r.duration > .zero {
                    try? aDst.insertTimeRange(r, of: at, at: cursor)
                }
            }
            cursor = cursor + range.duration
        }
        return comp
    }

    func rebuildPlayerItem(seekTo editTime: Double?) {
        guard doc != nil, let comp = makeComposition(includeAudio: true) else { return }
        let item = AVPlayerItem(asset: comp)
        player.replaceCurrentItem(with: item)
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPlaying = false
                self.shuttleRate = 0
                self.playheadEdit = self.editDuration
            }
        }
        if let t = editTime {
            seek(toEdit: t)
        }
    }

    func seek(toEdit t: Double) {
        let clamped = min(max(0, t), editDuration)
        playheadEdit = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePlay() {
        guard doc != nil else { return }
        if player.rate != 0 {
            pause()
        } else {
            if playheadEdit >= editDuration - 0.01 {
                seek(toEdit: 0)
            }
            player.rate = 1
            isPlaying = true
            shuttleRate = 1
        }
    }

    func pause() {
        player.pause()
        isPlaying = false
        shuttleRate = 0
    }

    /// J/K/L shuttle. direction < 0 reverses, > 0 goes forward; repeated presses double the rate (max 8x).
    func shuttle(_ direction: Int) {
        guard doc != nil else { return }
        let current = player.rate
        let newRate: Float
        if direction > 0 {
            newRate = current <= 0 ? 1 : min(current * 2, 8)
        } else {
            if playheadEdit <= 0.01 { NSSound.beep(); return }
            newRate = current >= 0 ? -1 : max(current * 2, -8)
        }
        player.rate = newRate
        isPlaying = true
        shuttleRate = newRate
    }

    var frameStep: Double {
        guard let doc else { return 0.05 }
        return (doc.hasVideo && doc.frameRate > 1) ? 1.0 / doc.frameRate : 0.05
    }

    func step(by seconds: Double) {
        guard doc != nil else { return }
        pause()
        seek(toEdit: playheadEdit + seconds)
    }

    func beginScrub() {
        isScrubbing = true
        pause()
    }

    func scrub(toEdit t: Double) {
        seek(toEdit: t)
    }

    func endScrub() {
        isScrubbing = false
    }

    // MARK: Marks

    func setMarkIn() {
        guard doc != nil else { return }
        markIn = playheadEdit
        if let o = markOut, o <= playheadEdit + 0.001 { markOut = nil }
    }

    func setMarkOut() {
        guard doc != nil else { return }
        markOut = playheadEdit
        if let i = markIn, i >= playheadEdit - 0.001 { markIn = nil }
    }

    func clearMarks() {
        markIn = nil
        markOut = nil
    }

    // MARK: Edits (all undoable)

    private var currentSnapshot: EditSnapshot {
        EditSnapshot(segments: segments, markIn: markIn, markOut: markOut)
    }

    private func pushUndo() {
        undoStack.append(currentSnapshot)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
    }

    func undo() {
        guard let snap = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(currentSnapshot)
        restore(snap)
    }

    func redo() {
        guard let snap = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(currentSnapshot)
        restore(snap)
    }

    private func restore(_ s: EditSnapshot) {
        segments = s.segments
        markIn = s.markIn
        markOut = s.markOut
        selectedSegmentID = nil
        trimPreview = nil
        rebuildPlayerItem(seekTo: min(playheadEdit, editDuration))
    }

    /// Map edit-time windows onto the source segments; returns the segments that survive.
    private func segmentsKeeping(_ editRanges: [(Double, Double)]) -> [Segment] {
        var result: [Segment] = []
        for (lo, hi) in editRanges where hi - lo > 0.001 {
            var e0 = 0.0
            for seg in segments {
                let e1 = e0 + seg.duration
                let s = max(lo, e0)
                let e = min(hi, e1)
                if e - s > 0.001 {
                    result.append(Segment(start: seg.start + (s - e0), end: seg.start + (e - e0)))
                }
                e0 = e1
            }
        }
        return result
    }

    /// ⌘T — keep only the in/out range.
    func trimToSelection() {
        guard let (lo, hi) = selectionRange else { NSSound.beep(); return }
        let kept = segmentsKeeping([(lo, hi)])
        guard !kept.isEmpty else { NSSound.beep(); return }
        pushUndo()
        segments = kept
        markIn = nil
        markOut = nil
        selectedSegmentID = nil
        rebuildPlayerItem(seekTo: 0)
    }

    /// ⌫ with marks — remove the in/out range, closing the gap.
    func cutSelection() {
        guard let (lo, hi) = selectionRange else { NSSound.beep(); return }
        let total = editDuration
        let kept = segmentsKeeping([(0, lo), (hi, total)])
        guard !kept.isEmpty else {
            errorMessage = "That cut would remove the entire clip."
            return
        }
        pushUndo()
        segments = kept
        markIn = nil
        markOut = nil
        selectedSegmentID = nil
        rebuildPlayerItem(seekTo: min(lo, editDuration))
    }

    /// S — divide the segment under the playhead.
    func splitAtPlayhead() {
        guard doc != nil, let (idx, offset) = segmentIndex(atEdit: playheadEdit) else { NSSound.beep(); return }
        let seg = segments[idx]
        guard offset > Self.minSegmentLength, seg.duration - offset > Self.minSegmentLength else {
            NSSound.beep()
            return
        }
        pushUndo()
        let cut = seg.start + offset
        segments[idx] = Segment(id: seg.id, start: seg.start, end: cut)
        segments.insert(Segment(start: cut, end: seg.end), at: idx + 1)
        rebuildPlayerItem(seekTo: playheadEdit)
    }

    func deleteSelectedSegment() {
        guard let id = selectedSegmentID, let idx = segments.firstIndex(where: { $0.id == id }) else {
            NSSound.beep()
            return
        }
        guard segments.count > 1 else {
            errorMessage = "Can't delete the only remaining segment."
            return
        }
        pushUndo()
        let editStart = editStart(ofSegmentIndex: idx)
        segments.remove(at: idx)
        selectedSegmentID = nil
        rebuildPlayerItem(seekTo: min(editStart, editDuration))
    }

    /// ⌫ — cut the marked range if there is one, otherwise delete the selected segment.
    func deleteKeyAction() {
        if selectionRange != nil {
            cutSelection()
        } else if selectedSegmentID != nil {
            deleteSelectedSegment()
        } else {
            NSSound.beep()
        }
    }

    // MARK: Edge trims

    func segmentsApplying(_ p: TrimPreview) -> [Segment] {
        guard let doc, segments.indices.contains(p.index) else { return segments }
        var segs = segments
        var s = segs[p.index]
        if p.leadingEdge {
            s.start = min(max(0, s.start + p.delta), s.end - Self.minSegmentLength)
        } else {
            s.end = max(min(doc.duration, s.end + p.delta), s.start + Self.minSegmentLength)
        }
        segs[p.index] = s
        return segs
    }

    func commitTrimPreview() {
        guard let p = trimPreview else { return }
        let segs = segmentsApplying(p)
        trimPreview = nil
        guard segs != segments else { return }
        pushUndo()
        segments = segs
        rebuildPlayerItem(seekTo: min(playheadEdit, editDuration))
    }

    // MARK: Strips

    private func startThumbnailLoad() {
        guard let doc, doc.hasVideo else { return }
        let url = doc.url
        let duration = doc.duration
        let count = max(12, min(72, Int(duration.rounded())))
        thumbnails = Array(repeating: nil, count: count)
        thumbTask = Task.detached(priority: .userInitiated) { [weak self] in
            let set = await ThumbnailLoader.load(url: url, duration: duration, count: count, maxHeight: 120)
            await MainActor.run { [weak self] in
                guard let self, self.doc?.url == url else { return }
                self.thumbnails = set.images
                self.mediaRevision += 1
            }
        }
    }

    private func startWaveformLoad() {
        guard let doc, doc.hasAudio else { return }
        let url = doc.url
        waveTask = Task.detached(priority: .userInitiated) { [weak self] in
            let wf = await WaveformLoader.load(url: url, buckets: 4000)
            await MainActor.run { [weak self] in
                guard let self, self.doc?.url == url, let wf else { return }
                self.waveform = wf
                self.mediaRevision += 1
            }
        }
    }

    // MARK: Keyboard

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { self.handleKeyDown(event) }
            return handled ? nil : event
        }
    }

    private func handleKeyDown(_ e: NSEvent) -> Bool {
        guard doc != nil, !showExportSheet else { return false }
        guard let win = e.window, win.sheetParent == nil, !(win is NSPanel) else { return false }
        if let r = win.firstResponder, r is NSText || r is NSTextView { return false }
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) || mods.contains(.option) || mods.contains(.control) { return false }
        let shift = mods.contains(.shift)

        switch e.keyCode {
        case 49: // space
            togglePlay()
            return true
        case 123: // left arrow
            step(by: shift ? -1 : -frameStep)
            return true
        case 124: // right arrow
            step(by: shift ? 1 : frameStep)
            return true
        case 51, 117: // delete, forward delete
            deleteKeyAction()
            return true
        case 53: // escape
            if markIn != nil || markOut != nil || selectedSegmentID != nil {
                clearMarks()
                selectedSegmentID = nil
                return true
            }
            return false
        default:
            break
        }

        switch e.charactersIgnoringModifiers?.lowercased() {
        case "i": setMarkIn(); return true
        case "o": setMarkOut(); return true
        case "s": splitAtPlayhead(); return true
        case "j": shuttle(-1); return true
        case "k": pause(); return true
        case "l": shuttle(1); return true
        default: return false
        }
    }
}

// MARK: - Time formatting

func timeString(_ t: Double) -> String {
    guard t.isFinite else { return "0:00.00" }
    let total = max(0, t)
    let h = Int(total) / 3600
    let m = (Int(total) / 60) % 60
    let s = Int(total) % 60
    let frac = Int(((total - total.rounded(.down)) * 100).rounded(.down))
    if h > 0 {
        return String(format: "%d:%02d:%02d.%02d", h, m, s, frac)
    }
    return String(format: "%d:%02d.%02d", m, s, frac)
}
