// See AppModel.swift: older SDKs lack the Sendable annotations on AV types.
@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// MARK: - Frame grabs
//
// Rendered from the same composition playback uses, at zero tolerance, so the
// PNG is exactly the frame under the playhead — including rotation.

extension AppModel {

    var canGrabFrame: Bool { doc?.hasVideo == true && editDuration > 0 }

    private func currentFrame() async -> CGImage? {
        guard let comp = makeComposition(includeAudio: false) else { return nil }
        let gen = AVAssetImageGenerator(asset: comp)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        let t = min(max(0, playheadEdit), max(0, editDuration - 0.001))
        let cm = CMTime(seconds: t, preferredTimescale: 600)
        let box: CGImageBox = await withCheckedContinuation { cont in
            gen.generateCGImageAsynchronously(for: cm) { image, _, _ in
                cont.resume(returning: CGImageBox(image: image))
            }
        }
        return box.image
    }

    /// Filename-safe stamp of the playhead, e.g. "1-04-27".
    private var frameStamp: String {
        timeString(playheadEdit).replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
    }

    func saveFrame() {
        guard let doc, doc.hasVideo else {
            errorMessage = "This clip has no video, so there's no frame to grab."
            return
        }
        pause()
        Task {
            guard let image = await currentFrame() else {
                errorMessage = "Couldn't read the frame at the playhead."
                return
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = doc.url.deletingPathExtension().lastPathComponent + " \(frameStamp).png"
            if let dir = Prefs.data.lastExportFolderPath {
                panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
            }
            guard panel.runModal() == .OK, let url = panel.url else { return }

            let rep = NSBitmapImageRep(cgImage: image)
            rep.size = NSSize(width: image.width, height: image.height)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                errorMessage = "Couldn't encode the frame as a PNG."
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                Prefs.data.lastExportFolderPath = url.deletingLastPathComponent().path
                Prefs.save()
                flash("Saved \(url.lastPathComponent)")
            } catch {
                errorMessage = "Couldn't save the frame: \(error.localizedDescription)"
            }
        }
    }

    func copyFrame() {
        guard let doc, doc.hasVideo else {
            errorMessage = "This clip has no video, so there's no frame to copy."
            return
        }
        Task {
            guard let image = await currentFrame() else {
                errorMessage = "Couldn't read the frame at the playhead."
                return
            }
            let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([nsImage])
            flash("Frame at \(timeString(playheadEdit)) copied")
        }
    }
}
