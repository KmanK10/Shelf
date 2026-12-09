import Foundation

public enum KavitaError: Error, Equatable {
    case invalidServerURL
    case unauthorized(String)
    case http(Int, String)
    case decoding(String)
    case transport(String)
}

extension KavitaError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Enter a server URL, such as https://kavita.example or https://abs.example."
        case .unauthorized(let message):
            return message.isEmpty ? "The server rejected the sign-in." : message
        case .http(let code, let message):
            return message.isEmpty ? "The server returned HTTP \(code)." : message
        case .decoding(let message):
            return "Shelf could not read the server response. \(message)"
        case .transport(let message):
            return message
        }
    }
}
