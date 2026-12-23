import AppKit
import AssistantCore
import SwiftUI

/// The folders of a project, with what's wrong with one when it can't be used.
struct FolderList: View {
    let folders: [URL]
    /// The branch each folder is on, by path, where it's known.
    var branches: [String: String] = [:]
    let remove: (URL) -> Void
    var chooseAgain: ((URL) -> Void)?
    var makeFirst: ((URL) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(folders.enumerated()), id: \.element) { index, folder in
                if index > 0 { Rule() }
                row(folder, isFirst: index == 0)
            }
        }.ledgerPanel()
    }

    private func row(_ folder: URL, isFirst: Bool) -> some View {
        let isThere = FolderFacts.exists(folder)
        return HStack(spacing: 11) {
            Image(systemName: isThere ? "folder" : "exclamationmark.triangle").font(.system(size: 15))
                .foregroundStyle(isThere ? Theme.second : Theme.risk).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.lastPathComponent).font(.readingStrong)
                Text((folder.path as NSString).abbreviatingWithTildeInPath).font(.code).foregroundStyle(Theme.second)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if isThere {
                Text(detail(folder, isFirst: isFirst)).font(.small).foregroundStyle(Theme.second).multilineTextAlignment(.trailing)
            } else {
                Text("Moved or renamed").font(.small).foregroundStyle(Theme.risk)
                if let chooseAgain { Button("Choose it again") { chooseAgain(folder) }.buttonStyle(.small) }
            }
            IconButton(title: "Take \(folder.lastPathComponent) out of this project", symbol: "xmark") { remove(folder) }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }.disabled(!isThere)
            if let makeFirst, !isFirst { Button("Make This the Main Folder") { makeFirst(folder) } }
        }
    }
    private func detail(_ folder: URL, isFirst: Bool) -> String {
        let git = branches[folder.path].map { "Git repository, \($0) branch" } ?? (FolderFacts.isRepository(folder) ? "Git repository" : "Not a Git repository")
        return isFirst && folders.count > 1 ? "Main folder. \(git)" : git
    }
}

enum FolderFacts {
    static func exists(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
    static func isRepository(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) }
}

/// Takes folders dropped from Finder.
struct FolderDrop: ViewModifier {
    let add: ([URL]) -> Void
    @State private var isOver = false
    func body(content: Content) -> some View {
        content.dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { $0.isFileURL && FolderFacts.exists($0) }
            add(folders)
            return !folders.isEmpty
        } isTargeted: { isOver = $0 }
            .overlay { if isOver { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.link, lineWidth: 2) } }
    }
}

/// Whether the list of blocked files covers a file, read the way the AI's program reads it: a name with no slash fits in any folder.
enum BlockedFiles {
    static func cover(_ path: String, by patterns: [String]) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return false }
        return patterns.contains { pattern in
            if pattern.hasSuffix("/**") {
                let folder = String(pattern.dropLast(3))
                return parts.dropLast().contains { fits($0, folder) } || path.hasPrefix(folder + "/") || path.contains("/" + folder + "/")
            }
            return pattern.contains("/") ? path == pattern || path.hasSuffix("/" + pattern) || fits(path, pattern) : fits(name, pattern)
        }
    }
    private static func fits(_ text: String, _ pattern: String) -> Bool { fnmatch(pattern, text, 0) == 0 }
}

/// Files that seem to hold live passwords. Only their names are known and shown.
struct SecretFilesNote: View {
    let files: [String]
    let folders: [URL]
    /// Given when runs may still read these files. Nil when they're blocked already.
    var block: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if block != nil { WaitingTag(title: "Please check") }
            Text(files.count == 1 ? "One file looks like it holds live passwords or keys" : "\(files.count) files look like they hold live passwords or keys")
                .font(.section)
            ForEach(files.prefix(8), id: \.self) { Text($0).font(.code).textSelection(.enabled) }
            if files.count > 8 { Text("and \(files.count - 8) more").font(.small) }
            Text(advice)
                .font(.reading).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if let block { Button(files.count == 1 ? "Block it" : "Block them", action: block).buttonStyle(.small) }
                Button("Show in Finder", action: show).buttonStyle(.small)
            }.padding(.top, 4)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(block == nil ? Theme.panel : Theme.markerSoft, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }
    private var advice: String {
        let one = files.count == 1
        return block == nil
            ? "Runs are blocked from reading \(one ? "it" : "them"). It's safer to move \(one ? "it" : "them") out of the folder."
            : "Runs may read \(one ? "it" : "them") now, and what they read goes to the AI. Block \(one ? "it" : "them"), or move \(one ? "it" : "them") out of the folder."
    }
    private func show() {
        let found = files.compactMap { file in
            folders.map { $0.appendingPathComponent(file) }.first { FileManager.default.fileExists(atPath: $0.path) }
        }
        NSWorkspace.shared.activateFileViewerSelecting(found.isEmpty ? folders : found)
    }
}
