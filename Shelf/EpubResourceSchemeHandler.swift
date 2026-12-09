import Foundation
import WebKit

/// Serves EPUB `book-resources` through a custom scheme so images stay in a
/// session memory cache after the first load.
final class EpubResourceSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "shelf-epub"

    private let cache: NSCache<NSURL, CacheEntry>
    private let transportScheme: String
    private let loader: (URL) async throws -> (Data, String?)

    init(
        cache: NSCache<NSURL, CacheEntry>,
        transportScheme: String,
        loader: @escaping (URL) async throws -> (Data, String?)
    ) {
        self.cache = cache
        self.transportScheme = transportScheme == "http" ? "http" : "https"
        self.loader = loader
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let shelfURL = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let cacheKey = shelfURL as NSURL
        if let entry = cache.object(forKey: cacheKey) {
            finish(task: urlSchemeTask, url: shelfURL, data: entry.data as Data, mimeType: entry.mimeType)
            return
        }
        guard let remoteURL = Self.remoteURL(from: shelfURL, transportScheme: transportScheme) else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        Task { [cache, loader] in
            do {
                let (data, mime) = try await loader(remoteURL)
                let mimeType = mime ?? Self.guessMIMEType(for: remoteURL)
                cache.setObject(CacheEntry(data: data as NSData, mimeType: mimeType), forKey: cacheKey)
                await MainActor.run {
                    self.finish(task: urlSchemeTask, url: shelfURL, data: data, mimeType: mimeType)
                }
            } catch {
                await MainActor.run {
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func finish(task: WKURLSchemeTask, url: URL, data: Data, mimeType: String) {
        let response = URLResponse(url: url, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil)
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    static func remoteURL(from shelfURL: URL, transportScheme: String) -> URL? {
        var components = URLComponents(url: shelfURL, resolvingAgainstBaseURL: false)
        components?.scheme = transportScheme
        return components?.url
    }

    static func guessMIMEType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "css": return "text/css"
        case "js": return "application/javascript"
        case "html", "htm", "xhtml": return "text/html"
        default: return "image/jpeg"
        }
    }

    final class CacheEntry: NSObject {
        let data: NSData
        let mimeType: String

        init(data: NSData, mimeType: String) {
            self.data = data
            self.mimeType = mimeType
        }
    }
}
