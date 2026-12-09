import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit
import ShelfCore

private struct ChapterPickerPayload: Identifiable {
    let id = UUID()
    let chapters: [AbsStoredChapter]
    let selectedIndex: Int?
}

struct AudiobookPlayerView: View {
    var launch: AudiobookLaunch

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var player = AudiobookPlayerModel()
    @State private var errorMessage: String?
    @State private var chapterPicker: ChapterPickerPayload?

    private var skipSeconds: Double { model.skipInterval.seconds }
    private var skipSymbol: String { model.skipInterval.symbolName }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                AbsCoverImage(accountId: launch.accountId, itemId: launch.id)
                    .frame(width: 240, height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(radius: 8, y: 4)
                    .padding(.top, 24)

                VStack(spacing: 6) {
                    Text(launch.title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    if !launch.author.isEmpty {
                        Text(launch.author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let chapter = player.currentChapterTitle {
                        Text(chapter)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                }
                .padding(.horizontal)

                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { player.scrubberProgress },
                            set: { player.seekWithinChapter(to: $0) }
                        ),
                        in: 0...max(player.scrubberDuration, 1)
                    )
                    HStack {
                        Text(player.scrubberProgress.clockString)
                        Spacer()
                        Text(player.scrubberDuration.clockString)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)

                HStack(spacing: 28) {
                    if player.hasChapters {
                        Button {
                            player.skipChapter(forward: false)
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.title2)
                        }
                        .accessibilityLabel("Previous chapter")
                    }

                    Button {
                        player.skip(by: -skipSeconds)
                    } label: {
                        Image(systemName: "gobackward.\(skipSymbol)")
                            .font(.title)
                    }
                    .accessibilityLabel("Skip back \(Int(skipSeconds)) seconds")

                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                    }

                    Button {
                        player.skip(by: skipSeconds)
                    } label: {
                        Image(systemName: "goforward.\(skipSymbol)")
                            .font(.title)
                    }
                    .accessibilityLabel("Skip forward \(Int(skipSeconds)) seconds")

                    if player.hasChapters {
                        Button {
                            player.skipChapter(forward: true)
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.title2)
                        }
                        .accessibilityLabel("Next chapter")
                    }
                }
                .foregroundStyle(.primary)

                Spacer()
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { close() }
                }
                if player.hasChapters {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            // Snapshot chapters so the picker isn't rebuilt by the 0.5s playback tick.
                            chapterPicker = ChapterPickerPayload(
                                chapters: player.chapterList,
                                selectedIndex: player.currentChapterIndex
                            )
                        } label: {
                            Image(systemName: "list.bullet")
                        }
                        .accessibilityLabel("Chapters")
                    }
                }
            }
            .sheet(item: $chapterPicker) { payload in
                NavigationStack {
                    List {
                        ForEach(Array(payload.chapters.enumerated()), id: \.offset) { index, chapter in
                            Button {
                                player.seek(to: chapter.start)
                                chapterPicker = nil
                            } label: {
                                HStack {
                                    Text(chapter.title)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if index == payload.selectedIndex {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("Chapters")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { chapterPicker = nil }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .alert("Playback error", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { dismiss() }
            } message: {
                Text(errorMessage ?? "")
            }
            .task {
                await start()
            }
            .onChange(of: model.skipInterval) { _, interval in
                player.updateSkipInterval(interval.seconds)
            }
            .onDisappear {
                player.stop()
            }
        }
    }

    private func start() async {
        do {
            let playback = try await model.startAbsPlayback(
                accountId: launch.accountId,
                itemId: launch.id,
                fromStart: launch.beginAtStart
            )
            player.sessionIdToClose = playback.session?.id
            player.onProgress = { current, duration, listened in
                Task {
                    await model.syncAbsProgress(
                        accountId: launch.accountId,
                        itemId: launch.id,
                        sessionId: playback.session?.id,
                        currentTime: current,
                        duration: duration,
                        listened: listened
                    )
                }
            }
            let artwork = await model.absCoverImage(accountId: launch.accountId, itemId: launch.id)
            try await player.load(
                urls: playback.urls,
                trackStarts: playback.trackStarts,
                chapters: playback.chapters,
                title: launch.title,
                artist: launch.author,
                artwork: artwork,
                durationHint: playback.durationHint,
                startAt: playback.startAt,
                skipInterval: model.skipInterval.seconds
            )
            player.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func close() {
        let sessionId = player.sessionIdToClose
        player.stop()
        if let sessionId {
            Task { await model.closeAbsSession(accountId: launch.accountId, sessionId: sessionId) }
        }
        model.activeAudiobook = nil
        dismiss()
    }
}

@MainActor
@Observable
final class AudiobookPlayerModel {
    private var player: AVPlayer?
    private var urls: [URL] = []
    private var trackStarts: [Double] = []
    private var chapters: [AbsStoredChapter] = []
    private var currentTrackIndex = 0
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var syncTask: Task<Void, Never>?
    private var listened: Double = 0
    private var lastTick: Date?
    private var skipIntervalSeconds: Double = 15
    var sessionIdToClose: String?
    var onProgress: ((Double, Double, Double) -> Void)?

    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false

    var hasChapters: Bool { chapters.count > 1 }

    var chapterList: [AbsStoredChapter] { chapters }

    var currentChapterTitle: String? {
        guard hasChapters else { return nil }
        return currentChapter?.title
    }

    var currentChapterIndex: Int? {
        guard hasChapters else { return nil }
        return chapters.lastIndex(where: { $0.start <= currentTime + 0.25 })
    }

    /// Elapsed time within the current chapter (or whole book when chapters are unavailable).
    var scrubberProgress: Double {
        max(0, currentTime - chapterBounds.start)
    }

    /// Length of the current chapter (or whole book when chapters are unavailable).
    var scrubberDuration: Double {
        max(chapterBounds.end - chapterBounds.start, 1)
    }

    func load(
        urls: [URL],
        trackStarts: [Double],
        chapters: [AbsStoredChapter],
        title: String,
        artist: String,
        artwork: UIImage?,
        durationHint: Double,
        startAt: Double,
        skipInterval: Double
    ) async throws {
        stop()
        try await Self.activatePlaybackSession()

        self.urls = urls
        self.chapters = chapters.sorted { $0.start < $1.start }
        self.skipIntervalSeconds = skipInterval
        duration = durationHint > 1 ? durationHint : 1

        let items = urls.map { AVPlayerItem(url: $0) }
        var starts = trackStarts
        if starts.count != urls.count || (urls.count > 1 && starts.allSatisfy({ $0 == 0 })) {
            starts = await Self.computeTrackStarts(from: items)
        }
        self.trackStarts = starts
        if self.chapters.count <= 1, starts.count > 1 {
            self.chapters = starts.enumerated().map {
                AbsStoredChapter(title: "Track \($0.offset + 1)", start: $0.element)
            }
        }
        if let lastStart = starts.last, let lastDuration = try? await items.last?.asset.load(.duration) {
            let lastSeconds = lastDuration.seconds
            if lastSeconds.isFinite, lastSeconds > 0 {
                duration = max(duration, lastStart + lastSeconds)
            }
        }

        let player = AVPlayer()
        self.player = player
        seek(to: startAt)
        configureNowPlaying(title: title, artist: artist, artwork: artwork)
        observePlayer(player)
        remoteCommands()
    }

    func updateSkipInterval(_ seconds: Double) {
        skipIntervalSeconds = seconds
        remoteCommands()
    }

    func play() {
        player?.play()
        isPlaying = true
        lastTick = Date()
        updateNowPlayingElapsed()
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause()
            isPlaying = false
            lastTick = nil
        } else {
            player.play()
            isPlaying = true
            lastTick = Date()
        }
        updateNowPlayingElapsed()
    }

    func skip(by seconds: Double) {
        seek(to: max(0, min(currentTime + seconds, max(duration, 1))))
    }

    func skipChapter(forward: Bool) {
        guard hasChapters else { return }
        if forward {
            if let next = chapters.first(where: { $0.start > currentTime + 0.75 }) {
                seek(to: next.start)
            }
            return
        }
        guard let index = chapters.lastIndex(where: { $0.start <= currentTime + 0.25 }) else {
            seek(to: 0)
            return
        }
        let start = chapters[index].start
        if currentTime - start > 3 {
            seek(to: start)
        } else if index > 0 {
            seek(to: chapters[index - 1].start)
        } else {
            seek(to: 0)
        }
    }

    func seekWithinChapter(to relativeTime: Double) {
        let bounds = chapterBounds
        let clamped = max(0, min(relativeTime, bounds.end - bounds.start))
        seek(to: bounds.start + clamped)
    }

    func seek(to absoluteTime: Double) {
        let target = max(0, min(absoluteTime, max(duration, 1)))
        let (index, local) = locate(absolute: target)
        ensureTrack(index: index, localTime: local)
        currentTime = target
        updateNowPlayingElapsed()
    }

    func stop() {
        syncTask?.cancel()
        syncTask = nil
        if let observer = timeObserver, let player {
            player.removeTimeObserver(observer)
        }
        timeObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        urls = []
        trackStarts = []
        chapters = []
        currentTrackIndex = 0
        isPlaying = false
        lastTick = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    private var currentChapter: AbsStoredChapter? {
        guard hasChapters else { return nil }
        return chapters.last(where: { $0.start <= currentTime + 0.25 })
    }

    private var chapterBounds: (start: Double, end: Double) {
        guard hasChapters, let index = currentChapterIndex else {
            return (0, max(duration, 1))
        }
        let start = chapters[index].start
        let end = index + 1 < chapters.count ? chapters[index + 1].start : max(duration, start + 1)
        return (start, max(end, start + 1))
    }

    private func locate(absolute: Double) -> (index: Int, local: Double) {
        guard !trackStarts.isEmpty else { return (0, absolute) }
        var index = trackStarts.count - 1
        for i in 0..<trackStarts.count {
            let start = trackStarts[i]
            let end = i + 1 < trackStarts.count ? trackStarts[i + 1] : max(duration, start + 1)
            if absolute >= start && absolute < end {
                index = i
                break
            }
        }
        let local = max(0, absolute - trackStarts[index])
        return (index, local)
    }

    private func ensureTrack(index: Int, localTime: Double) {
        guard urls.indices.contains(index) else { return }
        let item: AVPlayerItem
        if currentTrackIndex == index, let current = player?.currentItem {
            item = current
        } else {
            item = AVPlayerItem(url: urls[index])
            currentTrackIndex = index
            player?.replaceCurrentItem(with: item)
            watchItemEnd(item)
        }
        let cm = CMTime(seconds: localTime, preferredTimescale: 600)
        player?.seek(to: cm)
        if isPlaying {
            player?.play()
        }
    }

    private func observePlayer(_ player: AVPlayer) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                let local = time.seconds.isFinite ? time.seconds : 0
                let start = self.trackStarts.indices.contains(self.currentTrackIndex)
                    ? self.trackStarts[self.currentTrackIndex]
                    : 0
                self.currentTime = start + local
                self.isPlaying = player.rate > 0
                if self.isPlaying {
                    let now = Date()
                    if let last = self.lastTick {
                        self.listened += now.timeIntervalSince(last)
                    }
                    self.lastTick = now
                } else {
                    self.lastTick = nil
                }
                self.updateNowPlayingElapsed()
            }
        }
        syncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.onProgress?(self.currentTime, max(self.duration, 1), self.listened)
            }
        }
        if let item = player.currentItem {
            watchItemEnd(item)
        }
    }

    private func watchItemEnd(_ item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.advanceTrack()
            }
        }
    }

    private func advanceTrack() {
        let next = currentTrackIndex + 1
        guard urls.indices.contains(next) else {
            isPlaying = false
            lastTick = nil
            updateNowPlayingElapsed()
            return
        }
        let wasPlaying = isPlaying || (player?.rate ?? 0) > 0
        ensureTrack(index: next, localTime: 0)
        if wasPlaying {
            play()
        }
    }

    private static func computeTrackStarts(from items: [AVPlayerItem]) async -> [Double] {
        var starts: [Double] = []
        var cursor: Double = 0
        for item in items {
            starts.append(cursor)
            if let value = try? await item.asset.load(.duration) {
                let seconds = value.seconds
                if seconds.isFinite, seconds > 0 {
                    cursor += seconds
                }
            }
        }
        return starts
    }

    private static func activatePlaybackSession() async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        }.value
    }

    private func configureNowPlaying(title: String, artist: String, artwork: UIImage?) {
        var info = [String: Any]()
        info[MPMediaItemPropertyTitle] = title
        info[MPMediaItemPropertyArtist] = artist
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = 1.0
        if let artwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func updateNowPlayingElapsed() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func remoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.skipForwardCommand.removeTarget(nil)
        center.skipBackwardCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)

        center.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.player?.pause()
            self?.isPlaying = false
            self?.updateNowPlayingElapsed()
            return .success
        }

        let interval = NSNumber(value: skipIntervalSeconds)
        center.skipForwardCommand.preferredIntervals = [interval]
        center.skipForwardCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.skip(by: self.skipIntervalSeconds)
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [interval]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            self.skip(by: -self.skipIntervalSeconds)
            return .success
        }

        if hasChapters {
            center.nextTrackCommand.isEnabled = true
            center.previousTrackCommand.isEnabled = true
            center.nextTrackCommand.addTarget { [weak self] _ in
                self?.skipChapter(forward: true)
                return .success
            }
            center.previousTrackCommand.addTarget { [weak self] _ in
                self?.skipChapter(forward: false)
                return .success
            }
        } else {
            center.nextTrackCommand.isEnabled = false
            center.previousTrackCommand.isEnabled = false
        }
    }
}

private extension Double {
    var clockString: String {
        clockLabel
    }
}
