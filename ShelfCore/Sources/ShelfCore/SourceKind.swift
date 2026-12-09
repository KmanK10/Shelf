import Foundation

/// Which backend a saved Shelf account talks to.
/// OPDS is intentionally omitted until we have a server to verify against.
public enum SourceKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case kavita
    case audiobookshelf

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .kavita: return "Kavita"
        case .audiobookshelf: return "Audiobookshelf"
        }
    }

    public var serverPrompt: String {
        switch self {
        case .kavita: return "https://kavita.example"
        case .audiobookshelf: return "https://abs.example"
        }
    }
}
