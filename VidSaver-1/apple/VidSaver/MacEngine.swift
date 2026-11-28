//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//
//  Mac only: runs yt-dlp (same engine as the Android app) with deno (YouTube's JavaScript) and ffmpeg.
//  The tools are downloaded on first launch into ~/Library/Application Support/VidSaver/bin.
//

#if os(macOS)
import Foundation

final class MacEngine {

    static let shared = MacEngine()

    let bin: URL
    let pluginRoot: URL
    private(set) var ffmpeg: String?
    private(set) var ready = false
    private var current: Process?

    var ytdlp: URL { bin.appendingPathComponent("yt-dlp") }
    var deno: URL { bin.appendingPathComponent("deno") }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VidSaver", isDirectory: true)
        bin = support.appendingPathComponent("bin", isDirectory: true)
        pluginRoot = support.appendingPathComponent("plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    // MARK: - Setup

    /// Makes sure yt-dlp, deno and ffmpeg are present; updates yt-dlp once a day.
    func prepare(status: @escaping (String) -> Void, log: @escaping (String) -> Void) async throws {
        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: ytdlp.path) {
            status("Setting up the download engine (first time only)…")
            try await fetch("https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos", to: ytdlp, log: log)
        }
        if !fm.isExecutableFile(atPath: deno.path) {
            status("Setting up YouTube support (first time only)…")
            #if arch(arm64)
            let denoZip = "https://github.com/denoland/deno/releases/latest/download/deno-aarch64-apple-darwin.zip"
            #else
            let denoZip = "https://github.com/denoland/deno/releases/latest/download/deno-x86_64-apple-darwin.zip"
            #endif
            do { try await fetchZipped(denoZip, binary: "deno", log: log) } catch { log("[VidSaver] deno setup failed: \(error.localizedDescription)") }
        }
        if ffmpeg == nil { ffmpeg = await findOrFetchFFmpeg(status: status, log: log) }
        installThreadsPlugin()

        let key = "ytdlp_last_update"
        let last = UserDefaults.standard.double(forKey: key)
        if Date().timeIntervalSince1970 - last > 24 * 3600 {
            status("Updating the download engine…")
            _ = try? await run(["-U"], onLine: { log($0) })
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        }
        ready = true
    }

    func update(log: @escaping (String) -> Void) async -> String {
        let r = try? await run(["-U"], onLine: { log($0) })
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "ytdlp_last_update")
        return (r?.output.split(separator: "\n").last.map { String($0) }) ?? "Done"
    }

    func version() async -> String? {
        guard let r = try? await run(["--version"], onLine: { _ in }) else { return nil }
        return r.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last.map { String($0) }
    }

    private func fetch(_ url: String, to dest: URL, log: @escaping (String) -> Void) async throws {
        log("[VidSaver] downloading \(url)")
        let (tmp, resp) = try await URLSession.shared.download(from: URL(string: url)!)
        guard (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { throw VSError("Download failed: \(url)") }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        makeExecutable(dest)
    }

    private func fetchZipped(_ url: String, binary: String, log: @escaping (String) -> Void) async throws {
        let zip = bin.appendingPathComponent("\(binary).zip")
        try await fetch(url, to: zip, log: log)
        let out = bin.appendingPathComponent("\(binary)-unzip", isDirectory: true)
        try? FileManager.default.removeItem(at: out)
        _ = try await exec("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
        try? FileManager.default.removeItem(at: zip)
        let found = FileManager.default.enumerator(at: out, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.first { $0.lastPathComponent == binary }
        guard let file = found else { throw VSError("\(binary) not found in download") }
        let dest = bin.appendingPathComponent(binary)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: file, to: dest)
        try? FileManager.default.removeItem(at: out)
        makeExecutable(dest)
    }

    private func makeExecutable(_ file: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/xattr"), arguments: ["-c", file.path])
    }

    /// Homebrew ffmpeg if installed, else ours, else download one. nil = not available (app still works, but
    /// video/audio can't be merged or converted to MP3).
    private func findOrFetchFFmpeg(status: @escaping (String) -> Void, log: @escaping (String) -> Void) async -> String? {
        let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", bin.appendingPathComponent("ffmpeg").path]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) {
            if (try? await exec(c, ["-version"]))?.code == 0 { return c }
        }
        status("Setting up the video converter (first time only)…")
        #if arch(arm64)
        let sources = ["https://ffmpeg.martin-riedl.de/redirect/latest/macos/arm64/release/ffmpeg.zip",
                       "https://evermeet.cx/ffmpeg/getrelease/zip"]
        #else
        let sources = ["https://ffmpeg.martin-riedl.de/redirect/latest/macos/amd64/release/ffmpeg.zip",
                       "https://evermeet.cx/ffmpeg/getrelease/zip"]
        #endif
        for s in sources {
            do {
                try await fetchZipped(s, binary: "ffmpeg", log: log)
                let path = bin.appendingPathComponent("ffmpeg").path
                if (try? await exec(path, ["-version"]))?.code == 0 { return path }
            } catch {
                log("[VidSaver] ffmpeg from \(s) failed: \(error.localizedDescription)")
            }
        }
        log("[VidSaver] ffmpeg not available — install with Homebrew (brew install ffmpeg) for best quality")
        return nil
    }

    /// yt-dlp has no Threads extractor; the bundled public-domain plugin adds one.
    private func installThreadsPlugin() {
        guard let src = Bundle.main.url(forResource: "threads", withExtension: "py") else { return }
        let dir = pluginRoot.appendingPathComponent("vidsaver/yt_dlp_plugins/extractor", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("threads.py")
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: src, to: dest)
    }

    // MARK: - Running yt-dlp

    struct ExecResult {
        let code: Int32
        let output: String
        let errors: String
    }

    /// Runs yt-dlp; each output line goes to `onLine` (for progress). Throws with yt-dlp's error text.
    @discardableResult
    func run(_ args: [String], onLine: @escaping (String) -> Void) async throws -> ExecResult {
        let r = try await exec(ytdlp.path, args, onLine: onLine, track: true)
        if r.code != 0 {
            let err = r.errors.split(separator: "\n").map { String($0) }.filter { $0.contains("ERROR") }.last
                ?? r.errors.split(separator: "\n").last.map { String($0) } ?? "yt-dlp failed (\(r.code))"
            throw VSError(err)
        }
        return r
    }

    func cancel() { current?.terminate() }

    /// Video/audio file -> MP3 with ffmpeg. kbps 0 = best VBR quality.
    func convertToMP3(_ input: URL, _ output: URL, kbps: Int) async throws {
        guard let ff = ffmpeg else { throw VSError("ffmpeg not available") }
        let quality = kbps > 0 ? ["-b:a", "\(kbps)k"] : ["-q:a", "0"]
        let r = try await exec(ff, ["-y", "-i", input.path, "-vn", "-codec:a", "libmp3lame"] + quality + [output.path], track: true)
        if r.code != 0 { throw VSError("MP3 conversion failed") }
    }

    private func exec(_ path: String, _ args: [String], onLine: ((String) -> Void)? = nil, track: Bool = false) async throws -> ExecResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(bin.path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err

        let collector = LineCollector(onLine: onLine)
        out.fileHandleForReading.readabilityHandler = { h in collector.add(h.availableData, isError: false) }
        err.fileHandleForReading.readabilityHandler = { h in collector.add(h.availableData, isError: true) }

        if track { current = p }
        defer { if track { current = nil } }

        return try await withCheckedThrowingContinuation { cont in
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                collector.add(out.fileHandleForReading.readDataToEndOfFile(), isError: false)
                collector.add(err.fileHandleForReading.readDataToEndOfFile(), isError: true)
                cont.resume(returning: ExecResult(code: proc.terminationStatus, output: collector.output, errors: collector.errors))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}

/// Collects process output and reports complete lines.
private final class LineCollector {
    private let lock = NSLock()
    private var pending = ""
    private(set) var output = ""
    private(set) var errors = ""
    private let onLine: ((String) -> Void)?

    init(onLine: ((String) -> Void)?) { self.onLine = onLine }

    func add(_ data: Data, isError: Bool) {
        guard !data.isEmpty else { return }
        let text = String(decoding: data, as: UTF8.self)
        lock.lock()
        if isError { errors += text } else { output += text }
        pending += text
        var lines: [String] = []
        while let r = pending.rangeOfCharacter(from: CharacterSet(charactersIn: "\n\r")) {
            let line = String(pending[..<r.lowerBound])
            pending = String(pending[r.upperBound...])
            if !line.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(line) }
        }
        lock.unlock()
        lines.forEach { onLine?($0) }
    }
}
#endif
