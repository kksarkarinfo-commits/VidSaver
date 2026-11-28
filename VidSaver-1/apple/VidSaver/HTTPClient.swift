//
//  VidSaver
//  Copyright © 2026 KKsarkar. All rights reserved.
//

import Foundation

/// Tiny HTTP client with its own cookie jar. Uses Apple's networking (Apple TLS), so sites see a normal Apple device.
final class HTTPClient: NSObject, URLSessionTaskDelegate {

    static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"
    static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"

    struct Response {
        let status: Int
        let body: String
        let url: URL?
        let location: String?
    }

    let cookieStore: HTTPCookieStorage
    private var follow: URLSession!
    private var noFollow: URLSession!

    init(seed: [HTTPCookie] = []) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        cookieStore = cfg.httpCookieStorage ?? HTTPCookieStorage.shared
        super.init()
        seed.forEach { cookieStore.setCookie($0) }
        follow = URLSession(configuration: cfg)
        let cfg2 = URLSessionConfiguration.ephemeral
        cfg2.timeoutIntervalForRequest = 20
        cfg2.httpCookieStorage = cookieStore
        cfg2.httpCookieAcceptPolicy = .always
        noFollow = URLSession(configuration: cfg2, delegate: self, delegateQueue: nil)
    }

    // Block redirects on the "noFollow" session so we can read the Location header.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func get(_ url: String, ua: String, headers: [String: String] = [:], followRedirects: Bool = true) async throws -> Response {
        guard let u = URL(string: url) else { throw VSError("Bad link") }
        var req = URLRequest(url: u)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        return try await send(req, followRedirects: followRedirects)
    }

    func post(_ url: String, ua: String, headers: [String: String] = [:], form: [(String, String)]) async throws -> Response {
        guard let u = URL(string: url) else { throw VSError("Bad link") }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        req.httpBody = form.map { "\(Self.enc($0.0))=\(Self.enc($0.1))" }.joined(separator: "&").data(using: .utf8)
        return try await send(req, followRedirects: false)
    }

    private func send(_ req: URLRequest, followRedirects: Bool) async throws -> Response {
        let (data, resp) = try await (followRedirects ? follow : noFollow).data(for: req)
        let http = resp as? HTTPURLResponse
        let body = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var location: String?
        if let loc = http?.value(forHTTPHeaderField: "Location") {
            location = URL(string: loc, relativeTo: req.url)?.absoluteString ?? loc
        }
        return Response(status: http?.statusCode ?? 0, body: body, url: http?.url, location: location)
    }

    func cookie(_ name: String) -> String? {
        cookieStore.cookies?.first(where: { $0.name == name })?.value
    }

    /// "a=b; c=d" for a site, used when a CDN download needs the same cookies.
    func cookieHeader(for url: String) -> String? {
        guard let u = URL(string: url), let list = cookieStore.cookies(for: u), !list.isEmpty else { return nil }
        return list.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func enc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}
