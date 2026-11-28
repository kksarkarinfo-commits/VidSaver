//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//
//  Finds direct video links without yt-dlp (iPhone can't run yt-dlp; the Mac uses this as a fallback).
//

import Foundation

enum MediaResolver {

    // MARK: - URL helpers

    static func host(_ url: String) -> String {
        (URL(string: url.trimmingCharacters(in: .whitespaces))?.host ?? "").lowercased()
    }

    private static func hostIs(_ url: String, _ domains: [String]) -> Bool {
        let h = host(url)
        return domains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    static func isInstagram(_ u: String) -> Bool { hostIs(u, ["instagram.com", "instagr.am"]) }
    static func isTwitter(_ u: String) -> Bool { hostIs(u, ["x.com", "twitter.com"]) }
    static func isFacebook(_ u: String) -> Bool { hostIs(u, ["facebook.com", "fb.watch", "fb.com"]) }
    static func isTikTok(_ u: String) -> Bool { hostIs(u, ["tiktok.com"]) }
    static func isThreads(_ u: String) -> Bool { hostIs(u, ["threads.net", "threads.com"]) }
    static func isYouTube(_ u: String) -> Bool { hostIs(u, ["youtube.com", "youtu.be"]) }

    static func instagramShortcode(_ url: String) -> String? {
        Text2.first(#"instagram\.com/(?:[^/?#]+/)?(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)"#, in: url)
    }

    static func threadsCode(_ url: String) -> String? {
        Text2.first(#"threads\.(?:net|com)/@[^/]+/post/([A-Za-z0-9_-]+)"#, in: url)
    }

    static func tweetId(_ url: String) -> String? { Text2.first(#"/status(?:es)?/(\d+)"#, in: url) }

    /// Instagram shortcode -> numeric media id (same as yt-dlp's _id_to_pk). nil if it doesn't fit 64 bits.
    static func shortcodeToPk(_ shortcode: String) -> String? {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let code = shortcode.count > 28 ? String(shortcode.dropLast(28)) : shortcode
        var n: UInt64 = 0
        for c in code {
            guard let i = chars.firstIndex(of: c) else { return nil }
            let (m, o1) = n.multipliedReportingOverflow(by: 64)
            let (a, o2) = m.addingReportingOverflow(UInt64(i))
            if o1 || o2 { return nil }
            n = a
        }
        return String(n)
    }

    /// If `url` is a Facebook login page, the page it wanted to open ("next").
    static func facebookLoginNext(_ url: String) -> String? {
        guard isFacebook(url), url.contains("login"),
              let comps = URLComponents(string: url),
              let next = comps.queryItems?.first(where: { $0.name == "next" })?.value,
              next.hasPrefix("http") else { return nil }
        return next
    }

    static func isFacebookStory(_ url: String) -> Bool { isFacebook(url) && url.contains("/stories/") }

    /// Drop tracking parameters Facebook adds to share links.
    static func cleanFacebookURL(_ url: String) -> String {
        guard var c = URLComponents(string: url) else { return url }
        let keep: Set<String> = ["v", "story_fbid", "id", "fbid"]
        let items = c.queryItems?.filter { keep.contains($0.name) } ?? []
        c.queryItems = items.isEmpty ? nil : items
        c.fragment = nil
        return c.string ?? url
    }

    // MARK: - Parsers (pure)

    private static func versions(_ arr: Any?) -> [MediaVersion] {
        guard let arr = arr as? [Any] else { return [] }
        var seen = Set<String>()
        return arr.compactMap { (item: Any) -> MediaVersion? in
            guard let d = item as? [String: Any], let u = d.string("url"), u.hasPrefix("http"),
                  seen.insert(u).inserted else { return nil }
            return MediaVersion(url: u, width: d.int("width"), height: d.int("height"))
        }
    }

    /// Instagram/Threads "product" (API item or xig_polaris_media.if_not_gated_logged_out).
    static func parseInstagramProduct(_ p: [String: Any]) -> [[MediaVersion]] {
        let nodes: [[String: Any]]
        if let carousel = p.array("carousel_media") as? [[String: Any]], !carousel.isEmpty {
            nodes = carousel
        } else {
            nodes = [p]
        }
        return nodes.map { versions($0["video_versions"]) }.filter { !$0.isEmpty }
    }

    /// Older GraphQL shape: data.xdt_shortcode_media / data.shortcode_media.
    static func parseInstagramShortcodeMedia(_ m: [String: Any]) -> [[MediaVersion]] {
        var nodes: [[String: Any]] = [m]
        if let edges = m.dict("edge_sidecar_to_children")?.array("edges") as? [[String: Any]], !edges.isEmpty {
            nodes = edges.compactMap { $0.dict("node") }
        }
        return nodes.compactMap { (n: [String: Any]) -> [MediaVersion]? in
            guard let u = n.string("video_url"), u.hasPrefix("http") else { return nil }
            let d = n.dict("dimensions")
            return [MediaVersion(url: u, width: d?.int("width") ?? 0, height: d?.int("height") ?? 0)]
        }
    }

    /// Finds `"video_versions":[...]` blocks (raw JSON or JS-escaped JSON inside a page) and returns the one
    /// closest to this post's code, so related/recommended posts aren't picked.
    static func parseVideoVersionsNear(_ text: String, code: String) -> [[MediaVersion]] {
        for t in [text, Text2.unescapeJs(text)] {
            let bytes = Array(t.utf8)
            let anchors = indices(of: Array("\"code\":\"\(code)\"".utf8), in: bytes)
                + indices(of: Array("\"shortcode\":\"\(code)\"".utf8), in: bytes)
            var best: (Int, [MediaVersion])?
            for i in indices(of: Array("\"video_versions\":[".utf8), in: bytes) {
                let start = i + "\"video_versions\":".utf8.count
                guard let end = matchingBracket(bytes, start) else { continue }
                let slice = String(decoding: bytes[start...end], as: UTF8.self)
                let v = versions(Text2.json(slice))
                if v.isEmpty { continue }
                let dist = anchors.isEmpty ? i : anchors.map { abs($0 - i) }.min()!
                if best == nil || dist < best!.0 { best = (dist, v) }
            }
            if let b = best { return [b.1] }
        }
        return []
    }

    private static func indices(of needle: [UInt8], in hay: [UInt8]) -> [Int] {
        guard !needle.isEmpty, hay.count >= needle.count else { return [] }
        var out: [Int] = []
        let first = needle[0]
        var i = 0
        let last = hay.count - needle.count
        while i <= last {
            if hay[i] == first {
                var ok = true
                for j in 1..<needle.count where hay[i + j] != needle[j] { ok = false; break }
                if ok { out.append(i) }
            }
            i += 1
        }
        return out
    }

    /// Index of the bracket closing the one at `open` (skips brackets inside JSON strings).
    private static func matchingBracket(_ s: [UInt8], _ open: Int) -> Int? {
        guard open < s.count else { return nil }
        var depth = 0, inStr = false, i = open
        while i < s.count {
            let c = s[i]
            if inStr {
                if c == 0x5C { i += 1 } else if c == 0x22 { inStr = false }
            } else {
                switch c {
                case 0x22: inStr = true
                case 0x5B, 0x7B: depth += 1
                case 0x5D, 0x7D:
                    depth -= 1
                    if depth == 0 { return i }
                default: break
                }
            }
            i += 1
        }
        return nil
    }

    /// Only the og:video tag (describes THIS post; safe on a full page).
    static func parseOgVideo(_ html: String) -> [String] {
        let t = Text2.unescapeJs(html)
        let a = Text2.all(#"<meta[^>]+property=["']og:video(?::secure_url)?["'][^>]+content=["']([^"']+)["']"#, in: t)
        let b = Text2.all(#"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:video(?::secure_url)?["']"#, in: t)
        return unique((a + b).filter { $0.hasPrefix("https://") })
    }

    /// video_url / og:video / <video src> anywhere in the HTML (use only on single-post pages like embeds).
    static func parseHtmlVideoUrls(_ html: String) -> [String] {
        let t = Text2.unescapeJs(html)
        let v = Text2.all(#""video_url"\s*:\s*"(https://[^"]+)""#, in: t)
        let tags = Text2.all(#"<video[^>]+src=["'](https://[^"']+)["']"#, in: t)
        return unique((v + parseOgVideo(html) + tags).filter { $0.hasPrefix("https://") })
    }

    static func parseFxTwitter(_ json: Any?) -> [[MediaVersion]] {
        guard let root = json as? [String: Any],
              let videos = root.dict("tweet")?.dict("media")?.array("videos") as? [[String: Any]] else { return [] }
        return videos.compactMap { (v: [String: Any]) -> [MediaVersion]? in
            var list: [MediaVersion] = []
            for o in (v.array("variants") as? [[String: Any]]) ?? [] {
                guard let u = o.string("url"), u.hasPrefix("http"),
                      (o.string("content_type") ?? "").contains("mp4") || u.contains(".mp4") else { continue }
                let wh = Text2.first(#"/(\d+x\d+)/"#, in: u)?.split(separator: "x").compactMap { Int($0) } ?? []
                list.append(MediaVersion(url: u, width: wh.first ?? 0, height: wh.count > 1 ? wh[1] : 0))
            }
            if let main = v.string("url"), main.hasPrefix("http") {
                list.append(MediaVersion(url: main, width: v.int("width"), height: v.int("height")))
            }
            var seen = Set<String>()
            let out = list.filter { seen.insert($0.url).inserted }
            return out.isEmpty ? nil : out
        }
    }

    static func parseVxTwitter(_ json: Any?) -> [[MediaVersion]] {
        guard let root = json as? [String: Any], let arr = root.array("media_extended") as? [[String: Any]] else { return [] }
        return arr.compactMap { (m: [String: Any]) -> [MediaVersion]? in
            let type = m.string("type") ?? ""
            guard type == "video" || type == "gif", let u = m.string("url"), u.hasPrefix("http") else { return nil }
            let size = m.dict("size")
            return [MediaVersion(url: u, width: size?.int("width") ?? 0, height: size?.int("height") ?? 0)]
        }
    }

    /// Facebook post/reel page -> HD/SD links.
    static func parseFacebookPage(_ html: String) -> [MediaVersion] {
        let hd = [#""browser_native_hd_url":"(.*?)""#, #""playable_url_quality_hd":"(.*?)""#, #"hd_src"?:"(.*?)""#]
        let sd = [#""browser_native_sd_url":"(.*?)""#, #""playable_url":"(.*?)""#, #"sd_src"?:"(.*?)""#]
        var out: [MediaVersion] = []
        for p in hd {
            if let raw = Text2.first(p, in: html), !raw.isEmpty {
                let u = Text2.decodeJSONString(raw)
                if u.hasPrefix("http") { out.append(MediaVersion(url: u, width: 0, height: 720)); break }
            }
        }
        for p in sd {
            if let raw = Text2.first(p, in: html), !raw.isEmpty {
                let u = Text2.decodeJSONString(raw)
                if u.hasPrefix("http") { out.append(MediaVersion(url: u, width: 0, height: 360)); break }
            }
        }
        if out.isEmpty { out = parseOgVideo(html).map { MediaVersion(url: $0, width: 0, height: 0) } }
        var seen = Set<String>()
        return out.filter { seen.insert($0.url).inserted }
    }

    /// TikTok page -> video versions (from the __UNIVERSAL_DATA_FOR_REHYDRATION__ JSON).
    static func parseTikTokPage(_ html: String) -> [MediaVersion] {
        guard let raw = Text2.first(#"<script[^>]+id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>"#,
                                    in: html, options: [.dotMatchesLineSeparators]),
              let root = Text2.json(raw) as? [String: Any],
              let video = root.dict("__DEFAULT_SCOPE__")?.dict("webapp.video-detail")?
                .dict("itemInfo")?.dict("itemStruct")?.dict("video") else { return [] }
        var out: [MediaVersion] = []
        for b in (video.array("bitrateInfo") as? [[String: Any]]) ?? [] {
            if let pa = b.dict("PlayAddr"), let u = (pa.array("UrlList") as? [String])?.first, u.hasPrefix("http") {
                out.append(MediaVersion(url: u, width: pa.int("Width"), height: pa.int("Height")))
            }
        }
        for key in ["playAddr", "downloadAddr"] {
            if let u = video.string(key), u.hasPrefix("http") {
                out.append(MediaVersion(url: u, width: video.int("width"), height: video.int("height")))
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.url).inserted }
    }

    private static func unique(_ a: [String]) -> [String] {
        var seen = Set<String>()
        return a.filter { seen.insert($0).inserted }
    }

    // MARK: - Resolvers (network)

    private static let igAppID = "936619743392459"
    private static let fallbackLSD = "AVqbxe3J_YA"

    private static func lsd(from html: String) -> String? {
        Text2.first(#"\["LSD",\[\],\{"token":"([^"]+)""#, in: html)
            ?? Text2.first(#""lsd"\s*:\s*"([^"]+)""#, in: html)
    }

    /// `cookies`: Instagram login cookies from the optional in-app login (empty = logged out).
    static func resolveInstagram(_ url: String, cookies: [HTTPCookie] = [], log: @escaping (String) -> Void) async -> ResolvedMedia? {
        guard let code = instagramShortcode(url) else { return nil }
        let http = HTTPClient(seed: cookies)
        let referer = "https://www.instagram.com/p/\(code)/"
        func done(_ v: [[MediaVersion]]) -> ResolvedMedia { ResolvedMedia(site: "Instagram", id: code, videos: v, referer: referer) }

        // Logged in: Instagram's media-info API answers directly (same as yt-dlp with cookies).
        if cookies.contains(where: { $0.name == "sessionid" }), let pk = shortcodeToPk(code) {
            var h = ["X-IG-App-ID": igAppID, "X-ASBD-ID": "359341", "X-IG-WWW-Claim": "0",
                     "Origin": "https://www.instagram.com", "Referer": referer, "Accept": "*/*",
                     "X-Requested-With": "XMLHttpRequest"]
            if let csrf = http.cookie("csrftoken") { h["X-CSRFToken"] = csrf }
            if let r = try? await http.get("https://www.instagram.com/api/v1/media/\(pk)/info/", ua: HTTPClient.desktopUA, headers: h) {
                let item = ((Text2.json(r.body) as? [String: Any])?.array("items") as? [[String: Any]])?.first
                let v = item.map(parseInstagramProduct) ?? []
                log("[VidSaver] logged-in api: HTTP \(r.status), videos=\(v.count)")
                if !v.isEmpty { return done(v) }
            }
        }

        log("[VidSaver] Instagram \(code): opening post page")
        var lsdToken: String?
        if let page = try? await http.get(referer, ua: HTTPClient.desktopUA, headers: ["Accept": "text/html"]) {
            log("[VidSaver] page: HTTP \(page.status), \(page.body.count) chars")
            let v = parseVideoVersionsNear(page.body, code: code)
            if !v.isEmpty { log("[VidSaver] found video_versions in page"); return done(v) }
            let og = parseOgVideo(page.body)
            if !og.isEmpty { log("[VidSaver] found og:video"); return done(og.map { [MediaVersion(url: $0, width: 0, height: 0)] }) }
            lsdToken = lsd(from: page.body)
        }
        let token = lsdToken ?? fallbackLSD
        var headers = ["X-IG-App-ID": igAppID, "X-ASBD-ID": "359341", "X-IG-WWW-Claim": "0",
                       "Origin": "https://www.instagram.com", "Referer": referer, "Accept": "*/*",
                       "X-Requested-With": "XMLHttpRequest", "X-FB-LSD": token]
        if let csrf = http.cookie("csrftoken") { headers["X-CSRFToken"] = csrf }

        // 1) Logged-out GraphQL query yt-dlp uses (via Apple's TLS, which Instagram accepts).
        if let pk = shortcodeToPk(code) {
            var h = headers
            h["X-FB-Friendly-Name"] = "PolarisLoggedOutDesktopWWWPostRootContentQuery"
            if let r = try? await http.post("https://www.instagram.com/api/graphql", ua: HTTPClient.desktopUA, headers: h, form: [
                ("lsd", token), ("fb_api_caller_class", "RelayModern"),
                ("fb_api_req_friendly_name", "PolarisLoggedOutDesktopWWWPostRootContentQuery"),
                ("server_timestamps", "true"), ("variables", "{\"media_id\":\"\(pk)\"}"), ("doc_id", "27130156389949648"),
            ]) {
                let p = ((Text2.json(r.body) as? [String: Any])?.dict("data")?.dict("xig_polaris_media"))?.dict("if_not_gated_logged_out")
                let v = p.map(parseInstagramProduct) ?? []
                log("[VidSaver] graphql #1: HTTP \(r.status), videos=\(v.count)")
                if !v.isEmpty { return done(v) }
            }
        }
        // 2) The "shortcode" GraphQL query many web downloaders use.
        let vars = "{\"shortcode\":\"\(code)\",\"fetch_tagged_user_count\":null,\"hoisted_comment_id\":null,\"hoisted_reply_id\":null}"
        for docId in ["8845758582119845", "10015901848480474"] {
            var h = headers
            h["X-FB-Friendly-Name"] = "PolarisPostActionLoadPostQueryQuery"
            if let r = try? await http.post("https://www.instagram.com/graphql/query", ua: HTTPClient.desktopUA, headers: h, form: [
                ("av", "0"), ("__d", "www"), ("__user", "0"), ("__a", "1"), ("__comet_req", "7"), ("lsd", token),
                ("jazoest", "2957"), ("fb_api_caller_class", "RelayModern"),
                ("fb_api_req_friendly_name", "PolarisPostActionLoadPostQueryQuery"),
                ("variables", vars), ("server_timestamps", "true"), ("doc_id", docId),
            ]) {
                let data = (Text2.json(r.body) as? [String: Any])?.dict("data")
                let m = data?.dict("xdt_shortcode_media") ?? data?.dict("shortcode_media")
                let v = m.map(parseInstagramShortcodeMedia) ?? []
                log("[VidSaver] graphql #2 (\(docId)): HTTP \(r.status), videos=\(v.count)")
                if !v.isEmpty { return done(v) }
            }
        }
        // 3) Public embed page.
        for embed in ["https://www.instagram.com/p/\(code)/embed/captioned/", "https://www.instagram.com/p/\(code)/embed/"] {
            if let r = try? await http.get(embed, ua: HTTPClient.mobileUA, headers: ["Accept": "text/html", "Referer": "https://www.google.com/"]) {
                let urls = parseHtmlVideoUrls(r.body)
                log("[VidSaver] embed: HTTP \(r.status), videos=\(urls.count)")
                if !urls.isEmpty { return done(urls.map { [MediaVersion(url: $0, width: 0, height: 0)] }) }
            }
        }
        return nil
    }

    static func resolveThreads(_ url: String, log: @escaping (String) -> Void) async -> ResolvedMedia? {
        guard let code = threadsCode(url) else { return nil }
        let http = HTTPClient()
        for ua in [HTTPClient.desktopUA, "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"] {
            guard let r = try? await http.get(url, ua: ua, headers: ["Accept": "text/html"]) else { continue }
            var v = parseVideoVersionsNear(r.body, code: code)
            if v.isEmpty { v = parseOgVideo(r.body).map { [MediaVersion(url: $0, width: 0, height: 0)] } }
            log("[VidSaver] threads page: HTTP \(r.status), videos=\(v.count)")
            if !v.isEmpty { return ResolvedMedia(site: "Threads", id: code, videos: v, referer: "https://www.threads.com/") }
        }
        return nil
    }

    static func resolveTwitter(_ url: String, log: @escaping (String) -> Void) async -> ResolvedMedia? {
        guard let id = tweetId(url) else { return nil }
        let http = HTTPClient()
        let ref = "https://x.com/i/status/\(id)"
        if let r = try? await http.get("https://api.fxtwitter.com/status/\(id)", ua: HTTPClient.mobileUA, headers: ["Accept": "application/json"]) {
            let v = parseFxTwitter(Text2.json(r.body))
            log("[VidSaver] fxtwitter: HTTP \(r.status), videos=\(v.count)")
            if !v.isEmpty { return ResolvedMedia(site: "X", id: id, videos: v, referer: ref) }
        }
        if let r = try? await http.get("https://api.vxtwitter.com/Twitter/status/\(id)", ua: HTTPClient.mobileUA, headers: ["Accept": "application/json"]) {
            let v = parseVxTwitter(Text2.json(r.body))
            log("[VidSaver] vxtwitter: HTTP \(r.status), videos=\(v.count)")
            if !v.isEmpty { return ResolvedMedia(site: "X", id: id, videos: v, referer: ref) }
        }
        return nil
    }

    /// Facebook share link (facebook.com/share/..., fb.watch) -> the real post link.
    static func resolveFacebookLink(_ url: String, log: @escaping (String) -> Void) async -> String {
        if let next = facebookLoginNext(url) { return cleanFacebookURL(next) }
        let needs = host(url).hasSuffix("fb.watch") || url.contains("facebook.com/share/")
        guard needs else { return url }
        let http = HTTPClient()
        var current = url
        for _ in 0..<6 {
            guard let r = try? await http.get(current, ua: HTTPClient.mobileUA, headers: ["Accept": "text/html"], followRedirects: false),
                  let loc = r.location else { break }
            if let next = facebookLoginNext(loc) {
                let clean = cleanFacebookURL(next)
                log("[VidSaver] facebook share link -> \(clean)")
                return clean
            }
            if loc.contains("/login") { break }
            current = loc
        }
        log("[VidSaver] facebook link -> \(current)")
        return current
    }

    static func resolveFacebook(_ url: String, log: @escaping (String) -> Void) async throws -> ResolvedMedia? {
        let target = await resolveFacebookLink(url, log: log)
        if isFacebookStory(target) { throw VSError(storyMessage) }
        let http = HTTPClient()
        for ua in [HTTPClient.desktopUA, HTTPClient.mobileUA] {
            guard let r = try? await http.get(target, ua: ua, headers: ["Accept": "text/html", "Sec-Fetch-Mode": "navigate"]) else { continue }
            if let finalURL = r.url?.absoluteString, isFacebookStory(finalURL) || finalURL.contains("/login") {
                log("[VidSaver] facebook asked for login (\(finalURL.prefix(60))…)")
            }
            let v = parseFacebookPage(r.body)
            log("[VidSaver] facebook page: HTTP \(r.status), versions=\(v.count)")
            if !v.isEmpty {
                let id = Text2.first(#"(?:videos|reel|v=|watch/\?v=)/?(\d+)"#, in: target) ?? "video"
                return ResolvedMedia(site: "Facebook", id: id, videos: [v], referer: "https://www.facebook.com/")
            }
        }
        return nil
    }

    static let storyMessage = "Facebook Stories are only visible to logged-in friends, so they can't be downloaded."

    static func resolveTikTok(_ url: String, log: @escaping (String) -> Void) async -> ResolvedMedia? {
        let http = HTTPClient()
        var pageURL = url
        // Short links (vm.tiktok.com / vt.tiktok.com / tiktok.com/t/...) redirect to the real video page.
        if !url.contains("/video/") {
            if let r = try? await http.get(url, ua: HTTPClient.desktopUA), let finalURL = r.url?.absoluteString { pageURL = finalURL }
        }
        guard let r = try? await http.get(pageURL, ua: HTTPClient.desktopUA, headers: ["Accept": "text/html"]) else { return nil }
        let v = parseTikTokPage(r.body)
        log("[VidSaver] tiktok page: HTTP \(r.status), versions=\(v.count)")
        guard !v.isEmpty else { return nil }
        let id = Text2.first(#"/video/(\d+)"#, in: pageURL) ?? "video"
        var media = ResolvedMedia(site: "TikTok", id: id, videos: [v], referer: "https://www.tiktok.com/")
        // TikTok's video CDN wants the same cookies the page set.
        if let c = http.cookieHeader(for: "https://www.tiktok.com/") { media.headers["Cookie"] = c }
        media.headers["User-Agent"] = HTTPClient.desktopUA
        return media
    }
}
