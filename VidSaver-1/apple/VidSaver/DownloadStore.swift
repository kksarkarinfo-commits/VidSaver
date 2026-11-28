//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//
//  Decides how to get each link (several methods, one after another) and keeps the screen state.
//

import Foundation
import SwiftUI

@MainActor
final class DownloadStore: ObservableObject {

    // Settings (remembered)
    @Published var link = ""
    @Published var kind: MediaKind = .video { didSet { defaults.set(kind == .audio, forKey: "audio_only") } }
    @Published var videoQuality = 0 { didSet { defaults.set(videoQuality, forKey: "video_q") } }
    @Published var audioQuality = 0 { didSet { defaults.set(audioQuality, forKey: "audio_q") } }
    @Published var autoDownload = true { didSet { defaults.set(autoDownload, forKey: "auto_download") } }

    // State
    @Published var busy = false
    @Published var preparing = false
    @Published var progress: Double?
    @Published var status = "Paste or share a video link."
    @Published var log = ""
    @Published var failed = false
    @Published var lastSaved: URL?
    /// Instagram refused a reel to logged-out users: offer the optional login.
    @Published var loginSuggested = false
    @Published var showLogin = false

    private let defaults = UserDefaults.standard
    private var task: Task<Void, Never>?
    #if os(macOS)
    private var engineTask: Task<Void, Error>?
    #endif

    static let youtubeOnIPhone = "YouTube can't be downloaded on iPhone — Apple doesn't allow the YouTube download engine on iOS. Use VidSaver on Mac or Android for YouTube."

    init() {
        kind = defaults.bool(forKey: "audio_only") ? .audio : .video
        videoQuality = defaults.integer(forKey: "video_q")
        audioQuality = defaults.integer(forKey: "audio_q")
        autoDownload = defaults.object(forKey: "auto_download") as? Bool ?? true
        #if os(macOS)
        prepareEngine()
        #endif
    }

    var qualityChoices: [QualityChoice] { kind == .video ? Quality.video : Quality.audio }
    var quality: Int {
        get { kind == .video ? videoQuality : audioQuality }
        set { if kind == .video { videoQuality = newValue } else { audioQuality = newValue } }
    }

    // MARK: - Actions

    func pasted(_ text: String) {
        guard let u = Text2.extractURL(text) else { status = "No link found in the clipboard."; return }
        link = u
        if autoDownload { start() }
    }

    /// vidsaver://download?url=<link>  (lets an iPhone Shortcut from the Share sheet send links here)
    func open(_ url: URL) {
        guard url.scheme == "vidsaver" else { return }
        let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value
        if let t = target, let u = Text2.extractURL(t) {
            link = u
            start()
        }
    }

    func start() {
        guard !busy else { return }
        guard let url = Text2.extractURL(link) else { status = "Enter a valid link (https://…)"; return }
        busy = true
        failed = false
        progress = nil
        log = ""
        lastSaved = nil
        loginSuggested = false
        status = "Getting video info…"
        task = Task { await self.download(url) }
    }

    func cancel() {
        task?.cancel()
        #if os(macOS)
        MacEngine.shared.cancel()
        #endif
    }

    func append(_ line: String) {
        let next = log.isEmpty ? line : log + "\n" + line
        log = next.count > 20000 ? String(next.suffix(20000)) : next
    }

    // MARK: - Download flow

    private struct Attempt {
        let name: String
        let run: () async throws -> Void
    }

    private func download(_ url: String) async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vs-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let attempts = plan(url, tmp: tmp)
        var lastError: Error?
        for (i, attempt) in attempts.enumerated() {
            if Task.isCancelled { break }
            clear(tmp)
            if i > 0 {
                status = "Trying another way (\(i + 1)/\(attempts.count))…"
                progress = nil
            }
            append("---- method \(i + 1): \(attempt.name) ----")
            do {
                try await attempt.run()
                let files = produced(tmp)
                guard !files.isEmpty else { throw VSError("No file was produced") }
                status = "Saving…"
                var places: [String] = []
                for f in files {
                    let (dest, place) = try await Saver.finalize(f)
                    lastSaved = dest
                    if !places.contains(place) { places.append(place) }
                }
                progress = 1
                status = "✓ Saved to " + places.joined(separator: "\n")
                busy = false
                return
            } catch {
                if Task.isCancelled { break }
                lastError = error
                append("ERROR: \(error.localizedDescription)")
                let m = error.localizedDescription
                if m == MediaResolver.storyMessage || m == Self.youtubeOnIPhone { break }
            }
        }
        busy = false
        progress = nil
        if Task.isCancelled { status = "Cancelled."; return }
        failed = true
        status = friendly(lastError, url: url)
        if MediaResolver.isInstagram(url), !(await IgSession.isLoggedIn()) { loginSuggested = true }
    }

    /// Called when the Instagram login sheet closes.
    func loginFinished(_ ok: Bool) {
        showLogin = false
        guard ok else { return }
        loginSuggested = false
        status = "Instagram login saved ✓ Downloading again…"
        start()
    }

    private func plan(_ url: String, tmp: URL) -> [Attempt] {
        let log: (String) -> Void = { [weak self] line in Task { @MainActor in self?.append(line) } }
        let direct: (ResolvedMedia?) async throws -> Void = { [weak self] media in
            guard let self = self else { return }
            guard let m = media, !m.videos.isEmpty else { throw VSError("No video found by this method") }
            try await self.downloadDirect(m, tmp: tmp)
        }
        func browser(_ site: String, _ id: String, _ found: [[MediaVersion]], _ referer: String) -> ResolvedMedia? {
            found.isEmpty ? nil : ResolvedMedia(site: site, id: id, videos: found, referer: referer)
        }
        let igCode = MediaResolver.instagramShortcode(url)
        let thCode = MediaResolver.threadsCode(url)

        var a: [Attempt] = []
        #if os(iOS)
        if MediaResolver.isYouTube(url) {
            a.append(Attempt(name: "YouTube") { throw VSError(Self.youtubeOnIPhone) })
        } else if MediaResolver.isInstagram(url), let code = igCode {
            a.append(Attempt(name: "Instagram (direct)") {
                let ck = await IgSession.cookies()
                let li = ck.contains(where: { $0.name == "sessionid" }) ? "yes" : "no"
                log("[VidSaver] Instagram login in app: \(li)")
                try await direct(await MediaResolver.resolveInstagram(url, cookies: ck, log: log))
            })
            a.append(Attempt(name: "Instagram (browser)") {
                let v = await WebScanner.instagramLike(code: code, pages: [
                    "https://www.instagram.com/reel/\(code)/", "https://www.instagram.com/p/\(code)/embed/captioned/"], log: log)
                try await direct(browser("Instagram", code, v, "https://www.instagram.com/"))
            })
        } else if MediaResolver.isThreads(url), let code = thCode {
            a.append(Attempt(name: "Threads (direct)") { try await direct(await MediaResolver.resolveThreads(url, log: log)) })
            a.append(Attempt(name: "Threads (browser)") {
                let v = await WebScanner.instagramLike(code: code, pages: [url], log: log)
                try await direct(browser("Threads", code, v, "https://www.threads.com/"))
            })
        } else if MediaResolver.isTwitter(url) {
            a.append(Attempt(name: "fxtwitter / vxtwitter") { try await direct(await MediaResolver.resolveTwitter(url, log: log)) })
        } else if MediaResolver.isFacebook(url) {
            a.append(Attempt(name: "Facebook (direct)") { try await direct(try await MediaResolver.resolveFacebook(url, log: log)) })
            a.append(Attempt(name: "Facebook (browser)") {
                let target = await MediaResolver.resolveFacebookLink(url, log: log)
                try await direct(browser("Facebook", "video", await WebScanner.generic(target, log: log), "https://www.facebook.com/"))
            })
        } else if MediaResolver.isTikTok(url) {
            a.append(Attempt(name: "TikTok (direct)") { try await direct(await MediaResolver.resolveTikTok(url, log: log)) })
            a.append(Attempt(name: "TikTok (browser)") {
                try await direct(browser("TikTok", "video", await WebScanner.generic(url, log: log), "https://www.tiktok.com/"))
            })
        } else {
            a.append(Attempt(name: "browser") {
                try await direct(browser(MediaResolver.host(url), "video", await WebScanner.generic(url, log: log), url))
            })
        }
        #else
        let ytdlp: (Bool, String?, String) async throws -> Void = { [weak self] simple, extractorArgs, target in
            guard let self = self else { return }
            try await self.runYtDlp(target, tmp: tmp, simple: simple, extractorArgs: extractorArgs)
        }
        if MediaResolver.isInstagram(url), let code = igCode {
            a.append(Attempt(name: "Instagram (direct)") {
                let ck = await IgSession.cookies()
                let li = ck.contains(where: { $0.name == "sessionid" }) ? "yes" : "no"
                log("[VidSaver] Instagram login in app: \(li)")
                try await direct(await MediaResolver.resolveInstagram(url, cookies: ck, log: log))
            })
            a.append(Attempt(name: "Instagram (browser)") {
                let v = await WebScanner.instagramLike(code: code, pages: [
                    "https://www.instagram.com/reel/\(code)/", "https://www.instagram.com/p/\(code)/embed/captioned/"], log: log)
                try await direct(browser("Instagram", code, v, "https://www.instagram.com/"))
            })
            a.append(Attempt(name: "yt-dlp") { [weak self] in
                let cookies = await IgSession.cookiesFile()
                try await self?.runYtDlp(url, tmp: tmp, simple: false, extractorArgs: nil, cookies: cookies)
            })
        } else if MediaResolver.isThreads(url) {
            a.append(Attempt(name: "yt-dlp") { try await ytdlp(false, nil, url) })
            a.append(Attempt(name: "Threads (direct)") { try await direct(await MediaResolver.resolveThreads(url, log: log)) })
        } else if MediaResolver.isTwitter(url) {
            a.append(Attempt(name: "yt-dlp") { try await ytdlp(false, nil, url) })
            a.append(Attempt(name: "yt-dlp (syndication API)") { try await ytdlp(false, "twitter:api=syndication", url) })
            a.append(Attempt(name: "fxtwitter / vxtwitter") { try await direct(await MediaResolver.resolveTwitter(url, log: log)) })
        } else if MediaResolver.isFacebook(url) {
            a.append(Attempt(name: "yt-dlp") {
                let target = await MediaResolver.resolveFacebookLink(url, log: log)
                if MediaResolver.isFacebookStory(target) { throw VSError(MediaResolver.storyMessage) }
                try await ytdlp(false, nil, target)
            })
            a.append(Attempt(name: "Facebook (direct)") { try await direct(try await MediaResolver.resolveFacebook(url, log: log)) })
            a.append(Attempt(name: "basic settings") { try await ytdlp(true, nil, url) })
        } else if MediaResolver.isTikTok(url) {
            a.append(Attempt(name: "yt-dlp") { try await ytdlp(false, nil, url) })
            a.append(Attempt(name: "TikTok (direct)") { try await direct(await MediaResolver.resolveTikTok(url, log: log)) })
        } else {
            a.append(Attempt(name: "yt-dlp") { try await ytdlp(false, nil, url) })
            a.append(Attempt(name: "basic settings") { try await ytdlp(true, nil, url) })
        }
        #endif
        return a
    }

    /// Downloads direct links found by MediaResolver / WebScanner (one file per video in the post).
    private func downloadDirect(_ media: ResolvedMedia, tmp: URL) async throws {
        let maxRes = kind == .video ? videoQuality : 0
        for (i, versions) in media.videos.enumerated() {
            guard let v = Quality.pick(versions, maxRes: maxRes) else { continue }
            var ext = (URL(string: v.url)?.pathExtension ?? "").lowercased()
            if !["mp4", "mov", "m4v", "webm"].contains(ext) { ext = "mp4" }
            let suffix = media.videos.count > 1 ? "_\(i + 1)" : ""
            let safeId = media.id.replacingOccurrences(of: "/", with: "_")
            let file = tmp.appendingPathComponent("\(media.site)_\(safeId)\(suffix).\(ext)")
            var headers = media.headers
            headers["Referer"] = media.referer
            append("[VidSaver] downloading \(v.width)x\(v.height) \(String(v.url.prefix(80)))…")
            _ = try await FileDownloader.download(v.url, headers: headers, to: file) { [weak self] p in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.progress = p
                    if let p = p { self.status = "Downloading \(Int(p * 100))%" + (media.videos.count > 1 ? " (\(i + 1)/\(media.videos.count))" : "") }
                }
            }
            if kind == .audio { try await toAudio(file) }
        }
    }

    /// Replaces a downloaded video with its audio (MP3 on Mac with ffmpeg, otherwise M4A).
    private func toAudio(_ video: URL) async throws {
        status = "Processing file…"
        progress = nil
        let base = video.deletingPathExtension()
        #if os(macOS)
        if MacEngine.shared.ffmpeg != nil {
            try await MacEngine.shared.convertToMP3(video, base.appendingPathExtension("mp3"), kbps: audioQuality)
            try? FileManager.default.removeItem(at: video)
            return
        }
        #endif
        try await Saver.extractAudio(from: video, to: base.appendingPathExtension("m4a"))
        try? FileManager.default.removeItem(at: video)
    }

    private func clear(_ dir: URL) {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        items.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    private func produced(_ dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.filter { u in
            let n = u.lastPathComponent
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return size > 0 && !n.hasSuffix(".part") && !n.hasSuffix(".ytdl") && !n.contains(".temp.") && !n.hasPrefix(".")
        }
    }

    private func friendly(_ error: Error?, url: String) -> String {
        let raw = error?.localizedDescription ?? "Download failed"
        let m = raw.lowercased()
        let hint: String
        if raw == MediaResolver.storyMessage || raw == Self.youtubeOnIPhone {
            return raw
        } else if m.contains("offline") || m.contains("network") || m.contains("timed out") || m.contains("could not be found") {
            hint = "Network problem. Check your internet and try again."
        } else if MediaResolver.isInstagram(url) {
            hint = "Instagram shows this reel only to logged-in users, so no app can get it without a login. Tap \"Instagram login\" below once (any Instagram account) — then reels like this download too."
        } else if MediaResolver.isTwitter(url) && m.contains("no video") {
            hint = "No video found in this post. It may be a photo/text post, or only visible after login."
        } else if m.contains("unsupported url") {
            hint = "This link isn't supported."
        } else {
            hint = "Download failed. Try again later."
        }
        return hint + "\n\n" + String(raw.prefix(300))
    }

    // MARK: - Mac engine

    #if os(macOS)
    private func prepareEngine() {
        preparing = true
        engineTask = Task {
            defer { Task { @MainActor in self.preparing = false } }
            try await MacEngine.shared.prepare(
                status: { s in Task { @MainActor in if !self.busy { self.status = s } } },
                log: { l in Task { @MainActor in self.append(l) } })
            await MainActor.run { if !self.busy { self.status = "Ready. Paste or share a video link." } }
        }
    }

    func updateEngine() {
        guard !busy else { return }
        status = "Updating the download engine…"
        Task {
            let r = await MacEngine.shared.update(log: { l in Task { @MainActor in self.append(l) } })
            self.status = "Engine: \(r)"
        }
    }

    private func runYtDlp(_ url: String, tmp: URL, simple: Bool, extractorArgs: String?, cookies: URL? = nil) async throws {
        if let t = engineTask {
            do { try await t.value } catch {
                append("[VidSaver] engine setup problem: \(error.localizedDescription)")
                prepareEngine()
                try await engineTask?.value
            }
        }
        let e = MacEngine.shared
        let hasFF = e.ffmpeg != nil
        var a = [url, "--no-playlist", "--no-mtime", "--newline", "--color", "never",
                 "-o", tmp.path + "/%(title).80B [%(id)s].%(ext)s"]
        if let ff = e.ffmpeg { a += ["--ffmpeg-location", ff] }
        if !simple {
            if FileManager.default.isExecutableFile(atPath: e.deno.path) { a += ["--js-runtimes", "deno:\(e.deno.path)"] }
            a += ["--remote-components", "ejs:github"]
            if MediaResolver.isThreads(url) { a += ["--plugin-dirs", e.pluginRoot.path] }
        }
        if kind == .audio {
            if hasFF {
                a += ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", audioQuality > 0 ? "\(audioQuality)K" : "0"]
            } else {
                a += ["-f", "ba[ext=m4a]/ba/b"]
            }
        } else if simple {
            a += ["-f", hasFF ? "bv*+ba/b" : "b"]
        } else if videoQuality > 0 {
            a += ["-f", hasFF ? "bv*+ba/b" : "b", "-S", "res:\(videoQuality),ext:mp4:m4a"]
            if hasFF { a += ["--merge-output-format", "mp4"] }
        } else if hasFF {
            a += ["-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b", "--merge-output-format", "mp4"]
        } else {
            a += ["-f", "b[ext=mp4]/b"]
        }
        if let ea = extractorArgs { a += ["--extractor-args", ea] }
        if let c = cookies { a += ["--cookies", c.path] }

        try await e.run(a) { [weak self] line in
            Task { @MainActor in self?.handle(line) }
        }
    }

    private func handle(_ line: String) {
        append(line)
        if line.contains("[Merger]") || line.contains("[ExtractAudio]") {
            status = "Processing file…"
            progress = nil
        } else if line.hasPrefix("[download]"), let pct = Text2.first(#"\[download\]\s+([\d.]+)%"#, in: line), let p = Double(pct) {
            progress = p / 100
            let eta = Text2.first(#"ETA\s+(\S+)"#, in: line).map { " • \($0) left" } ?? ""
            status = "Downloading \(Int(p))%" + eta
        }
    }
    #endif
}
