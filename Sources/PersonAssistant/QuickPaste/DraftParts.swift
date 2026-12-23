import AppKit
import AssistantCore
import SwiftUI

/// The bordered field for the client's words.
struct MessageBox: View {
    @Bindable var editor: DraftEditor
    var takesFocus = false

    var body: some View {
        MessageEditor(text: $editor.text, takesFocus: takesFocus, onFiles: editor.add(_:), onPicture: editor.add(picture:))
            .overlay(alignment: .topLeading) {
                if editor.text.isEmpty {
                    Text("Paste a chat message or an email. You can also drop a screenshot, an Excel or CSV file, or a voice note here.")
                        .font(.system(size: 15)).foregroundStyle(Theme.third).padding(.horizontal, 14).padding(.vertical, 12)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
    }
}

/// Files, pictures and voice notes of a draft, with what's still being read.
struct DraftFiles: View {
    let editor: DraftEditor

    var body: some View {
        if !editor.files.isEmpty || !editor.voiceNotes.isEmpty || editor.filesComing > 0 {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                ForEach(editor.files) { DraftFile(editor: editor, file: $0) }
                ForEach(editor.voiceNotes) { VoiceNoteRow(editor: editor, note: $0) }
                if editor.filesComing > 0 {
                    HStack(spacing: 9) { ProgressView().controlSize(.small); Text("Reading the file").font(.control) }
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).padding(5).ledgerPanel()
                }
            }
        }
    }
}

private struct DraftFile: View {
    let editor: DraftEditor
    let file: Source
    @State private var picture: NSImage?

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            if let picture {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: 46, height: 34).clipped()
                    .overlay(Rectangle().strokeBorder(Theme.control, lineWidth: 1)).accessibilityHidden(true)
            } else {
                Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Theme.second).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(file.originalName ?? "Pasted file").font(.control).lineLimit(1).truncationMode(.middle)
                Text(file.kind == .audio ? "\u{201C}\(file.text ?? "")\u{201D}" : file.detail).font(.small).foregroundStyle(Theme.second).lineLimit(2)
            }.help(file.kind == .audio ? file.text ?? "" : file.originalName ?? "")
            Spacer(minLength: 0)
            IconButton(title: "Remove \(file.originalName ?? "this file")", symbol: "xmark") { editor.remove(file) }
        }
        .frame(minHeight: 34).padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 5).ledgerPanel()
        .task(id: file.id) {
            guard file.kind == .image, let path = file.readablePath else { return }
            let url = editor.model.assistant.paths.absolute(path)
            guard let small = await Thumbnail.make(url, size: 120) else { return }
            picture = NSImage(cgImage: small, size: .zero)
        }
    }
    private var symbol: String {
        switch file.kind {
        case .image: "photo"
        case .table: "tablecells"
        case .audio: "waveform"
        case .text, .transcript: "doc.text"
        }
    }
}

/// Small pictures, made away from the main thread.
enum Thumbnail {
    static func make(_ url: URL, size: Int) async -> CGImage? {
        await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
        }.value
    }
}

private struct VoiceNoteRow: View {
    let editor: DraftEditor
    let note: DraftEditor.VoiceNote

    var body: some View {
        HStack(spacing: 9) {
            if note.problem == nil { ProgressView().controlSize(.small).frame(width: 22) } else {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.risk).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(note.name).font(.control).lineLimit(1).truncationMode(.middle)
                Text(note.problem ?? "Turning speech into text on this Mac").font(.small)
                    .foregroundStyle(note.problem == nil ? Theme.second : Theme.risk).fixedSize(horizontal: false, vertical: true)
                if note.problem != nil { Button("Try again") { editor.listenAgain(to: note) }.buttonStyle(.textLink).font(.small) }
            }
            Spacer(minLength: 0)
            IconButton(title: note.problem == nil ? "Stop reading \(note.name)" : "Remove \(note.name)", symbol: "xmark") { editor.forget(note) }
        }.frame(minHeight: 34).padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 5).ledgerPanel()
    }
}

struct ProjectPicker: View {
    @Bindable var editor: DraftEditor
    @Environment(AppModel.self) private var model
    var body: some View {
        Picker("Project", selection: $editor.projectID) {
            Text("Choose a project").tag(RowID?.none)
            Divider()
            ForEach(model.projects) { Text($0.name).tag(Optional($0.id)) }
        }.labelsHidden()
    }
}

/// The app's guess, which counts for nothing until the user takes it (PRJ-3).
struct SuggestedProject: View {
    let editor: DraftEditor
    @Environment(AppModel.self) private var model
    var body: some View {
        if editor.projectID == nil, editor.hasContent, let id = editor.suggestion, let name = model.project(id)?.name {
            HStack(spacing: 10) {
                WaitingTag(title: "Please check")
                Text(model.projects.count == 1 ? "Is this for \(name)?" : "This looks like \(name), going by the words in it.")
                    .font(.control).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Use \(name)") { editor.projectID = id }.buttonStyle(.small).keyboardShortcut("u").help("Use \(name) (⌘U)")
            }
        }
    }
}
