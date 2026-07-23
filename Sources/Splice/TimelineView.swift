import SwiftUI

// MARK: - Layout math

/// Maps the visible slice of the edit timeline onto pixels, segment by segment.
/// `viewStart` / `visibleDuration` are the zoom window; at zoom 1 they cover the whole edit.
struct StripLayout {
    struct Entry {
        /// Index into the original segment array — entries are filtered to the viewport,
        /// so positions in `entries` are not segment indices.
        let index: Int
        let segment: Segment
        let x0: CGFloat
        let x1: CGFloat
    }

    /// Only the entries that intersect the viewport — off-screen segments are dropped
    /// so drawing and hit-testing stay cheap however far you zoom in.
    let entries: [Entry]
    let width: CGFloat
    let editDuration: Double
    let viewStart: Double
    let visibleDuration: Double

    init(segments: [Segment], width: CGFloat, viewStart: Double = 0, visibleDuration: Double? = nil) {
        self.width = max(1, width)
        let total = segments.reduce(0) { $0 + $1.duration }
        self.editDuration = total
        let visible = max(0.0001, visibleDuration ?? (total > 0 ? total : 1))
        self.visibleDuration = visible
        self.viewStart = viewStart
        var built: [Entry] = []
        if total > 0 {
            let scale = self.width / CGFloat(visible)
            var x = CGFloat(-viewStart) * scale
            for (i, seg) in segments.enumerated() {
                let w = CGFloat(seg.duration) * scale
                if x + w >= -2, x <= self.width + 2 {
                    built.append(Entry(index: i, segment: seg, x0: x, x1: x + w))
                }
                x += w
            }
        }
        self.entries = built
    }

    var pxPerSec: CGFloat { width / CGFloat(visibleDuration) }

    var viewEnd: Double { viewStart + visibleDuration }

    func x(forEdit t: Double) -> CGFloat {
        guard editDuration > 0 else { return 0 }
        return CGFloat(min(max(0, t), editDuration) - viewStart) * pxPerSec
    }

    func isVisible(edit t: Double) -> Bool {
        t >= viewStart - 0.001 && t <= viewEnd + 0.001
    }

    func editTime(atX x: CGFloat) -> Double {
        guard editDuration > 0 else { return 0 }
        return min(max(0, viewStart + Double(x / pxPerSec)), editDuration)
    }

    func segment(atX x: CGFloat) -> Segment? {
        entries.first { x >= $0.x0 && x < $0.x1 }?.segment
    }

    func edgeHit(atX x: CGFloat, tolerance: CGFloat) -> (index: Int, leading: Bool)? {
        var best: (score: CGFloat, index: Int, leading: Bool)?
        for e in entries {
            let i = e.index
            for (ex, leading) in [(e.x0, true), (e.x1, false)] {
                let d = abs(ex - x)
                guard d <= tolerance else { continue }
                // Prefer the edge whose segment lies on the side the user grabbed.
                let preferred = leading ? x >= ex : x <= ex
                let score = d - (preferred ? 0.5 : 0)
                if best == nil || score < best!.score {
                    best = (score, i, leading)
                }
            }
        }
        return best.map { ($0.index, $0.leading) }
    }
}

// MARK: - Strip colors

enum StripStyle {
    static let background = Color(white: 0.10)
    static let segmentFill = Color(white: 0.16)
    static let segmentAltFill = Color(white: 0.19)
    static let border = Color(white: 0.04)
    static let wave = Color(red: 0.35, green: 0.82, blue: 0.75)
    static let waveDim = Color(red: 0.35, green: 0.82, blue: 0.75).opacity(0.55)
    static let selection = Color.yellow
    static let playhead = Color.white
    static let silence = Color(red: 0.95, green: 0.30, blue: 0.34)
}

// MARK: - Canvas (thumbnails + waveform + segment chrome)

struct TimelineCanvas: View, Equatable {
    let segments: [Segment]
    let selectedID: UUID?
    let hasVideo: Bool
    let hasAudio: Bool
    let sourceDuration: Double
    let aspect: CGFloat
    let mediaRevision: Int
    let thumbnails: [CGImage?]
    let waveform: WaveformData?
    let viewStart: Double
    let visibleDuration: Double

    nonisolated static func == (l: TimelineCanvas, r: TimelineCanvas) -> Bool {
        l.segments == r.segments
            && l.selectedID == r.selectedID
            && l.hasVideo == r.hasVideo
            && l.hasAudio == r.hasAudio
            && l.mediaRevision == r.mediaRevision
            && l.sourceDuration == r.sourceDuration
            && l.viewStart == r.viewStart
            && l.visibleDuration == r.visibleDuration
    }

    var body: some View {
        Canvas { ctx, size in
            let layout = StripLayout(segments: segments, width: size.width,
                                     viewStart: viewStart, visibleDuration: visibleDuration)
            guard layout.editDuration > 0 else { return }

            let filmH: CGFloat = hasVideo ? (hasAudio ? size.height * 0.62 : size.height) : 0
            let waveH = size.height - filmH
            let pxPerSec = layout.pxPerSec

            for e in layout.entries {
                let segRect = CGRect(x: e.x0, y: 0, width: e.x1 - e.x0, height: size.height)
                ctx.fill(Path(segRect), with: .color(e.index.isMultiple(of: 2) ? StripStyle.segmentFill : StripStyle.segmentAltFill))

                var inner = ctx
                inner.clip(to: Path(segRect))

                if hasVideo, filmH > 2, !thumbnails.isEmpty {
                    let thumbW = max(8, filmH * aspect)
                    // Start on the thumbnail grid, but skip whatever sits left of the viewport.
                    var x = e.x0 + (e.x0 < 0 ? (-e.x0 / thumbW).rounded(.down) * thumbW : 0)
                    let stop = min(e.x1, size.width)
                    while x < stop {
                        let srcT = Double(e.segment.start) + Double((x + thumbW / 2 - e.x0) / pxPerSec)
                        let clamped = min(max(srcT, e.segment.start), e.segment.end)
                        let idx = min(thumbnails.count - 1, max(0, Int(clamped / sourceDuration * Double(thumbnails.count))))
                        if let cg = thumbnails[idx] {
                            inner.draw(Image(decorative: cg, scale: 2),
                                       in: CGRect(x: x, y: 0, width: thumbW, height: filmH))
                        }
                        x += thumbW
                    }
                }

                if hasAudio, waveH > 2, let wf = waveform {
                    var path = Path()
                    let mid = filmH + waveH / 2
                    let halfH = (waveH / 2) * 0.9
                    var x = max(e.x0, 0).rounded(.down)
                    let stop = min(e.x1, size.width)
                    while x < stop {
                        let srcT = Double(e.segment.start) + Double((x - e.x0) / pxPerSec)
                        let frac = min(1, max(0, srcT / sourceDuration))
                        let (lo, hi) = wf.level(atFraction: frac)
                        let top = mid - CGFloat(hi) * halfH
                        let height = max(1, CGFloat(hi - lo) * halfH)
                        path.addRect(CGRect(x: x, y: top, width: 1, height: height))
                        x += 1
                    }
                    inner.fill(path, with: .color(hasVideo ? StripStyle.waveDim : StripStyle.wave))
                }

                // Segment border; heavier accent when selected.
                let borderRect = segRect.insetBy(dx: 0.5, dy: 0.5)
                ctx.stroke(Path(borderRect), with: .color(StripStyle.border), lineWidth: 1)
                if e.segment.id == selectedID {
                    ctx.stroke(Path(segRect.insetBy(dx: 1, dy: 1)), with: .color(StripStyle.selection), lineWidth: 2)
                }
            }
        }
    }
}

// MARK: - Overlays

struct MarksOverlay: View {
    let layout: StripLayout
    let markIn: Double?
    let markOut: Double?

    var body: some View {
        Canvas { ctx, size in
            guard markIn != nil || markOut != nil else { return }
            let xIn = layout.x(forEdit: markIn ?? 0)
            let xOut = layout.x(forEdit: markOut ?? layout.editDuration)
            if xOut > xIn {
                ctx.fill(Path(CGRect(x: xIn, y: 0, width: xOut - xIn, height: size.height)),
                         with: .color(StripStyle.selection.opacity(0.16)))
            }
            if markIn != nil {
                ctx.fill(Path(CGRect(x: xIn, y: 0, width: 2, height: size.height)),
                         with: .color(StripStyle.selection))
            }
            if markOut != nil {
                ctx.fill(Path(CGRect(x: xOut - 2, y: 0, width: 2, height: size.height)),
                         with: .color(StripStyle.selection))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Red wash over the spans "Remove Silence" is about to cut, previewed live.
struct SilenceOverlay: View {
    let layout: StripLayout
    let ranges: [(lo: Double, hi: Double)]

    var body: some View {
        Canvas { ctx, size in
            for r in ranges {
                let x0 = layout.x(forEdit: r.lo)
                let x1 = layout.x(forEdit: r.hi)
                guard x1 > 0, x0 < size.width else { continue }
                let clipped = CGRect(x: max(0, x0), y: 0, width: min(x1, size.width) - max(0, x0), height: size.height)
                ctx.fill(Path(clipped), with: .color(StripStyle.silence.opacity(0.34)))
                ctx.stroke(Path(clipped), with: .color(StripStyle.silence.opacity(0.8)), lineWidth: 1)
            }
        }
        .allowsHitTesting(false)
    }
}

struct PlayheadView: View {
    let x: CGFloat

    var body: some View {
        GeometryReader { geo in
            Path { p in
                p.addRect(CGRect(x: x - 0.75, y: 0, width: 1.5, height: geo.size.height))
                // Grab triangle at the top.
                p.move(to: CGPoint(x: x - 5, y: 0))
                p.addLine(to: CGPoint(x: x + 5, y: 0))
                p.addLine(to: CGPoint(x: x, y: 7))
                p.closeSubpath()
            }
            .fill(StripStyle.playhead)
            .shadow(color: .black.opacity(0.7), radius: 1)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Timeline strip (filmstrip + waveform + gestures)

struct TimelineStrip: View {
    @EnvironmentObject var model: AppModel

    private enum DragMode {
        case scrub
        case trim(index: Int, leading: Bool, pxPerSec: CGFloat)
    }

    @State private var dragMode: DragMode?

    var body: some View {
        GeometryReader { geo in
            let layout = StripLayout(segments: model.displaySegments, width: geo.size.width,
                                     viewStart: model.viewStart, visibleDuration: model.visibleDuration)
            ZStack(alignment: .topLeading) {
                StripStyle.background
                if let doc = model.doc {
                    TimelineCanvas(
                        segments: model.displaySegments,
                        selectedID: model.selectedSegmentID,
                        hasVideo: doc.hasVideo,
                        hasAudio: doc.hasAudio,
                        sourceDuration: doc.duration,
                        aspect: doc.displaySize.width / max(1, doc.displaySize.height),
                        mediaRevision: model.mediaRevision,
                        thumbnails: model.thumbnails,
                        waveform: model.waveform,
                        viewStart: model.viewStart,
                        visibleDuration: model.visibleDuration
                    )
                    .equatable()
                    if model.showSilenceSheet {
                        SilenceOverlay(layout: layout, ranges: model.silenceEditRanges)
                    }
                    MarksOverlay(layout: layout, markIn: model.markIn, markOut: model.markOut)
                    if layout.isVisible(edit: model.playheadEdit) {
                        PlayheadView(x: layout.x(forEdit: model.playheadEdit))
                    }
                    if model.isZoomed {
                        ViewportMinimap(model: model)
                            .frame(height: 4)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): model.noteStripHover(x: p.x, width: geo.size.width)
                case .ended: model.noteStripHover(x: nil, width: geo.size.width)
                }
            }
            .gesture(dragGesture(width: geo.size.width))
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard model.doc != nil else { return }
                if dragMode == nil {
                    // Hit-test against the committed segments (no preview yet at drag start).
                    let committed = StripLayout(segments: model.segments, width: width,
                                                viewStart: model.viewStart, visibleDuration: model.visibleDuration)
                    if let hit = committed.edgeHit(atX: v.startLocation.x, tolerance: 6) {
                        dragMode = .trim(index: hit.index, leading: hit.leading, pxPerSec: committed.pxPerSec)
                    } else {
                        dragMode = .scrub
                        model.beginScrub()
                        if let seg = committed.segment(atX: v.startLocation.x) {
                            model.selectedSegmentID = seg.id
                        }
                    }
                }
                switch dragMode {
                case .scrub:
                    let layout = StripLayout(segments: model.displaySegments, width: width,
                                             viewStart: model.viewStart, visibleDuration: model.visibleDuration)
                    model.scrub(toEdit: layout.editTime(atX: v.location.x))
                case .trim(let index, let leading, let pxPerSec):
                    model.trimPreview = TrimPreview(index: index,
                                                    leadingEdge: leading,
                                                    delta: Double(v.translation.width / pxPerSec))
                case nil:
                    break
                }
            }
            .onEnded { _ in
                switch dragMode {
                case .scrub:
                    model.endScrub()
                case .trim:
                    model.commitTrimPreview()
                case nil:
                    break
                }
                dragMode = nil
            }
    }
}

// MARK: - Viewport minimap

/// Hairline under the strip showing which slice of the whole edit you're looking at.
struct ViewportMinimap: View {
    @ObservedObject var model: AppModel

    var body: some View {
        GeometryReader { geo in
            let total = max(0.0001, model.editDuration)
            let w = max(10, CGFloat(model.visibleDuration / total) * geo.size.width)
            let x = min(CGFloat(model.viewStart / total) * geo.size.width, geo.size.width - w)
            ZStack(alignment: .topLeading) {
                Color.white.opacity(0.12)
                Capsule()
                    .fill(Color.white.opacity(0.75))
                    .frame(width: w)
                    .offset(x: max(0, x))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Big waveform (main stage for audio-only files)

struct BigWaveCanvas: View, Equatable {
    let segments: [Segment]
    let sourceDuration: Double
    let mediaRevision: Int
    let waveform: WaveformData?
    let viewStart: Double
    let visibleDuration: Double

    nonisolated static func == (l: BigWaveCanvas, r: BigWaveCanvas) -> Bool {
        l.segments == r.segments && l.mediaRevision == r.mediaRevision && l.sourceDuration == r.sourceDuration
            && l.viewStart == r.viewStart && l.visibleDuration == r.visibleDuration
    }

    var body: some View {
        Canvas { ctx, size in
            let layout = StripLayout(segments: segments, width: size.width,
                                     viewStart: viewStart, visibleDuration: visibleDuration)
            guard layout.editDuration > 0, let wf = waveform else { return }
            let mid = size.height / 2
            let halfH = (size.height / 2) * 0.82
            let pxPerSec = layout.pxPerSec
            var path = Path()
            for e in layout.entries {
                var x = max(e.x0, 0).rounded(.down)
                let stop = min(e.x1, size.width)
                while x < stop {
                    let srcT = Double(e.segment.start) + Double((x - e.x0) / pxPerSec)
                    let frac = min(1, max(0, srcT / sourceDuration))
                    let (lo, hi) = wf.level(atFraction: frac)
                    let top = mid - CGFloat(hi) * halfH
                    let height = max(1, CGFloat(hi - lo) * halfH)
                    path.addRect(CGRect(x: x, y: top, width: 1, height: height))
                    x += 1
                }
            }
            ctx.fill(path, with: .color(StripStyle.wave))
            // Segment boundaries (the clip's own start never counts as one).
            for e in layout.entries where e.x0 > 0.5 && e.x0 < size.width {
                ctx.fill(Path(CGRect(x: e.x0 - 0.5, y: 0, width: 1, height: size.height)),
                         with: .color(.white.opacity(0.25)))
            }
        }
    }
}

struct BigWaveformView: View {
    @EnvironmentObject var model: AppModel
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let layout = StripLayout(segments: model.displaySegments, width: geo.size.width,
                                     viewStart: model.viewStart, visibleDuration: model.visibleDuration)
            ZStack(alignment: .topLeading) {
                Color(white: 0.07)
                if let doc = model.doc, !doc.hasVideo {
                    BigWaveCanvas(
                        segments: model.displaySegments,
                        sourceDuration: doc.duration,
                        mediaRevision: model.mediaRevision,
                        waveform: model.waveform,
                        viewStart: model.viewStart,
                        visibleDuration: model.visibleDuration
                    )
                    .equatable()
                    .padding(.vertical, 24)
                    if model.showSilenceSheet {
                        SilenceOverlay(layout: layout, ranges: model.silenceEditRanges)
                    }
                    MarksOverlay(layout: layout, markIn: model.markIn, markOut: model.markOut)
                    if layout.isVisible(edit: model.playheadEdit) {
                        PlayheadView(x: layout.x(forEdit: model.playheadEdit))
                    }
                    if model.waveform == nil {
                        ProgressView("Reading audio…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): model.noteStripHover(x: p.x, width: geo.size.width)
                case .ended: model.noteStripHover(x: nil, width: geo.size.width)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        if !dragging {
                            dragging = true
                            model.beginScrub()
                        }
                        model.scrub(toEdit: layout.editTime(atX: v.location.x))
                    }
                    .onEnded { _ in
                        dragging = false
                        model.endScrub()
                    }
            )
        }
    }
}
