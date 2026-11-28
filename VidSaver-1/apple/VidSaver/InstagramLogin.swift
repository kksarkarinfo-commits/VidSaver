//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//
//  Optional Instagram login (only offered when Instagram refuses a reel to logged-out users).
//  The login lives in the app's WebKit cookie store on this device only.
//

import SwiftUI
import WebKit
import Combine

@MainActor
enum IgSession {
    static func cookies() async -> [HTTPCookie] {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return all.filter { $0.domain.hasSuffix("instagram.com") }
    }

    static func isLoggedIn() async -> Bool {
        await cookies().contains { $0.name == "sessionid" && !$0.value.isEmpty }
    }

    /// Netscape cookies.txt for yt-dlp (Mac), or nil when not logged in.
    static func cookiesFile() async -> URL? {
        let list = await cookies()
        guard list.contains(where: { $0.name == "sessionid" }) else { return nil }
        let expiry = Int(Date().timeIntervalSince1970) + 30 * 24 * 3600
        let lines = list.map { c -> String in
            let domain = c.domain.hasPrefix(".") ? c.domain : "." + c.domain
            let prefix = c.isHTTPOnly ? "#HttpOnly_" : ""
            let exp = c.expiresDate.map { Int($0.timeIntervalSince1970) } ?? expiry
            return "\(prefix)\(domain)\tTRUE\t\(c.path)\t\(c.isSecure ? "TRUE" : "FALSE")\t\(exp)\t\(c.name)\t\(c.value)"
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("vs_ig_cookies.txt")
        try? ("# Netscape HTTP Cookie File\n" + lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}

/// Sheet with Instagram's login page. Closes by itself once logged in.
struct InstagramLoginView: View {
    let onDone: (Bool) -> Void
    @State private var finished = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(onDone: @escaping (Bool) -> Void) { self.onDone = onDone }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Instagram login").font(.headline)
                Spacer()
                Button("Done") { Task { finish(await IgSession.isLoggedIn()) } }
            }
            .padding()
            LoginWebView(url: URL(string: "https://www.instagram.com/accounts/login/")!)
        }
        .onReceive(timer) { _ in
            Task { if await IgSession.isLoggedIn() { finish(true) } }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 640)
        #endif
    }

    private func finish(_ ok: Bool) {
        guard !finished else { return }
        finished = true
        onDone(ok)
    }
}

private func loginConfiguration() -> WKWebViewConfiguration {
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .default()
    return cfg
}

#if os(iOS)
struct LoginWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: loginConfiguration())
        w.customUserAgent = HTTPClient.mobileUA
        w.load(URLRequest(url: url))
        return w
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#else
struct LoginWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView(frame: .zero, configuration: loginConfiguration())
        w.customUserAgent = HTTPClient.desktopUA
        w.load(URLRequest(url: url))
        return w
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#endif
