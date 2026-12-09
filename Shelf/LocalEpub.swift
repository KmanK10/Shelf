import Foundation
import ShelfCore

/// Unpacks a downloaded EPUB and resolves the reading spine to local XHTML files.
enum LocalEpub {
    struct Book {
        var rootURL: URL
        var spineFiles: [URL]
    }

    static func extract(from epubURL: URL, into directory: URL) throws -> Book {
        if FileManager.default.fileExists(atPath: directory.path) {
            // Reuse a previous extract when the spine is still intact.
            if let existing = try? loadSpine(fromExtractRoot: directory), !existing.spineFiles.isEmpty {
                return existing
            }
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let data = try Data(contentsOf: epubURL)
        let entries = try ZipReader.entries(in: data)
        for entry in entries {
            let name = entry.name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !name.isEmpty, !name.lowercased().contains("__macosx") else { continue }
            let destination = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try entry.data.write(to: destination, options: .atomic)
        }
        return try loadSpine(fromExtractRoot: directory)
    }

    private static func loadSpine(fromExtractRoot root: URL) throws -> Book {
        let container = root.appendingPathComponent("META-INF/container.xml")
        let containerXML = try String(contentsOf: container, encoding: .utf8)
        guard let opfRelative = firstMatch(
            #"full-path\s*=\s*"([^"]+)""#,
            in: containerXML
        ) ?? firstMatch(#"full-path\s*=\s*'([^']+)'"#, in: containerXML)
        else {
            throw KavitaError.transport("This EPUB is missing its package document.")
        }

        let opfURL = root.appendingPathComponent(opfRelative)
        let opfDir = opfURL.deletingLastPathComponent()
        let opfXML = try String(contentsOf: opfURL, encoding: .utf8)

        var manifest: [String: String] = [:]
        let itemPattern = #"\<item\b([^>]+)>"#
        let itemRegex = try NSRegularExpression(pattern: itemPattern, options: [.caseInsensitive])
        let opfRange = NSRange(opfXML.startIndex..., in: opfXML)
        itemRegex.enumerateMatches(in: opfXML, options: [], range: opfRange) { match, _, _ in
            guard let match, let attrsRange = Range(match.range(at: 1), in: opfXML) else { return }
            let attrs = String(opfXML[attrsRange])
            guard let id = attribute("id", in: attrs), let href = attribute("href", in: attrs) else { return }
            manifest[id] = href.removingPercentEncoding ?? href
        }

        var spineFiles: [URL] = []
        let refPattern = #"\<itemref\b([^>]+)>"#
        let refRegex = try NSRegularExpression(pattern: refPattern, options: [.caseInsensitive])
        refRegex.enumerateMatches(in: opfXML, options: [], range: opfRange) { match, _, _ in
            guard let match, let attrsRange = Range(match.range(at: 1), in: opfXML) else { return }
            let attrs = String(opfXML[attrsRange])
            if let linear = attribute("linear", in: attrs)?.lowercased(), linear == "no" {
                return
            }
            guard let idref = attribute("idref", in: attrs), let href = manifest[idref] else { return }
            let fileURL = opfDir.appendingPathComponent(href)
            spineFiles.append(fileURL)
        }

        guard !spineFiles.isEmpty else {
            throw KavitaError.transport("This EPUB has no readable spine Shelf can open offline.")
        }
        return Book(rootURL: root, spineFiles: spineFiles)
    }

    private static func attribute(_ name: String, in attrs: String) -> String? {
        firstMatch(#"\#(name)\s*=\s*"([^"]+)""#, in: attrs)
            ?? firstMatch(#"\#(name)\s*=\s*'([^']+)'"#, in: attrs)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[capture])
    }
}
