import SwiftUI

// MARK: - Layout math

/// Maps the contiguous edit timeline onto pixels, segment by segment.
struct StripLayout {
    struct Entry {
        let segment: Segment
        let x0: CGFloat
        let x1: CGFloat
    }

    let entries: [Entry]
    let width: CGFloat
    let editDuration: Double

    init(segments: [Segment], width: CGFloat) {
        self.width = max(1, width)
        let total = segments.reduce(0) { $0 + $1.duration }
        self.editDuration = total
        var built: [Entry] = []
        if total > 0 {
            let scale = self.width / CGFloat(total)
            var x: CGFloat = 0
            for seg in segments {
                let w = CGFloat(seg.duration) * scale
                built.append(Entry(segment: seg, x0: x, x1: x + w))
                x += w
            }
        }
        self.entries = built
    }

    var pxPerSec: CGFloat {
        editDuration > 0 ? width / CGFloat(editDuration) : 1
    }

    func x(forEdit t: Double) -> CGFloat {
        guard editDuration > 0 else { return 0 }
        return CGFloat(min(max(0, t), editDuration)) * pxPerSec
    }

    func editTime(atX x: CGFloat) -> Double {
        guard editDuration > 0 else { return 0 }
        return Double(min(max(0, x), width) / pxPerSec)
    }

    func segment(atX x: CGFloat) -> Segment? {
        entries.first { x >= $0.x0 && x < $0.x1 }?.segment
    }

    func edgeHit(atX x: CGFloat, tolerance: CGFloat) -> (index: Int, leading: Bool)? {
        var best: (score: CGFloat, index: Int, leading: Bool)?
        for (i, e) in entries.enumerated() {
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

    nonisolated static func == (l: TimelineCanvas, r: TimelineCanvas) -> Bool {
        l.segments == r.segments
            && l.selectedID == r.selectedID
            && l.hasVideo == r.hasVideo
            && l.hasAudio == r.hasAudio
            && l.mediaRevision == r.mediaRevision
            && l.sourceDuration == r.sourceDuration
    }

    var body: some View {
        Canvas { ctx, size in
            let layout = StripLayout(segments: segments, width: size.width)
            guard layout.editDuration > 0 else { return }

            let filmH: CGFloat = hasVideo ? (hasAudio ? size.height * 0.62 : size.height) : 0
            let waveH = size.height - filmH
            let pxPerSec = layout.pxPerSec

            for (i, e) in layout.entries.enumerated() {
                let segRect = CGRect(x: e.x0, y: 0, width: e.x1 - e.x0, height: size.height)
                ctx.fill(Path(segRect), with: .color(i.isMultiple(of: 2) ? StripStyle.segmentFill : StripStyle.segmentAltFill))

                var inner = ctx
                inner.clip(to: Path(segRect))

                if hasVideo, filmH > 2, !thumbnails.isEmpty {
                    let thumbW = max(8, filmH * aspect)
                    var x = e.x0
                    while x < e.x1 {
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
                    var x = e.x0.rounded(.down)
                    while x < e.x1 {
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
            let layout = StripLayout(segments: model.displaySegments, width: geo.size.width)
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
                        waveform: model.waveform
                    )
                    .equatable()
                    MarksOverlay(layout: layout, markIn: model.markIn, markOut: model.markOut)
                    PlayheadView(x: layout.x(forEdit: model.playheadEdit))
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(width: geo.size.width))
        }
    }

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                guard model.doc != nil else { return }
                if dragMode == nil {
                    // Hit-test against the committed segments (no preview yet at drag start).
                    let committed = StripLayout(segments: model.segments, width: width)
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
                    let layout = StripLayout(segments: model.displaySegments, width: width)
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

// MARK: - Big waveform (main stage for audio-only files)

struct BigWaveCanvas: View, Equatable {
    let segments: [Segment]
    let sourceDuration: Double
    let mediaRevision: Int
    let waveform: WaveformData?

    nonisolated static func == (l: BigWaveCanvas, r: BigWaveCanvas) -> Bool {
        l.segments == r.segments && l.mediaRevision == r.mediaRevision && l.sourceDuration == r.sourceDuration
    }

    var body: some View {
        Canvas { ctx, size in
            let layout = StripLayout(segments: segments, width: size.width)
            guard layout.editDuration > 0, let wf = waveform else { return }
            let mid = size.height / 2
            let halfH = (size.height / 2) * 0.82
            let pxPerSec = layout.pxPerSec
            var path = Path()
            for e in layout.entries {
                var x = e.x0.rounded(.down)
                while x < e.x1 {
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
            // Segment boundaries.
            for e in layout.entries.dropFirst() {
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
            let layout = StripLayout(segments: model.displaySegments, width: geo.size.width)
            ZStack(alignment: .topLeading) {
                Color(white: 0.07)
                if let doc = model.doc, !doc.hasVideo {
                    BigWaveCanvas(
                        segments: model.displaySegments,
                        sourceDuration: doc.duration,
                        mediaRevision: model.mediaRevision,
                        waveform: model.waveform
                    )
                    .equatable()
                    .padding(.vertical, 24)
                    MarksOverlay(layout: layout, markIn: model.markIn, markOut: model.markOut)
                    PlayheadView(x: layout.x(forEdit: model.playheadEdit))
                    if model.waveform == nil {
                        ProgressView("Reading audio…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .contentShape(Rectangle())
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
