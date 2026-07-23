import AppKit
import Foundation

// MARK: - Silence detection
//
// Runs off the waveform we already decoded for the strip: each bucket keeps the
// min/max sample it saw, so peak amplitude per bucket is free. A run of quiet
// buckets that lasts long enough is a silence; padding gives the cut some air so
// words don't lose their attack.

extension AppModel {

    var canRemoveSilence: Bool { doc?.hasAudio == true && waveform != nil }

    func beginRemoveSilence() {
        guard let doc else { return }
        guard doc.hasAudio else {
            errorMessage = "This clip has no audio track, so there's no silence to find."
            return
        }
        guard waveform != nil else {
            errorMessage = "Still reading the audio — try again in a moment."
            return
        }
        pause()
        detectSilence()
        showSilenceSheet = true
    }

    /// Recompute `detectedSilences` (source time) from the current threshold settings.
    func detectSilence() {
        guard let doc, let wf = waveform, wf.count > 0 else {
            detectedSilences = []
            return
        }
        let bucketDuration = doc.duration / Double(wf.count)
        let threshold = Float(pow(10.0, silenceThresholdDB / 20.0))
        var spans: [SourceSpan] = []
        var runStart: Int?

        func closeRun(_ start: Int, _ endExclusive: Int) {
            let rawStart = Double(start) * bucketDuration
            let rawEnd = Double(endExclusive) * bucketDuration
            guard rawEnd - rawStart >= silenceMinLength else { return }
            let span = SourceSpan(start: rawStart + silencePadding, end: rawEnd - silencePadding)
            if span.duration > 0.05 { spans.append(span) }
        }

        for i in 0..<wf.count {
            let peak = max(abs(wf.mins[i]), abs(wf.maxs[i]))
            if peak < threshold {
                if runStart == nil { runStart = i }
            } else if let s = runStart {
                closeRun(s, i)
                runStart = nil
            }
        }
        if let s = runStart { closeRun(s, wf.count) }
        detectedSilences = spans
    }

    /// How much of the detected silence actually falls inside what you've kept.
    var silenceRemovalStats: (count: Int, duration: Double) {
        var count = 0
        var total = 0.0
        for span in detectedSilences {
            var overlap = 0.0
            for seg in segments {
                let lo = max(span.start, seg.start)
                let hi = min(span.end, seg.end)
                if hi - lo > 0.001 { overlap += hi - lo }
            }
            if overlap > 0.001 {
                count += 1
                total += overlap
            }
        }
        return (count, total)
    }

    /// Detected silence mapped onto the edit timeline, for the strip overlay.
    var silenceEditRanges: [(lo: Double, hi: Double)] {
        var out: [(Double, Double)] = []
        var editCursor = 0.0
        for seg in segments {
            for span in detectedSilences {
                let lo = max(span.start, seg.start)
                let hi = min(span.end, seg.end)
                if hi - lo > 0.001 {
                    out.append((editCursor + (lo - seg.start), editCursor + (hi - seg.start)))
                }
            }
            editCursor += seg.duration
        }
        return out
    }

    /// Subtract source-time spans from the kept segments, dropping slivers.
    private func segmentsRemoving(_ spans: [SourceSpan]) -> [Segment] {
        var out: [Segment] = []
        for seg in segments {
            var pieces = [(seg.start, seg.end)]
            for span in spans {
                var next: [(Double, Double)] = []
                for (a, b) in pieces {
                    if span.end <= a || span.start >= b {
                        next.append((a, b))
                        continue
                    }
                    if span.start > a { next.append((a, span.start)) }
                    if span.end < b { next.append((span.end, b)) }
                }
                pieces = next
            }
            for (a, b) in pieces where b - a > Self.minSegmentLength {
                out.append(Segment(start: a, end: b))
            }
        }
        return out
    }

    func applySilenceRemoval() {
        guard !detectedSilences.isEmpty else { NSSound.beep(); return }
        let kept = segmentsRemoving(detectedSilences)
        guard !kept.isEmpty else {
            errorMessage = "Everything under this threshold counts as silence — nothing would be left."
            return
        }
        pushUndo()
        segments = kept
        markIn = nil
        markOut = nil
        selectedSegmentID = nil
        trimPreview = nil
        detectedSilences = []
        showSilenceSheet = false
        rebuildPlayerItem(seekTo: 0)
    }

    func cancelSilenceRemoval() {
        detectedSilences = []
        showSilenceSheet = false
    }
}
