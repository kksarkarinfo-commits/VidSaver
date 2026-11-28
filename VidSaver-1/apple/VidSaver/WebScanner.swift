//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//
//  Opens a page in a hidden WKWebView (Safari's engine, so sites treat it like a normal browser),
//  then looks for the video in the page HTML, in <video> tags and in JSON the page's own scripts download.
//

import Foundation
import WebKit
#if os(iOS)
import UIKit
#endif

@MainActor
final class WebScanner: NSObject, WKNavigationDelegate {

    /// Runs before the page's scripts: copies fetch/XHR responses that mention a video into window.__vs.
    private static let hookJS = """
    (function(){
      if (window.__vsHooked) return; window.__vsHooked = true; window.__vs = [];
      function keep(t){ try{ if(t && (t.indexOf('video_versions')>=0 || t.indexOf('video_url')>=0 || t.indexOf('playable_url')>=0) && window.__vs.length<30) window.__vs.push(t.length>800000? t.substring(0,800000): t);}catch(e){} }
      var of = window.fetch;
      if (of) window.fetch = function(){ return of.apply(this, arguments).then(function(r){ try{ r.clone().text().then(keep).catch(function(){}); }catch(e){} return r; }); };
      var os = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(){ this.addEventListener('load', function(){ try{ if(!this.responseType || this.responseType==='text') keep(this.responseText); }catch(e){} }); return os.apply(this, arguments); };
    })();
    """

    private static let scanJS = """
    (function(){
      try {
        var vids = [];
        document.querySelectorAll('video').forEach(function(v){ var s = v.currentSrc || v.src; if (s && s.indexOf('http')===0) vids.push(s); });
        var html = document.documentElement ? document.documentElement.outerHTML : '';
        if (html.length > 4000000) html = html.substring(0, 4000000);
        return JSON.stringify({ url: location.href, html: html, videos: vids, net: (window.__vs || []) });
      } catch (e) { return JSON.stringify({ url: location.href, html: '', videos: [], net: [] }); }
    })();
    """

    /// Instagram / Threads: post page, then the embed page.
    static func instagramLike(code: String, pages: [String], log: @escaping (String) -> Void) async -> [[MediaVersion]] {
        for page in pages {
            log("[VidSaver] browser: opening \(page)")
            let isEmbed = page.contains("/embed")
            let found = await WebScanner().scan(page, seconds: 16) { parse($0, code: code, isEmbed: isEmbed) }
            if !found.isEmpty { log("[VidSaver] browser: found \(found.count) video(s)"); return found }
            log("[VidSaver] browser: no video on page")
        }
        return []
    }

    /// Any other site: whatever <video> or og:video the page shows.
    static func generic(_ url: String, log: @escaping (String) -> Void) async -> [[MediaVersion]] {
        log("[VidSaver] browser: opening \(url)")
        let found = await WebScanner().scan(url, seconds: 16) { parse($0, code: nil, isEmbed: true) }
        log("[VidSaver] browser: \(found.isEmpty ? "no video on page" : "found \(found.count) video(s)")")
        return found
    }

    /// Parses one scan result (public for testing).
    nonisolated static func parse(_ json: String, code: String?, isEmbed: Bool) -> [[MediaVersion]] {
        guard let o = Text2.json(json) as? [String: Any] else { return [] }
        if let code = code {
            for item in (o.array("net") as? [String]) ?? [] {
                let v = MediaResolver.parseVideoVersionsNear(item, code: code)
                if !v.isEmpty { return v }
            }
        }
        let html = o.string("html") ?? ""
        if let code = code {
            let v = MediaResolver.parseVideoVersionsNear(html, code: code)
            if !v.isEmpty { return v }
        }
        let direct = ((o.array("videos") as? [String]) ?? []).filter { $0.hasPrefix("https://") && !$0.contains("blob:") }
        if !direct.isEmpty { return Array(Set(direct)).map { [MediaVersion(url: $0, width: 0, height: 0)] } }
        let urls = isEmbed ? MediaResolver.parseHtmlVideoUrls(html) : MediaResolver.parseOgVideo(html)
        return urls.map { [MediaVersion(url: $0, width: 0, height: 0)] }
    }

    // MARK: - WebView plumbing

    private var web: WKWebView?

    private func scan(_ url: String, seconds: Int, parse: @escaping (String) -> [[MediaVersion]]) async -> [[MediaVersion]] {
        guard let u = URL(string: url) else { return [] }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.userContentController.addUserScript(
            WKUserScript(source: Self.hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        #if os(iOS)
        web.customUserAgent = HTTPClient.mobileUA
        // Pages run their scripts more reliably when the web view is in a window; keep it invisible.
        if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) {
            web.alpha = 0.01
            web.isUserInteractionEnabled = false
            window.insertSubview(web, at: 0)
        }
        #else
        web.customUserAgent = HTTPClient.desktopUA
        #endif
        web.navigationDelegate = self
        self.web = web
        defer {
            web.stopLoading()
            web.removeFromSuperview()
            self.web = nil
        }
        web.load(URLRequest(url: u))

        for i in 0..<seconds {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { break }
            if i < 2 { continue }
            if let s = await evaluate(web, Self.scanJS) {
                let found = parse(s)
                if !found.isEmpty { return found }
            }
        }
        return []
    }

    private func evaluate(_ web: WKWebView, _ js: String) async -> String? {
        await withCheckedContinuation { cont in
            web.evaluateJavaScript(js) { result, _ in cont.resume(returning: result as? String) }
        }
    }
}
