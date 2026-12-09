import Foundation

public struct AbsLoginResponse: Codable, Sendable {
    public var user: AbsUser
    public var serverSettings: AbsServerSettings?
}

public struct AbsUser: Codable, Sendable {
    public var id: String?
    public var username: String?
    public var token: String?
}

public struct AbsServerSettings: Codable, Sendable {
    public var version: String?
}

public struct AbsLibrariesResponse: Codable, Sendable {
    public var libraries: [AbsLibrary]
}

public struct AbsLibrary: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var mediaType: String?

    public var isBookLibrary: Bool {
        (mediaType ?? "book").lowercased() == "book"
    }
}

public struct AbsLibraryItemsPage: Codable, Sendable {
    public var results: [AbsLibraryItem]
    public var total: Int?
    public var page: Int?
    public var limit: Int?
}

public struct AbsLibraryItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var libraryId: String?
    public var mediaType: String?
    public var media: AbsMedia?

    public var title: String {
        media?.metadata?.title ?? "Audiobook"
    }

    public var author: String {
        media?.metadata?.authorName
            ?? media?.metadata?.author
            ?? ""
    }

    public var durationSeconds: Double {
        media?.duration ?? 0
    }
}

public struct AbsMedia: Codable, Hashable, Sendable {
    public var metadata: AbsMediaMetadata?
    public var coverPath: String?
    public var duration: Double?
    public var numTracks: Int?
}

public struct AbsMediaMetadata: Codable, Hashable, Sendable {
    public var title: String?
    public var subtitle: String?
    public var authorName: String?
    public var author: String?
    public var narratorName: String?
    public var seriesName: String?
    public var description: String?
}

public struct AbsPlaybackSession: Codable, Sendable {
    public var id: String
    public var libraryItemId: String?
    public var displayTitle: String?
    public var displayAuthor: String?
    public var duration: Double?
    public var currentTime: Double?
    public var startTime: Double?
    public var audioTracks: [AbsAudioTrack]?
}

public struct AbsAudioTrack: Codable, Identifiable, Hashable, Sendable {
    public var index: Int?
    public var startOffset: Double?
    public var duration: Double?
    public var title: String?
    public var contentUrl: String?
    public var mimeType: String?

    public var id: String {
        "\(index ?? 0)-\(contentUrl ?? title ?? "track")"
    }
}

public struct AbsMediaProgress: Codable, Sendable {
    public var id: String?
    public var libraryItemId: String?
    public var duration: Double?
    public var progress: Double?
    public var currentTime: Double?
    public var isFinished: Bool?
}
