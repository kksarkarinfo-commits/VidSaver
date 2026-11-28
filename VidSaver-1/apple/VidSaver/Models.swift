//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//

import Foundation

/// One downloadable file (a single quality version of one video).
struct MediaVersion: Hashable {
    let url: String
    let width: Int
    let height: Int

    /// "Resolution" the way people mean it: the short side (1080 for both 1920x1080 and 1080x1920).
    var res: Int { (width > 0 && height > 0) ? min(width, height) : max(width, height) }
}

/// Videos found in a post. Each inner array = the quality versions of one video (a carousel can have several).
struct ResolvedMedia {
    let site: String
    let id: String
    let videos: [[MediaVersion]]
    let referer: String
    var headers: [String: String] = [:]
}

enum MediaKind: String, CaseIterable, Identifiable {
    case video, audio
    var id: String { rawValue }
}

struct QualityChoice: Hashable, Identifiable {
    let value: Int      // 0 = Auto
    let label: String
    var id: Int { value }
}

enum Quality {
    static let video: [QualityChoice] = [
        .init(value: 0, label: "Auto"),
        .init(value: 2160, label: "2160p (4K)"),
        .init(value: 1440, label: "1440p"),
        .init(value: 1080, label: "1080p (Full HD)"),
        .init(value: 720, label: "720p (HD)"),
        .init(value: 480, label: "480p"),
        .init(value: 360, label: "360p"),
        .init(value: 240, label: "240p"),
    ]

    #if os(macOS)
    static let audio: [QualityChoice] = [
        .init(value: 0, label: "Auto"),
        .init(value: 320, label: "320 kbps"),
        .init(value: 256, label: "256 kbps"),
        .init(value: 192, label: "192 kbps"),
        .init(value: 128, label: "128 kbps"),
    ]
    #else
    /// iPhone saves audio as M4A (AAC); iOS can't encode MP3.
    static let audio: [QualityChoice] = [.init(value: 0, label: "Auto (M4A)")]
    #endif

    /// Auto (0) = the best the link has; otherwise the best not above `maxRes`.
    static func pick(_ versions: [MediaVersion], maxRes: Int) -> MediaVersion? {
        guard !versions.isEmpty else { return nil }
        let sorted = versions.sorted { a, b in
            a.res != b.res ? a.res < b.res : a.width * a.height < b.width * b.height
        }
        if maxRes <= 0 { return sorted.last }
        return sorted.last(where: { $0.res > 0 && $0.res <= maxRes }) ?? sorted.first
    }
}

struct VSError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Small text helpers (NSRegularExpression, works on iOS 16 / macOS 13)

enum Text2 {
    static func first(_ pattern: String, in s: String, group: Int = 1,
                      options: NSRegularExpression.Options = []) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range), m.numberOfRanges > group,
              let r = Range(m.range(at: group), in: s) else { return nil }
        return String(s[r])
    }

    static func all(_ pattern: String, in s: String, group: Int = 1,
                    options: NSRegularExpression.Options = []) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let range = NSRange(s.startIndex..., in: s)
        return re.matches(in: s, range: range).compactMap { (m: NSTextCheckingResult) -> String? in
            guard m.numberOfRanges > group, let r = Range(m.range(at: group), in: s) else { return nil }
            return String(s[r])
        }
    }

    /// First http(s) link inside any text (shared text often has extra words around the link).
    static func extractURL(_ text: String) -> String? {
        guard let u = first(#"https?://\S+"#, in: text, group: 0) else { return nil }
        return u.trimmingCharacters(in: CharacterSet(charactersIn: ".,)]\"'"))
    }

    /// Undo JavaScript / HTML escaping seen inside web pages.
    static func unescapeJs(_ s: String) -> String {
        s.replacingOccurrences(of: "\\\\/", with: "/")
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\\\u0026", with: "&")
            .replacingOccurrences(of: "\\u0026", with: "&")
            .replacingOccurrences(of: "\\\\\"", with: "\"")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Decode a JSON string body (the part between the quotes), e.g. from "playable_url":"...".
    static func decodeJSONString(_ raw: String) -> String {
        if let data = "\"\(raw)\"".data(using: .utf8),
           let s = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String {
            return s
        }
        return unescapeJs(raw)
    }

    static func json(_ s: String) -> Any? {
        guard let d = s.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
    }
}

extension Dictionary where Key == String, Value == Any {
    func dict(_ k: String) -> [String: Any]? { self[k] as? [String: Any] }
    func array(_ k: String) -> [Any]? { self[k] as? [Any] }
    func string(_ k: String) -> String? { self[k] as? String }
    func int(_ k: String) -> Int { (self[k] as? NSNumber)?.intValue ?? (self[k] as? Int) ?? 0 }
}
