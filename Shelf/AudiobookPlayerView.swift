import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit
import ShelfCore

struct AudiobookPlayerView: View {
    var launch: AudiobookLaunch

    @Environment(ShelfModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var player = AudiobookPlayerModel()
    @State private var errorMessage: String?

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
                }
                .padding(.horizontal)

                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { player.currentTime },
                            set: { player.seek(to: $0) }
                        ),
                        in: 0...max(player.duration, 1)
                    )
                    HStack {
                        Text(player.currentTime.clockString)
                        Spacer()
                        Text(player.duration.clockString)
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 24)

                HStack(spacing: 36) {
                    Button {
                        player.skip(by: -30)
                    } label: {
                        Image(systemName: "gobackward.30")
                            .font(.title)
                    }
                    Button {
                        player.togglePlayPause()
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 64))
                    }
                    Button {
                        player.skip(by: 30)
                    } label: {
                        Image(systemName: "goforward.30")
                            .font(.title)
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
                title: launch.title,
                artist: launch.author,
                artwork: artwork,
                durationHint: playback.durationHint,
                startAt: playback.startAt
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
    private var queue: AVQueuePlayer?
    private var timeObserver: Any?
    private var syncTask: Task<Void, Never>?
    private var listened: Double = 0
    private var lastTick: Date?
    var sessionIdToClose: String?
    var onProgress: ((Double, Double, Double) -> Void)?

    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false

    func load(
        urls: [URL],
        title: String,
        artist: String,
        artwork: UIImage?,
        durationHint: Double,
        startAt: Double
    ) async throws {
        stop()
        try await Self.activatePlaybackSession()

        let items = urls.map { AVPlayerItem(url: $0) }
        let player = AVQueuePlayer(items: items)
        queue = player
        // Prefer the session duration from Audiobookshelf; avoid deprecated AVAsset.duration.
        duration = durationHint > 1 ? durationHint : 1
        if startAt > 0 {
            seek(to: startAt)
        }
        configureNowPlaying(title: title, artist: artist, artwork: artwork)
        Task { await refineDuration(from: items, hint: durationHint) }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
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
        remoteCommands()
    }

    func play() {
        queue?.play()
        isPlaying = true
        lastTick = Date()
        updateNowPlayingElapsed()
    }

    func togglePlayPause() {
        guard let queue else { return }
        if queue.rate > 0 {
            queue.pause()
            isPlaying = false
            lastTick = nil
        } else {
            queue.play()
            isPlaying = true
            lastTick = Date()
        }
        updateNowPlayingElapsed()
    }

    func skip(by seconds: Double) {
        seek(to: max(0, min(currentTime + seconds, max(duration, 1))))
    }

    func seek(to time: Double) {
        let cm = CMTime(seconds: time, preferredTimescale: 600)
        queue?.seek(to: cm)
        currentTime = time
        updateNowPlayingElapsed()
    }

    func stop() {
        syncTask?.cancel()
        syncTask = nil
        if let observer = timeObserver, let queue {
            queue.removeTimeObserver(observer)
        }
        timeObserver = nil
        queue?.pause()
        queue?.removeAllItems()
        queue = nil
        isPlaying = false
        lastTick = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    private static func activatePlaybackSession() async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
        }.value
    }

    private func refineDuration(from items: [AVPlayerItem], hint: Double) async {
        var total: Double = 0
        for item in items {
            if let value = try? await item.asset.load(.duration) {
                let seconds = value.seconds
                if seconds.isFinite, seconds > 0 {
                    total += seconds
                }
            }
        }
        if total > 1 {
            duration = total
            updateNowPlayingElapsed()
            if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
                info[MPMediaItemPropertyPlaybackDuration] = duration
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        } else if hint > 1 {
            duration = hint
        }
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
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func remoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.skipForwardCommand.removeTarget(nil)
        center.skipBackwardCommand.removeTarget(nil)
        center.playCommand.addTarget { [weak self] _ in
            self?.play()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            self?.queue?.pause()
            self?.isPlaying = false
            self?.updateNowPlayingElapsed()
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            self?.skip(by: 30)
            return .success
        }
        center.skipBackwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            self?.skip(by: -30)
            return .success
        }
    }
}

private extension Double {
    var clockString: String {
        clockLabel
    }
}
