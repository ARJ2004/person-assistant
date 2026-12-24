import AppKit
import AssistantCore
import SwiftUI

/// What the request is made of: the client's words, the files, what was found and what has happened.
struct RequestAside: View {
    let details: RequestDetails
    var showsWords = true

    var body: some View {
        if showsWords { ClientWords(details: details) }
        if !details.files.isEmpty { RequestFiles(files: details.files) }
        if let context = details.request.context { FoundSoFar(context: context, project: details.project) }
        RequestTimeline(events: details.timeline, lookups: details.lookups)
    }
}

struct ClientWords: View {
    let details: RequestDetails
    var title = "The client's words"

    var body: some View {
        AsideSection(title: title) {
            if details.words.isEmpty { Text("Only files were sent.").font(.control).foregroundStyle(Theme.second) }
            ForEach(details.words) { source in
                Text(verbatim: source.text ?? "").font(.client).lineSpacing(5).foregroundStyle(Theme.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16).padding(.vertical, 13)
                    .frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
            }
            if !details.words.isEmpty {
                Text(verbatim: Self.origin(of: details.request) + " Unchanged.").font(.small).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "Client, purchasing team, by WhatsApp, 24 Dec, 10:42."
    static func origin(of request: Request) -> String {
        let way: String? = switch request.channel {
        case "": nil
        case "Email": "by email"
        case "In person": "in person"
        case "Meeting": "in a meeting"
        case "Call": "in a call"
        case "Chat": "from a chat"
        case "Other": nil
        default: "by \(request.channel)"
        }
        return ([request.sender.isEmpty ? nil : request.sender, way, (request.receivedAt ?? request.createdAt).plain.inSentence].compactMap { $0 })
            .joined(separator: ", ") + "."
    }
}

struct RequestFiles: View {
    @Environment(AppModel.self) private var model
    let files: [Source]
    var title = "Files"

    var body: some View {
        AsideSection(title: title) {
            VStack(spacing: 6) {
                ForEach(files) { file in
                    if let path = file.relativePath {
                        Button { NSWorkspace.shared.open(model.assistant.paths.absolute(path)) } label: { row(file) }
                            .buttonStyle(.plain).help("Open the saved original")
                    } else { row(file) }
                }
            }
        }
    }

    private func row(_ file: Source) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(of: file.kind)).foregroundStyle(Theme.second).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.originalName ?? "File").font(.control).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                Text(verbatim: file.detail).font(.small).foregroundStyle(Theme.second).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle()).ledgerPanel()
        .accessibilityElement(children: .combine)
    }

    private func symbol(of kind: SourceKind) -> String {
        switch kind {
        case .text: "text.alignleft"
        case .image: "photo"
        case .table: "tablecells"
        case .audio, .transcript: "waveform"
        }
    }
}

struct FoundSoFar: View {
    @Environment(AppModel.self) private var model
    let context: GatherOutput
    let project: Project?

    var body: some View {
        if !context.places.isEmpty {
            AsideSection(title: "Found so far") {
                ForEach(Array(context.places.enumerated()), id: \.offset) { _, place in
                    VStack(alignment: .leading, spacing: 2) {
                        if let file = place.file {
                            FileButton(path: file, line: place.line ?? 1, projectID: project?.id)
                        } else { Text(verbatim: place.name).font(.controlStrong).foregroundStyle(Theme.ink) }
                        Text(verbatim: place.why).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        let similar = context.similar.compactMap { found in model.request(found.requestID).map { ($0, found.why) } }
        if !similar.isEmpty {
            AsideSection(title: "Similar past requests") {
                ForEach(similar, id: \.0.id) { request, why in
                    VStack(alignment: .leading, spacing: 2) {
                        Button { model.screen = .request(request.id) } label: {
                            Text(verbatim: request.title).font(.control).foregroundStyle(Theme.link).multilineTextAlignment(.leading)
                        }.buttonStyle(.plain)
                        Text(verbatim: why).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

struct RequestTimeline: View {
    let events: [TimelineEvent]
    var lookups: [Lookup] = []
    @State private var showsAll = false

    var body: some View {
        let entries = HistoryEntry.all(events, lookups)
        if !entries.isEmpty {
            AsideSection(title: "What has happened") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(showsAll ? entries : Array(entries.suffix(6))) { entry in
                        switch entry {
                        case .lookups(let lookups): LookupHistory(lookups: lookups)
                        case .event(let event): row(event)
                        }
                    }
                    if entries.count > 6 {
                        Button(showsAll ? "Show less" : "Show all \(entries.count)") { showsAll.toggle() }.buttonStyle(.quiet).padding(.leading, -9)
                    }
                }
            }
        }
    }

    private func row(_ event: TimelineEvent) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: TimelineWords.words(for: event)).font(.control).foregroundStyle(Theme.ink)
                .lineLimit(showsAll ? nil : 3).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: event.createdAt.plain).font(.small).monospacedDigit().foregroundStyle(Theme.third)
        }.accessibilityElement(children: .combine)
    }
}
