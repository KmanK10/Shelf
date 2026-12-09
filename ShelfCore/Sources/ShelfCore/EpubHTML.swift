import Foundation

/// Wraps HTML from `GET /api/Book/{chapterId}/book-page` for WKWebView.
///
/// Kavita returns a scoped fragment and rewrites images to protocol-relative
/// `/api/Book/{chapterId}/book-resources?apiKey=…` URLs. A web view loaded from
/// a string has no scheme for those URLs, so Shelf pins them to a custom
/// `shelf-epub` scheme that the app serves through a session-cached handler.
public enum EpubHTML {
    public static let resourceScheme = "shelf-epub"

    public static func document(from fragment: String, scheme: String = resourceScheme) -> String {
        var rewritten = rewriteProtocolRelativeURLs(fragment, scheme: scheme)
        rewritten = rewriteBookResourceURLs(rewritten, toScheme: scheme)
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=4">
        <meta name="color-scheme" content="light dark">
        <style>
          :root { color-scheme: light dark; }
          html, body { margin: 0; padding: 0; background: transparent; color: CanvasText; }
          body { font: -apple-system-body; line-height: 1.45; }
          .book-content { padding: 20px 18px 48px; }
          img, svg, video { max-width: 100%; height: auto; }
          a { color: LinkText; }
        </style>
        </head>
        <body>
        <div class="book-content">
        \(rewritten)
        </div>
        </body>
        </html>
        """
    }

    public static func rewriteProtocolRelativeURLs(_ html: String, scheme: String) -> String {
        var result = html
        let replacements = [
            "src=\"//": "src=\"\(scheme)://",
            "href=\"//": "href=\"\(scheme)://",
            "src='//": "src='\(scheme)://",
            "href='//": "href='\(scheme)://",
            "url(//": "url(\(scheme)://",
            "url(\"//": "url(\"\(scheme)://"
        ]
        for (needle, replacement) in replacements {
            result = result.replacingOccurrences(of: needle, with: replacement)
        }
        return result
    }

    /// Absolute `http(s)://…/book-resources…` URLs rewritten onto the cached custom scheme.
    public static func rewriteBookResourceURLs(_ html: String, toScheme scheme: String = resourceScheme) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"(https?)://([^"'\)\s]+/book-resources\?[^"'\)\s]*)"#,
            options: [.caseInsensitive]
        ) else {
            return html
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.stringByReplacingMatches(
            in: html,
            options: [],
            range: range,
            withTemplate: "\(scheme)://$2"
        )
    }
}
