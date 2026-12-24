import AssistantCore
import SwiftUI

/// Every request, with search, filters and a table that sorts (HIS-2 to HIS-4).
struct PastRequestsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppDelegate.self) private var delegate: AppDelegate?
    @State private var text = ""
    @State private var project: RowID?
    @State private var type: RequestType?
    @State private var state: RequestState?
    @State private var rows: [PastRow] = []
    @State private var selection: RowID?
    @State private var order = [KeyPathComparator(\PastRow.updatedAt, order: .reverse)]
    @State private var deleting: PastRow?
    @FocusState private var focus: Place?
    private enum Place { case search, table }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Past requests").font(.screenTitle).accessibilityAddTraits(.isHeader)
            filters
            if rows.isEmpty { nothing } else { table }
            footer
        }
        .padding(.horizontal, 36).padding(.top, 20).padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.window)
        .background { Button("Search") { focus = .search }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
        .onAppear { focus = .search }
        .onChange(of: model.revision, initial: true, search)
        .onChange(of: [project, type?.rawValue, state?.rawValue]) { search() }
        .onChange(of: order) { rows.sort(using: order) }
        // A short wait, so a search isn't done for every letter.
        .task(id: text) {
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            search()
        }
        .confirmationDialog("Delete \"\(deleting?.title ?? "")\"?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { row in
            Button("Delete Request", role: .destructive) { model.perform { try await model.assistant.deleteRequest(row.id) } }
        } message: { _ in
            Text("Its messages, files, answers, brief, report and chats are deleted from this Mac for good. The project's code isn't touched.")
        }
    }

    private var filters: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Search messages, briefs, answers and reports").font(.smallStrong)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.second).accessibilityHidden(true)
                    TextField("Search", text: $text, prompt: Text.prompt("For example: delivery date")).textFieldStyle(.plain).font(.reading).focused($focus, equals: .search)
                        .onSubmit { selection = selection ?? rows.first?.id; focus = .table }
                        .accessibilityLabel("Search messages, briefs, answers and reports")
                    if !text.isEmpty { IconButton(title: "Clear the search", symbol: "xmark.circle.fill") { text = "" } }
                }
                .padding(.leading, 10).padding(.trailing, text.isEmpty ? 10 : 0).frame(minHeight: 32)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
            }.frame(minWidth: 140).layoutPriority(1)
            filter("Project", "All projects", $project, model.projects.map { ($0.id, $0.name) })
            filter("Type", "All types", $type, RequestType.allCases.map { ($0, $0.label) })
            filter("State", "All states", $state, RequestState.allCases.map { ($0, $0.label) })
        }
    }
    private func filter<Value: Hashable>(_ title: String, _ all: String, _ value: Binding<Value?>, _ choices: [(Value, String)]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.smallStrong)
            Picker(title, selection: value) {
                Text(all).tag(Value?.none)
                Divider()
                ForEach(choices, id: \.0) { Text($0.1).tag(Optional($0.0)) }
            }.labelsHidden().frame(minHeight: 32)
        }.frame(minWidth: 110, maxWidth: 150)
    }

    private var table: some View {
        Table(rows, selection: $selection, sortOrder: $order) {
            TableColumn("Request", value: \.title) { Text($0.title).font(.readingStrong).lineLimit(1).help($0.title) }.width(min: 150, ideal: 280)
            TableColumn("Project", value: \.project) { Text($0.project).font(.control).lineLimit(1).help($0.project) }.width(min: 70, ideal: 95)
            TableColumn("Type", value: \.type) { Text($0.type).font(.control).lineLimit(1) }.width(min: 70, ideal: 88)
            TableColumn("From", value: \.sender) { Text($0.sender).font(.control).lineLimit(1).help($0.sender) }.width(min: 60, ideal: 115)
            TableColumn("State", value: \.stateName) { row in
                // The same words as on Home, so a request that waits isn't called something else here.
                if let item = row.waiting { WaitingTag(title: item.shortLabel, symbol: item.symbol) } else { StateLabel(state: row.state) }
            }.width(min: 125, ideal: 142)
            TableColumn("Last activity", value: \.updatedAt) {
                Text(When.words($0.updatedAt)).font(.control).foregroundStyle(Theme.second).lineLimit(1)
            }.width(min: 95, ideal: 130)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false)).scrollContentBackground(.hidden).background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
        .focused($focus, equals: .table)
        .contextMenu(forSelectionType: RowID.self) { ids in
            if let row = row(ids.first) {
                Button("Open") { open(row) }
                Button("Export as Markdown…") { export(row) }
                Button("Copy as Markdown") { copy(row) }
                Divider()
                Button("Delete…", role: .destructive) { deleting = row }
            }
        } primaryAction: { ids in if let row = row(ids.first) { open(row) } }
        .onKeyPress(.return) {
            guard let row = row(selection) else { return .ignored }
            open(row)
            return .handled
        }
        .onDeleteCommand { deleting = row(selection) }
    }

    private var nothing: some View {
        EmptyNote(title: isFiltered ? "Nothing matches" : "No requests yet",
                  detail: isFiltered ? "Try fewer words, or set the filters back to all." : "Everything you ask for is kept here, with its report and what you decided.")
            .frame(maxHeight: .infinity, alignment: .top)
    }
    private var isFiltered: Bool { !text.isEmpty || project != nil || type != nil || state != nil }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(rows.count >= 500 ? "The newest 500 requests" : Counted.of(rows.count, "request")).font(.control).foregroundStyle(Theme.second)
            Spacer()
            if let row = row(selection) {
                Button("Delete…") { deleting = row }.buttonStyle(.small)
                Button("Export as Markdown…") { export(row) }.buttonStyle(.small).keyboardShortcut("e")
                Button("Open") { open(row) }.buttonStyle(AppButtonStyle(kind: .main, isSmall: true))
            } else if !rows.isEmpty {
                Text("Double-click a request to open it").font(.control).foregroundStyle(Theme.second)
            }
        }.frame(minHeight: 28)
    }

    // MARK: Doing

    private func search() {
        do {
            let names = Dictionary(uniqueKeysWithValues: (model.projects + ((try? model.store.projects(archived: true)) ?? [])).map { ($0.id, $0.name) })
            let waiting = Dictionary(model.attention.compactMap { item in item.requestID.map { ($0, item) } }) { first, _ in first }
            rows = try model.store.search(text, project: project, type: type, state: state).map { request in
                PastRow(request: request, title: model.store.name(of: request), project: request.projectID.flatMap { names[$0] } ?? "None", waiting: waiting[request.id])
            }.sorted(using: order)
            if let selection, !rows.contains(where: { $0.id == selection }) { self.selection = nil }
        } catch { model.problem = error.localizedDescription }
    }
    private func row(_ id: RowID?) -> PastRow? { id.flatMap { id in rows.first { $0.id == id } } }
    private func open(_ row: PastRow) {
        if row.state == .draft, let delegate { delegate.quickPaste.show(draft: row.id) } else { model.screen = .request(row.id) }
    }
    private func export(_ row: PastRow) {
        model.perform { try FilePanels.export(row.id, named: row.title, from: model.assistant) }
    }
    private func copy(_ row: PastRow) {
        model.perform {
            let markdown = try model.assistant.markdown(for: row.id)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(markdown, forType: .string)
        }
    }
}

struct PastRow: Identifiable {
    let id: RowID
    let title: String
    let project: String
    let type: String
    let sender: String
    let state: RequestState
    let updatedAt: Date
    /// What it waits on the user for.
    let waiting: AttentionItem?
    var stateName: String { waiting?.shortLabel ?? state.label }

    init(request: Request, title: String, project: String, waiting: AttentionItem?) {
        self.waiting = waiting
        id = request.id
        self.title = title
        self.project = project
        type = request.type?.label ?? "Not sorted"
        sender = request.sender
        state = request.state
        updatedAt = request.updatedAt
    }
}
