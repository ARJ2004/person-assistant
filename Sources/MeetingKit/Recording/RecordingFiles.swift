import Foundation

/// Getting rid of a recording's audio. The text made from it isn't touched.
public enum RecordingFiles {
    public struct DeleteError: LocalizedError {
        public let left: [URL]
        public var errorDescription: String? {
            "\(left.count) audio \(left.count == 1 ? "file" : "files") couldn't be deleted. Quit other apps that may be playing them and try again."
        }
    }

    /// Deletes a recording's audio at once, without the Trash, and checks that it's gone. The folder
    /// goes too when nothing else is in it.
    public static func delete(_ recording: RecordingResult) throws {
        let urls = (recording.micPieces + recording.callPieces).map(\.url)
        try remove(urls)
        for folder in Set(urls.map { $0.deletingLastPathComponent() }) { removeIfEmpty(folder) }
    }

    /// Deletes every piece in a recording's folder, including any that never made it into a result.
    public static func deleteAudio(in folder: URL) throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try remove(files.filter { PieceName(fileName: $0.lastPathComponent) != nil })
        removeIfEmpty(folder)
    }

    private static func remove(_ urls: [URL]) throws {
        let files = FileManager.default
        for url in urls { try? files.removeItem(at: url) }
        let left = urls.filter { files.fileExists(atPath: $0.path) }
        guard left.isEmpty else { throw DeleteError(left: left) }
    }

    private static func removeIfEmpty(_ folder: URL) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path),
              names.allSatisfy({ $0 == ".DS_Store" })
        else { return }
        try? files.removeItem(at: folder)
    }
}
