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

public struct AbsLibrarySearchResponse: Codable, Sendable {
    public var book: [AbsLibrarySearchResult]?
    public var podcast: [AbsLibrarySearchResult]?
}

public struct AbsLibrarySearchResult: Codable, Sendable {
    public var libraryItem: AbsLibraryItem?
    public var matchKey: String?
    public var matchText: String?
}

public struct AbsLibraryItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var libraryId: String?
    public var mediaType: String?
    public var media: AbsMedia?
    public var userMediaProgress: AbsMediaProgress?

    public init(
        id: String,
        libraryId: String? = nil,
        mediaType: String? = nil,
        media: AbsMedia? = nil,
        userMediaProgress: AbsMediaProgress? = nil
    ) {
        self.id = id
        self.libraryId = libraryId
        self.mediaType = mediaType
        self.media = media
        self.userMediaProgress = userMediaProgress
    }

    public var title: String {
        media?.metadata?.title ?? "Audiobook"
    }

    public var author: String {
        media?.metadata?.authorName
            ?? media?.metadata?.author
            ?? ""
    }

    public var narrator: String {
        media?.metadata?.narratorName ?? ""
    }

    public var seriesName: String {
        media?.metadata?.seriesName ?? ""
    }

    public var summary: String {
        media?.metadata?.description ?? ""
    }

    public var durationSeconds: Double {
        media?.duration ?? 0
    }

    public var progressFraction: Double? {
        if let progress = userMediaProgress?.progress {
            return min(max(progress, 0), 1)
        }
        return nil
    }

    public var isFinished: Bool {
        userMediaProgress?.isFinished == true
    }

    public var canResume: Bool {
        !isFinished && (userMediaProgress?.currentTime ?? 0) > 1
    }

    public var currentTimeSeconds: Double {
        userMediaProgress?.currentTime ?? 0
    }
}

public struct AbsMedia: Codable, Hashable, Sendable {
    public var metadata: AbsMediaMetadata?
    public var coverPath: String?
    public var duration: Double?
    public var numTracks: Int?
    public var tracks: [AbsAudioTrack]?
    public var audioFiles: [AbsAudioFile]?
    public var chapters: [AbsChapter]?

    public init(
        metadata: AbsMediaMetadata? = nil,
        coverPath: String? = nil,
        duration: Double? = nil,
        numTracks: Int? = nil,
        tracks: [AbsAudioTrack]? = nil,
        audioFiles: [AbsAudioFile]? = nil,
        chapters: [AbsChapter]? = nil
    ) {
        self.metadata = metadata
        self.coverPath = coverPath
        self.duration = duration
        self.numTracks = numTracks
        self.tracks = tracks
        self.audioFiles = audioFiles
        self.chapters = chapters
    }
}

/// Absolute chapter markers across an audiobook timeline (seconds from the start).
public struct AbsChapter: Codable, Identifiable, Hashable, Sendable {
    public var id: Int
    public var start: Double
    public var end: Double?
    public var title: String?

    public init(id: Int, start: Double, end: Double? = nil, title: String? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.title = title
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id) ?? 0
        start = try container.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try container.decodeIfPresent(Double.self, forKey: .end)
        title = try container.decodeIfPresent(String.self, forKey: .title)
    }
}

public struct AbsMediaMetadata: Codable, Hashable, Sendable {
    public var title: String?
    public var subtitle: String?
    public var authorName: String?
    public var author: String?
    public var narratorName: String?
    public var seriesName: String?
    public var description: String?
    public var publisher: String?
    public var publishedYear: String?
    public var genres: [String]?

    public init(
        title: String? = nil,
        subtitle: String? = nil,
        authorName: String? = nil,
        author: String? = nil,
        narratorName: String? = nil,
        seriesName: String? = nil,
        description: String? = nil,
        publisher: String? = nil,
        publishedYear: String? = nil,
        genres: [String]? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.authorName = authorName
        self.author = author
        self.narratorName = narratorName
        self.seriesName = seriesName
        self.description = description
        self.publisher = publisher
        self.publishedYear = publishedYear
        self.genres = genres
    }
}

public struct AbsAudioFile: Codable, Identifiable, Hashable, Sendable {
    public var index: Int?
    public var ino: String?
    public var duration: Double?
    public var metadata: AbsFileMetadata?

    public var id: String {
        ino ?? "\(index ?? 0)-\(metadata?.filename ?? "file")"
    }
}

public struct AbsFileMetadata: Codable, Hashable, Sendable {
    public var filename: String?
    public var ext: String?
    public var path: String?
    public var size: Int?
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
    /// Present on expanded library-item track lists.
    public var metadata: AbsFileMetadata?

    public var id: String {
        "\(index ?? 0)-\(contentUrl ?? title ?? "track")"
    }
}

public struct AbsMediaProgress: Codable, Hashable, Sendable {
    public var id: String?
    public var libraryItemId: String?
    public var duration: Double?
    public var progress: Double?
    public var currentTime: Double?
    public var isFinished: Bool?

    public init(
        id: String? = nil,
        libraryItemId: String? = nil,
        duration: Double? = nil,
        progress: Double? = nil,
        currentTime: Double? = nil,
        isFinished: Bool? = nil
    ) {
        self.id = id
        self.libraryItemId = libraryItemId
        self.duration = duration
        self.progress = progress
        self.currentTime = currentTime
        self.isFinished = isFinished
    }
}
