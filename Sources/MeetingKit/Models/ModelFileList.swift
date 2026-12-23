import Foundation

/// One file of a model: where to get it, where it goes, and how to know that it's right.
struct ModelFile: Equatable, Sendable {
    enum Checksum: Equatable, Sendable {
        /// Large files, by the SHA-256 of their content.
        case sha256(String)
        /// Small files, by their git blob id.
        case gitBlob(String)
    }

    let url: URL
    /// Relative to the model's folder.
    let path: String
    let size: Int64
    let checksum: Checksum
}

/// Asks Hugging Face which files a model has.
enum ModelFileList {
    static let host = "https://huggingface.co"

    private struct Entry: Decodable {
        struct Large: Decodable { let oid: String; let size: Int64 }
        let type: String
        let path: String
        let size: Int64
        let oid: String
        let lfs: Large?
    }

    static func files(of model: SpeechModel, session: URLSession) async throws -> [ModelFile] {
        var result: [ModelFile] = []
        for source in model.sources {
            let entries = try await entries(of: source, session: session)
            let files = try files(from: entries, source: source)
            if files.isEmpty || (source.files.map { $0.count != files.count } ?? false) {
                throw ModelStoreError.changedOnServer
            }
            result += files
        }
        return result
    }

    static func listingURL(_ source: ModelSource) throws -> URL {
        var path = "\(host)/api/models/\(source.repository)/tree/\(source.revision)"
        if let folder = source.folder { path += "/" + folder }
        guard let url = URL(string: path + (source.folder == nil ? "" : "?recursive=true")) else {
            throw ModelStoreError.changedOnServer
        }
        return url
    }

    private static func entries(of source: ModelSource, session: URLSession) async throws -> [Entry] {
        let (data, response) = try await session.data(from: listingURL(source))
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw ModelStoreError.server(0) }
        guard status == 200 else { throw ModelStoreError.server(status) }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            throw ModelStoreError.changedOnServer
        }
        return entries
    }

    private static func files(from entries: [Entry], source: ModelSource) throws -> [ModelFile] {
        let prefix = source.folder.map { $0 + "/" } ?? ""
        return try entries.compactMap { entry in
            guard entry.type == "file", entry.path.hasPrefix(prefix) else { return nil }
            let inside = String(entry.path.dropFirst(prefix.count))
            if let wanted = source.files, !wanted.contains(inside) { return nil }
            guard isSafe(entry.path) else { throw ModelStoreError.changedOnServer }
            let encoded = entry.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entry.path
            guard let url = URL(string: "\(host)/\(source.repository)/resolve/\(source.revision)/\(encoded)") else {
                throw ModelStoreError.changedOnServer
            }
            return ModelFile(
                url: url,
                path: source.keepsPath ? entry.path : inside,
                size: entry.lfs?.size ?? entry.size,
                checksum: entry.lfs.map { .sha256($0.oid) } ?? .gitBlob(entry.oid)
            )
        }
    }

    /// A path from a server must never lead outside the model's folder.
    static func isSafe(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
            && path.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
