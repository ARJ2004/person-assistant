import AssistantCore
import Foundation

/// What a chat shows, in order: messages, and what was looked up in the database for the answers.
enum ChatItem: Identifiable, Equatable {
    case message(ChatMessage)
    case lookup(Lookup)
    var id: RowID {
        switch self {
        case .message(let message): message.id
        case .lookup(let lookup): lookup.id
        }
    }

    /// A look-up comes after the message that asked for it. A message that holds nothing but a query is left out.
    static func all(_ messages: [ChatMessage], _ lookups: [Lookup]) -> [ChatItem] {
        var result: [ChatItem] = [], rest = lookups[...]
        for message in messages {
            let earlier = rest.prefix { $0.createdAt < message.createdAt }
            result += earlier.map(ChatItem.lookup)
            rest = rest.dropFirst(earlier.count)
            if message.author != .assistant || !ChatText.shown(message.text).isEmpty { result.append(.message(message)) }
        }
        return result + rest.map(ChatItem.lookup)
    }
}

enum ChatText {
    /// Without the blocks marked "lookup", which are for the app and shown as rows of their own. Also while one still arrives.
    static func shown(_ text: String) -> String {
        guard text.contains("lookup") else { return text }
        var kept: [String] = [], fence: Substring?
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.allSatisfy({ $0 == "`" }) { fence = nil }
            } else if let match = trimmed.wholeMatch(of: #/(`{3,})\s*lookup\b.*/#) { fence = match.1 } else { kept.append(line) }
        }
        return kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ChatRows {
    /// What to show. A question that was sent again after a problem is shown once, in its new place.
    static func visible(_ messages: [ChatMessage]) -> [ChatMessage] {
        var hidden: Set<RowID> = []
        for (index, message) in messages.enumerated() where message.author == .user {
            guard let next = messages[(index + 1)...].firstIndex(where: { $0.author == .user }), messages[next].text == message.text,
                  let problem = messages[index..<next].last(where: { $0.author == .problem }) else { continue }
            hidden.formUnion([message.id, problem.id])
        }
        return messages.filter { !hidden.contains($0.id) }
    }

    /// The question to send again. Only when the last thing in the chat is a problem.
    static func questionToRetry(_ messages: [ChatMessage]) -> String? {
        messages.last?.author == .problem ? messages.last { $0.author == .user }?.text : nil
    }
}

/// Keeps the newest text in view while it arrives, and lets go as soon as the user scrolls up to read.
struct ScrollFollower: Equatable {
    struct Sight: Equatable {
        /// How far down the view is scrolled.
        var top: CGFloat
        var content: CGFloat
        var view: CGFloat
        var below: CGFloat { content - view - top }
    }

    private(set) var isFollowing = true
    private var last: Sight?
    /// Close enough to the end to count as being there.
    private static let near: CGFloat = 40

    /// Takes what is seen now, and says whether to go to the end.
    mutating func saw(_ sight: Sight) -> Bool {
        defer { last = sight }
        if let last {
            // Text that got shorter, or a new window size, also moves the view. That isn't the user.
            let isUser = sight.top < last.top - 1 && sight.content >= last.content && sight.view == last.view
            if sight.below <= Self.near { isFollowing = true } else if isUser { isFollowing = false }
        }
        return isFollowing && sight.below > 1
    }

    mutating func follow() { isFollowing = true }
}

/// Finds chats by title and by what was said in them.
enum ChatSearch {
    static func matches(_ chats: [ChatThread], _ words: String, in store: Store) -> Set<RowID> {
        let words = words.split(whereSeparator: \.isWhitespace).map(String.init)
        func holds(_ text: String) -> Bool { words.allSatisfy { text.localizedStandardContains($0) } }
        return Set(chats.filter { chat in
            if holds(chat.title) { return true }
            guard !Task.isCancelled else { return false }
            return ((try? store.messages(of: chat.id)) ?? []).contains { $0.author != .problem && holds($0.text) }
        }.map(\.id))
    }
}
