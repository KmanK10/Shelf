import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Downloads response bodies while reporting `URLSessionTask` progress when available.
enum HTTPDownload {
    static func data(
        for request: URLRequest,
        session: URLSession,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (Data, URLResponse) {
        if onProgress == nil {
            return try await session.data(for: request)
        }

        let box = ProgressBox(onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    box.invalidate()
                    if let error {
                        continuation.resume(throwing: error)
                        return
                    }
                    guard let data, let response else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                        return
                    }
                    box.report(1)
                    continuation.resume(returning: (data, response))
                }
                box.observe(task.progress)
                box.task = task
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let onProgress: (@Sendable (Double) -> Void)?
    private var observation: NSKeyValueObservation?
    private var lastReported = -1.0
    var task: URLSessionTask?

    init(onProgress: (@Sendable (Double) -> Void)?) {
        self.onProgress = onProgress
    }

    func observe(_ progress: Progress) {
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

    func invalidate() {
        observation?.invalidate()
        observation = nil
    }

    func cancel() {
        invalidate()
        task?.cancel()
    }
}
