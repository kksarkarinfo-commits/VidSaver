//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//

import Foundation
import AVFoundation
#if os(iOS)
import Photos
#endif

enum Saver {

    /// iPhone: Files › On My iPhone › VidSaver.  Mac: ~/Downloads/VidSaver.
    static var folder: URL {
        #if os(iOS)
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #else
        let base = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        #endif
        let dir = base.appendingPathComponent("VidSaver", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Moves a finished file into the VidSaver folder (and, on iPhone, puts videos into Photos).
    /// Returns a short text saying where it went.
    static func finalize(_ file: URL) async throws -> (URL, String) {
        var dest = folder.appendingPathComponent(file.lastPathComponent)
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = file.deletingPathExtension().lastPathComponent
            dest = folder.appendingPathComponent("\(base) (\(n)).\(file.pathExtension)")
            n += 1
        }
        try FileManager.default.moveItem(at: file, to: dest)

        #if os(iOS)
        let isVideo = ["mp4", "mov", "m4v"].contains(dest.pathExtension.lowercased())
        if isVideo, await addToPhotos(dest) {
            return (dest, "Photos and Files › VidSaver")
        }
        return (dest, "Files › On My iPhone › VidSaver")
        #else
        return (dest, dest.path)
        #endif
    }

    #if os(iOS)
    private static func addToPhotos(_ file: URL) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
            }
            return true
        } catch {
            return false
        }
    }
    #endif

    /// Audio track of a video -> .m4a (AAC). Used on iPhone, and on Mac when ffmpeg isn't available.
    static func extractAudio(from video: URL, to out: URL) async throws {
        let asset = AVURLAsset(url: video)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw VSError("Couldn't prepare audio export")
        }
        try? FileManager.default.removeItem(at: out)
        session.outputURL = out
        session.outputFileType = .m4a
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        if session.status != .completed {
            throw VSError("Audio export failed: \(session.error?.localizedDescription ?? "unknown")")
        }
    }
}
