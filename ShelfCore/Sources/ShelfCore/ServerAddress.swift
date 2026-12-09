import Foundation

/// A Kavita server origin and the `/api` root derived from what the user typed.
public struct ServerAddress: Hashable, Sendable {
    public let origin: URL
    public let apiRoot: URL
    /// Origin without a trailing slash, suitable to show in the UI and to store.
    public let display: String

    public init(userInput: String) throws {
        var trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            throw KavitaError.invalidServerURL
        }
        if !trimmed.contains("://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty
        else {
            throw KavitaError.invalidServerURL
        }

        components.scheme = scheme
        var path = components.path
        if path.hasSuffix("/api") {
            path.removeLast(4)
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path
        components.query = nil
        components.fragment = nil

        guard let origin = components.url else {
            throw KavitaError.invalidServerURL
        }
        self.origin = origin
        guard let apiRoot = URL(string: origin.absoluteString + "/api") else {
            throw KavitaError.invalidServerURL
        }
        self.apiRoot = apiRoot
        self.display = origin.absoluteString
    }

    public func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        let relative = path.hasPrefix("/") ? String(path.dropFirst()) : path
        let base = apiRoot.absoluteString.hasSuffix("/") ? apiRoot.absoluteString : apiRoot.absoluteString + "/"
        guard var components = URLComponents(string: base + relative) else {
            return nil
        }
        if !query.isEmpty {
            components.queryItems = query.filter { $0.value != nil }
        }
        return components.url
    }
}

/// Downloads response bodies while reporting `URLSessionTask` progress when available.
public enum HTTPDownload {
    public static func data(
        for request: URLRequest,
        session: URLSession,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (Data, URLResponse) {
        if onProgress == nil {
            return try await session.data(for: request)
        }

        let state = DownloadState(onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                state.resumeIfNeeded = { result in
                    continuation.resume(with: result)
                }
                let task = session.dataTask(with: request) { data, response, error in
                    state.finish(data: data, response: response, error: error)
                }
                state.task = task
                state.startObserving(task.progress)
                task.resume()
            }
        } onCancel: {
            state.cancel()
        }
    }
}

private final class DownloadState: @unchecked Sendable {
    private let onProgress: (@Sendable (Double) -> Void)?
    private var observation: NSKeyValueObservation?
    private var lastReported = -1.0
    private var hasResumed = false
    var task: URLSessionTask?
    var resumeIfNeeded: ((Result<(Data, URLResponse), Error>) -> Void)?

    init(onProgress: (@Sendable (Double) -> Void)?) {
        self.onProgress = onProgress
    }

    func startObserving(_ progress: Progress) {
        observation = progress.observe(\.fractionCompleted, options: [.initial, .new]) { [weak self] progress, _ in
            self?.report(progress.fractionCompleted)
        }
    }

    func report(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        guard abs(clamped - lastReported) >= 0.01 || clamped >= 1 || lastReported < 0 else { return }
        lastReported = clamped
        onProgress?(clamped)
    }

    func finish(data: Data?, response: URLResponse?, error: Error?) {
        observation?.invalidate()
        observation = nil
        guard !hasResumed else { return }
        hasResumed = true
        if let error {
            resumeIfNeeded?(.failure(error))
            return
        }
        guard let data, let response else {
            resumeIfNeeded?(.failure(URLError(.badServerResponse)))
            return
        }
        report(1)
        resumeIfNeeded?(.success((data, response)))
    }

    func cancel() {
        observation?.invalidate()
        observation = nil
        task?.cancel()
    }
}
