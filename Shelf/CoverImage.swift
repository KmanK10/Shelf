import SwiftUI
import UIKit

struct CoverImage: View {
    enum Kind {
        case series(Int)
        case library(Int)
        case chapter(Int)
    }

    var accountId: String?
    var kind: Kind
    var volumeId: Int? = nil
    var fallbackSeriesId: Int? = nil
    var symbol: String = "book.closed"

    @Environment(ShelfModel.self) private var model
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: symbol)
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: taskID) {
            image = await load()
        }
    }

    private var taskID: String {
        switch kind {
        case .series(let id): return "\(accountId ?? "-"):series-\(id)"
        case .library(let id): return "\(accountId ?? "-"):library-\(id)"
        case .chapter(let id): return "\(accountId ?? "-"):chapter-\(id)-\(volumeId ?? 0)-\(fallbackSeriesId ?? 0)"
        }
    }

    private func load() async -> UIImage? {
        switch kind {
        case .series(let id):
            return await model.coverImage(accountId: accountId, seriesId: id)
        case .library(let id):
            return await model.libraryImage(accountId: accountId, libraryId: id)
        case .chapter(let id):
            if let image = await model.chapterImage(accountId: accountId, chapterId: id) {
                return image
            }
            if let volumeId, let image = await model.volumeImage(accountId: accountId, volumeId: volumeId) {
                return image
            }
            if let fallbackSeriesId {
                return await model.coverImage(accountId: accountId, seriesId: fallbackSeriesId)
            }
            return nil
        }
    }
}
