// See AppModel.swift: older SDKs lack the Sendable annotations on AV types.
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation

// MARK: - Thumbnails

struct ThumbSet: @unchecked Sendable {
    let images: [CGImage?]
}

struct CGImageBox: @unchecked Sendable {
    let image: CGImage?
}

enum ThumbnailLoader {
    /// Generates `count` thumbnails at even intervals across the source.
    static func load(url: URL, duration: Double, count: Int, maxHeight: CGFloat) async -> ThumbSet {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 0, height: maxHeight * 2)
        let tolerance = CMTime(seconds: max(0.2, duration / Double(count) / 2), preferredTimescale: 600)
        gen.requestedTimeToleranceBefore = tolerance
        gen.requestedTimeToleranceAfter = tolerance

        var images = [CGImage?](repeating: nil, count: count)
        for i in 0..<count {
            if Task.isCancelled { break }
            let t = (Double(i) + 0.5) / Double(count) * duration
            let cm = CMTime(seconds: t, preferredTimescale: 600)
            let box: CGImageBox = await withCheckedContinuation { cont in
                gen.generateCGImageAsynchronously(for: cm) { image, _, _ in
                    cont.resume(returning: CGImageBox(image: image))
                }
            }
            images[i] = box.image
        }
        return ThumbSet(images: images)
    }
}

// MARK: - Waveform

/// Classic min/max column waveform, decimated from the full PCM stream.
struct WaveformData: Sendable {
    let mins: [Float]
    let maxs: [Float]

    var count: Int { mins.count }

    func level(atFraction f: Double) -> (min: Float, max: Float) {
        guard count > 0 else { return (0, 0) }
        let i = min(count - 1, max(0, Int(f * Double(count))))
        return (mins[i], maxs[i])
    }
}

enum WaveformLoader {
    static func load(url: URL, buckets: Int) async -> WaveformData? {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { return nil }
            let fmts = try await track.load(.formatDescriptions)

            var sampleRate = 44_100.0
            var channels = 2
            if let fd = fmts.first,
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee {
                if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
                if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
            }

            let reader = try AVAssetReader(asset: asset)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }

            let totalFrames = max(1, Int(duration * sampleRate))
            let framesPerBucket = max(1, totalFrames / buckets)
            var mins = [Float](repeating: 0, count: buckets)
            var maxs = [Float](repeating: 0, count: buckets)
            var baseFrame = 0

            while let sb = output.copyNextSampleBuffer() {
                if Task.isCancelled {
                    reader.cancelReading()
                    return nil
                }
                guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
                let length = CMBlockBufferGetDataLength(bb)
                guard length >= 2 else { continue }
                var raw = [Int16](repeating: 0, count: length / 2)
                raw.withUnsafeMutableBytes { buf in
                    if let base = buf.baseAddress {
                        _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: length, destination: base)
                    }
                }
                let frames = raw.count / max(1, channels)
                guard frames > 0 else { continue }
                // Stride so very long files stay cheap; min/max still catch peaks well enough.
                let step = max(1, framesPerBucket / 64)
                var f = 0
                while f < frames {
                    let bucket = min(buckets - 1, (baseFrame + f) / framesPerBucket)
                    var lo: Float = 0
                    var hi: Float = 0
                    let rowBase = f * channels
                    for c in 0..<channels {
                        let v = Float(raw[rowBase + c]) / 32768
                        if v < lo { lo = v }
                        if v > hi { hi = v }
                    }
                    if lo < mins[bucket] { mins[bucket] = lo }
                    if hi > maxs[bucket] { maxs[bucket] = hi }
                    f += step
                }
                baseFrame += frames
            }
            guard reader.status == .completed || reader.status == .reading else {
                // Partial data is still useful; only bail if nothing was read.
                if baseFrame == 0 { return nil }
                return WaveformData(mins: mins, maxs: maxs)
            }
            return WaveformData(mins: mins, maxs: maxs)
        } catch {
            return nil
        }
    }
}
