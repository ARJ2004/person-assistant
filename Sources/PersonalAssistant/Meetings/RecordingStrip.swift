import AppKit
import AssistantCore
import MeetingKit
import SwiftUI

/// Shown in the sidebar while something is recorded, and as the offer to record a call that was noticed.
struct RecordingStrip: View {
    @Environment(AppModel.self) private var model
    /// These screens show the same thing larger.
    private var isShownThere: Bool {
        model.screen == .meetings || model.recorder.recordingID.map { model.screen == .meeting($0) } ?? false
    }
    var body: some View {
        if isShownThere { EmptyView() } else if model.recorder.isBusy { RecordingPane(isNarrow: true).ledgerPanel() } else if let app = model.recorder.offered {
            OfferPane(app: app).ledgerPanel()
        }
    }
}

struct OfferPane: View {
    @Environment(AppModel.self) private var model
    let app: MicApp
    var isFloating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Record this call?").font(.readingStrong).foregroundStyle(Theme.ink)
                Text(verbatim: "\(app.name) is using the microphone. The recording stays on this Mac.").font(.small).lineSpacing(2)
                    .foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            WrappingRow(spacing: 6, lineSpacing: 6) {
                Button { model.recorder.start(app: app) } label: { Label("Record", systemImage: "record.circle") }
                    .buttonStyle(AppButtonStyle(kind: isFloating ? .main : .normal, isSmall: true))
                Button("Not now") { model.recorder.dismissOffer() }.buttonStyle(.small)
                Button("Never for this app") { model.recorder.neverOffer(app) }.buttonStyle(.quiet)
            }
        }
        .padding(isFloating ? 14 : 10).frame(maxWidth: .infinity, alignment: .leading).background(Theme.markerSoft)
    }
}

/// A recording that's on: how long, how loud, what's wrong, and one click to stop.
struct RecordingPane: View {
    @Environment(AppModel.self) private var model
    var isFloating = false
    var isNarrow = false
    private var recorder: RecorderModel { model.recorder }
    /// The buttons go below the title when both don't fit in a row.
    private var isStacked: Bool { isNarrow || isFloating }

    var body: some View {
        VStack(spacing: 0) {
            top.padding(.horizontal, isNarrow ? 10 : 16).padding(.vertical, isNarrow ? 9 : 12)
            Rule()
            VStack(alignment: .leading, spacing: 7) {
                LevelRow(title: isNarrow ? "You" : "Your microphone", track: .microphone, width: isNarrow ? 66 : 84)
                LevelRow(title: isNarrow ? "Call" : "Sound of the call", track: .call, width: isNarrow ? 66 : 84)
                if !isNarrow || recorder.status.elapsed < 60 {
                    Text("Have you told the others that you are recording?").font(.controlStrong).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, isNarrow ? 10 : 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            if recorder.hasCallEnded { ended }
            ForEach(recorder.advice) { AdviceRow(advice: $0, isNarrow: isNarrow) }
        }.padding(.bottom, Rehearsal.extraHeight).background(Theme.panel)
    }

    private var title: String {
        if recorder.isStopping { return "Saving the recording" }
        switch recorder.status.phase {
        case .paused: return "Recording is paused"
        case .starting, .idle: return "Starting to record"
        case .recording: return recorder.advice.contains(.callSilent) ? "Recording is on, but the call is silent" : "Recording is on"
        }
    }

    private var top: some View {
        let isPaused = recorder.status.phase == .paused
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: isPaused ? "pause.circle.fill" : "record.circle.fill").font(.system(size: 14))
                    .foregroundStyle(isPaused ? Theme.second : Theme.risk).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.readingStrong).foregroundStyle(Theme.ink).lineLimit(2)
                    Text(verbatim: [recorder.meeting?.title, Clock.short(recorder.status.elapsed)].compactMap { $0 }.joined(separator: ", "))
                        .font(.small).monospacedDigit().foregroundStyle(Theme.second).lineLimit(1).truncationMode(.middle)
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if !isStacked { buttons }
                if isFloating { SymbolButton("Hide this window. The recording goes on", symbol: "chevron.up") { recorder.hidePanel() } }
            }
            if isStacked { HStack(spacing: 6) { buttons } }
        }
    }

    @ViewBuilder private var buttons: some View {
        let phase = recorder.status.phase
        if phase == .paused {
            Button("Go on") { recorder.resume() }.buttonStyle(.small)
        } else {
            Button("Pause") { recorder.pause() }.buttonStyle(.small).disabled(phase != .recording || recorder.isStopping)
        }
        Button { Task { await recorder.stop() } } label: { Label("Stop", systemImage: "stop.fill") }
            .buttonStyle(AppButtonStyle(kind: isNarrow ? .normal : .main, isSmall: true)).disabled(recorder.isStopping)
            .help("Stop recording and save it")
    }

    private var ended: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let stop = recorder.stopsAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("The call seems to be over. Recording stops in \(max(0, Int(stop.timeIntervalSince(context.date)))) seconds.").monospacedDigit()
                }
            } else { Text("The call seems to be over. Stop recording?") }
            WrappingRow(spacing: 6, lineSpacing: 6) {
                Button("Stop now") { Task { await recorder.stop() } }.buttonStyle(.small)
                Button("Keep recording") { recorder.keepRecording() }.buttonStyle(.small)
            }
        }
        .font(.control).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, isNarrow ? 10 : 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.markerSoft).overlay(alignment: .top) { Rule() }
    }
}

private struct AdviceRow: View {
    let advice: RecordingAdvice
    let isNarrow: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Needs you", systemImage: "exclamationmark.triangle").font(.smallStrong).foregroundStyle(Theme.onMarker)
                .padding(.horizontal, 7).padding(.vertical, 3).background(Theme.marker, in: RoundedRectangle(cornerRadius: 3))
            Text(verbatim: advice.text).font(.control).lineSpacing(2).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            if let settings = advice.settings {
                Button("Open System Settings") { NSWorkspace.shared.open(settings) }.buttonStyle(.small)
            }
        }
        .padding(.horizontal, isNarrow ? 10 : 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.markerSoft).overlay(alignment: .top) { Rule() }
    }
}

struct LevelRow: View {
    @Environment(AppModel.self) private var model
    let title: String, track: RecordingTrack, width: CGFloat

    var body: some View {
        let status = track == .microphone ? model.recorder.status.microphone : model.recorder.status.call
        HStack(spacing: 8) {
            Text(title).font(.control).foregroundStyle(Theme.ink).fixedSize()
            Spacer(minLength: 4)
            if let word = word(status) { Text(word).font(.smallStrong).foregroundStyle(Theme.second).fixedSize() }
            LevelBars(levels: model.recorder.levels[track] ?? []).frame(width: width, height: 18)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(word(status) ?? "sound is coming in")")
    }

    private func word(_ status: TrackStatus) -> String? {
        switch status.state {
        case .off: return "Off"
        case .starting: return "Starting"
        case .unavailable: return "Not recorded"
        case .recording: return model.recorder.status.silentTracks.contains(track) ? "No sound" : nil
        }
    }
}

struct LevelBars: View {
    let levels: [Float]
    var body: some View {
        Canvas { context, size in
            let count = RecorderModel.meterLength, step = size.width / CGFloat(count)
            let padded = Array(repeating: Float(0), count: max(0, count - levels.count)) + levels.suffix(count)
            for (index, level) in padded.enumerated() {
                let height = max(2, CGFloat(level) * size.height)
                let bar = CGRect(x: CGFloat(index) * step, y: (size.height - height) / 2, width: min(3, step * 0.6), height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(Theme.ink))
            }
        }
        .accessibilityHidden(true)
    }
}
