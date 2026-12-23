import AVFoundation
import AssistantCore
import MeetingKit
import Observation
import SwiftUI

/// Plays both sides of a recording together, from any second.
@MainActor @Observable
final class MeetingPlayer {
    private(set) var isPlaying = false
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isOpen = false
    var problem: String?

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var ending: NSObjectProtocol?

    func play(_ folder: URL, from start: Double) {
        isOpen = true
        if player != nil { return go(to: start) }
        Task {
            do {
                let item = try await Self.item(in: folder)
                duration = try await item.asset.load(.duration).seconds
                begin(AVPlayer(playerItem: item))
                go(to: start)
            } catch {
                isOpen = false
                problem = "This recording can't be played here. \(error.localizedDescription)"
            }
        }
    }

    func toggle() {
        guard let player else { return }
        if isPlaying { player.pause() } else {
            if time >= duration - 0.2 { return go(to: 0) }
            player.play()
        }
        isPlaying.toggle()
    }

    func seek(to seconds: Double) {
        time = seconds
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func close() {
        player?.pause()
        if let observer { player?.removeTimeObserver(observer) }
        if let ending { NotificationCenter.default.removeObserver(ending) }
        player = nil; observer = nil; ending = nil
        isPlaying = false
        isOpen = false
        time = 0
    }

    private func go(to start: Double) {
        seek(to: min(max(0, start), max(0, duration - 0.1)))
        player?.play()
        isPlaying = true
    }

    private func begin(_ player: AVPlayer) {
        self.player = player
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] now in
            MainActor.assumeIsolated { self?.time = now.seconds }
        }
        ending = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isPlaying = false }
        }
    }

    private static func item(in folder: URL) async throws -> AVPlayerItem {
        switch await MeetingAudio.find(in: folder) {
        case .tracks(let recording)?: return AVPlayerItem(asset: try await RecordingComposition.make(recording))
        case .file(let url)?:
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.isPlayable) else { throw AssistantError("macOS can't play this kind of file. The text can still be made from it.") }
            return AVPlayerItem(asset: asset)
        case nil: throw AssistantError("Its sound isn't on this Mac any more.")
        }
    }
}

/// Puts the short files of both tracks back at their places in time.
enum RecordingComposition {
    static func make(_ recording: RecordingResult) async throws -> AVComposition {
        let composition = AVMutableComposition()
        for pieces in [recording.micPieces, recording.callPieces] where !pieces.isEmpty {
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            for piece in pieces {
                let asset = AVURLAsset(url: piece.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                // One damaged file leaves a gap. The rest still plays.
                guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                      let whole = try? await source.load(.timeRange) else { continue }
                // Each file starts with a little silence from the encoder. Left in, an hour would end up seconds late.
                let extra = max(0, whole.duration.seconds - piece.duration)
                let range = CMTimeRange(start: whole.start + CMTime(seconds: extra, preferredTimescale: 48_000), end: whole.end)
                let start = CMTime(seconds: piece.startOffset, preferredTimescale: 48_000)
                if track.segments.isEmpty {
                    // A gap at the very start isn't kept by itself: the sound goes in first, then moves to its place.
                    guard (try? track.insertTimeRange(range, of: source, at: .zero)) != nil else { continue }
                    if start > .zero { track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: start)) }
                } else {
                    try? track.insertTimeRange(range, of: source, at: CMTimeMaximum(start, track.timeRange.end))
                }
            }
        }
        guard composition.duration.seconds > 0 else { throw AssistantError("Its files can't be read.") }
        return composition
    }
}

struct MeetingPlayerBar: View {
    @Bindable var player: MeetingPlayer
    var body: some View {
        HStack(spacing: 12) {
            Button { player.toggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 14)).frame(width: 28, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(player.isPlaying ? "Pause" : "Play").help(player.isPlaying ? "Pause" : "Play")
            Text(verbatim: Clock.short(player.time)).font(.control).monospacedDigit()
            Slider(value: Binding(get: { min(player.time, player.duration) }, set: { player.seek(to: $0) }), in: 0...max(1, player.duration))
                .controlSize(.small).accessibilityLabel("Place in the recording")
            Text(verbatim: Clock.short(player.duration)).font(.control).monospacedDigit().foregroundStyle(Theme.second)
            SymbolButton("Close the player", symbol: "xmark") { player.close() }
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 36).padding(.vertical, 8).background(Theme.panel).overlay(alignment: .top) { Rule() }
    }
}
