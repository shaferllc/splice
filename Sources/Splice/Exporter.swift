// See AppModel.swift: older SDKs lack the Sendable annotations on AV types.
@preconcurrency import AVFoundation
import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Preferences (JSON under ~/Library/Application Support/Splice/)

struct PrefsData: Codable {
    var lastExportFolderPath: String?
}

@MainActor
enum Prefs {
    static var data: PrefsData = load()

    static var dirURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Splice", isDirectory: true)
    }

    private static var fileURL: URL { dirURL.appendingPathComponent("prefs.json") }

    static func load() -> PrefsData {
        guard let raw = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PrefsData.self, from: raw)
        else { return PrefsData() }
        return decoded
    }

    static func save() {
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        if let raw = try? JSONEncoder().encode(data) {
            try? raw.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Export

struct ExportPlan {
    var preset: String
    var fileType: AVFileType
    var ext: String
}

extension AppModel {

    var availableFormats: [ExportFormat] {
        guard let doc else { return [] }
        var f: [ExportFormat] = [.sameAsSource]
        if doc.hasVideo {
            f.append(.h1080)
            f.append(.h720)
        }
        if doc.hasAudio {
            f.append(.audioOnly)
        }
        return f
    }

    func beginExport() {
        guard doc != nil else { return }
        if !availableFormats.contains(exportFormat) { exportFormat = .sameAsSource }
        exportState = .idle
        showExportSheet = true
    }

    /// "Save Audio Only" — jumps straight to the save panel with the m4a format preset.
    func quickSaveAudio() {
        guard doc?.hasAudio == true else { return }
        exportFormat = .audioOnly
        exportMuteAudio = false
        startExport()
    }

    func exportPlan(for format: ExportFormat, doc: LoadedClip) -> ExportPlan {
        switch format {
        case .h1080:
            return ExportPlan(preset: AVAssetExportPreset1920x1080, fileType: .mp4, ext: "mp4")
        case .h720:
            return ExportPlan(preset: AVAssetExportPreset1280x720, fileType: .mp4, ext: "mp4")
        case .audioOnly:
            return ExportPlan(preset: AVAssetExportPresetAppleM4A, fileType: .m4a, ext: "m4a")
        case .sameAsSource:
            if doc.hasVideo {
                switch doc.url.pathExtension.lowercased() {
                case "mp4": return ExportPlan(preset: AVAssetExportPresetPassthrough, fileType: .mp4, ext: "mp4")
                case "m4v": return ExportPlan(preset: AVAssetExportPresetPassthrough, fileType: .m4v, ext: "m4v")
                default: return ExportPlan(preset: AVAssetExportPresetPassthrough, fileType: .mov, ext: "mov")
                }
            } else {
                switch doc.url.pathExtension.lowercased() {
                case "wav": return ExportPlan(preset: AVAssetExportPresetPassthrough, fileType: .wav, ext: "wav")
                case "aif", "aiff", "aifc": return ExportPlan(preset: AVAssetExportPresetPassthrough, fileType: .aiff, ext: "aiff")
                case "m4a": return ExportPlan(preset: AVAssetExportPresetPassthrough, fileType: .m4a, ext: "m4a")
                default: return ExportPlan(preset: AVAssetExportPresetAppleM4A, fileType: .m4a, ext: "m4a")
                }
            }
        }
    }

    /// Ask for a destination, then run the export off-main.
    func startExport() {
        guard let doc, exportState != .running else { return }
        let plan = exportPlan(for: exportFormat, doc: doc)

        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: plan.ext) ?? .movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = doc.url.deletingPathExtension().lastPathComponent + " (spliced)"
        if let dir = Prefs.data.lastExportFolderPath {
            panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Prefs.data.lastExportFolderPath = url.deletingLastPathComponent().path
        Prefs.save()

        showExportSheet = true
        Task { await runExport(to: url, plan: plan) }
    }

    private func runExport(to url: URL, plan: ExportPlan) async {
        guard let doc else { return }
        pause()
        exportState = .running
        exportProgress = 0

        let wantsAudio = (exportFormat == .audioOnly) || (!exportMuteAudio || !doc.hasVideo)
        guard let comp = makeComposition(includeAudio: wantsAudio && doc.hasAudio) else {
            exportState = .failed("Nothing to export — the edit is empty.")
            return
        }
        if exportFormat == .audioOnly, !doc.hasAudio {
            exportState = .failed("This clip has no audio track.")
            return
        }

        var finalURL = url
        var result = await runSession(asset: comp, preset: plan.preset, fileType: plan.fileType, url: url)

        // Passthrough can fail for codecs the container won't take verbatim — re-encode instead.
        if case .failed = result, plan.preset == AVAssetExportPresetPassthrough {
            let fallback: ExportPlan = doc.hasVideo
                ? ExportPlan(preset: AVAssetExportPresetHighestQuality, fileType: plan.fileType, ext: plan.ext)
                : ExportPlan(preset: AVAssetExportPresetAppleM4A, fileType: .m4a, ext: "m4a")
            var url2 = url
            if fallback.ext != plan.ext {
                url2 = url.deletingPathExtension().appendingPathExtension(fallback.ext)
            }
            result = await runSession(asset: comp, preset: fallback.preset, fileType: fallback.fileType, url: url2)
            if case .success = result { finalURL = url2 }
        }

        switch result {
        case .success:
            exportProgress = 1
            exportState = .done(finalURL)
        case .cancelled:
            exportState = .idle
        case .failed(let msg):
            exportState = .failed(msg)
        }
    }

    private enum SessionResult {
        case success
        case cancelled
        case failed(String)
    }

    private func runSession(asset: AVAsset, preset: String, fileType: AVFileType, url: URL) async -> SessionResult {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            return .failed("The export preset isn't available for this clip.")
        }
        try? FileManager.default.removeItem(at: url)
        session.outputURL = url
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true
        exportSession = session

        progressTask?.cancel()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, let s = self.exportSession else { break }
                self.exportProgress = Double(s.progress)
            }
        }

        // The session does its work off-main; we just await completion.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                cont.resume()
            }
        }

        progressTask?.cancel()
        progressTask = nil
        let status = session.status
        let error = session.error
        exportSession = nil

        switch status {
        case .completed: return .success
        case .cancelled: return .cancelled
        default: return .failed(error?.localizedDescription ?? "The export failed for an unknown reason.")
        }
    }

    func cancelExport() {
        exportSession?.cancelExport()
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
