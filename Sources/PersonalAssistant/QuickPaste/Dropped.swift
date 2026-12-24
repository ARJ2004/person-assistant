import AppKit
import AssistantCore
import UniformTypeIdentifiers

/// Reads files and pictures from the clipboard or a drag. Plain text is left to the text view.
enum Dropped {
    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    static func canTake(_ board: NSPasteboard) -> Bool {
        board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || board.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            || hasPictureOnly(board)
    }

    /// True when there was something to take. Files that another app still has to write arrive a moment later.
    @MainActor
    static func take(_ board: NSPasteboard, files: @escaping @MainActor ([URL]) -> Void, picture: @MainActor (Data) -> Void) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            files(urls)
            return true
        }
        if let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            receive(promises, files: files)
            return true
        }
        if hasPictureOnly(board), let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            picture(data)
            return true
        }
        return false
    }

    /// Excel puts a picture of the cells beside their text. The text is what the user means then.
    private static func hasPictureOnly(_ board: NSPasteboard) -> Bool {
        board.availableType(from: [.string]) == nil && board.availableType(from: [.png, .tiff]) != nil
    }

    private static func receive(_ promises: [NSFilePromiseReceiver], files: @escaping @MainActor ([URL]) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dropped-\(newID())", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for promise in promises {
            promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                guard error == nil else { return }
                Task { @MainActor in files([url]) }
            }
        }
    }
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()
}

/// Takes files dropped anywhere on the window around the text field.
final class DropArea: NSView {
    var onFiles: @MainActor ([URL]) -> Void = { _ in }
    var onPicture: @MainActor (Data) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Dropped.types)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { Dropped.canTake(sender.draggingPasteboard) ? .copy : [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Dropped.take(sender.draggingPasteboard, files: onFiles, picture: onPicture)
    }
}
