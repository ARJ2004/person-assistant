import AssistantCore
import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(AppDelegate.self) private var delegate: AppDelegate?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 9) {
                        LedgerMark()
                        Text("Personal Assistant").font(.controlStrong)
                    }.padding(.horizontal, 8)
                    newRequest
                    places
                    projects
                }.padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 16)
            }
            VStack(alignment: .leading, spacing: 6) {
                RecordingStrip()
                if delegate?.isFinishing == true {
                    Label("Quits by itself when the running work is done", systemImage: "hourglass").font(.small).foregroundStyle(Theme.second)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                }
                EngineLine()
                SidebarRow(title: "Settings", symbol: "gearshape", isSelected: model.screen == .settings) { model.screen = .settings }
            }.padding(.horizontal, 12).padding(.vertical, 12)
        }
        .padding(.top, 1)
        .background(Theme.sidebar)
        .accessibilityElement(children: .contain).accessibilityLabel("Main")
    }

    private var newRequest: some View {
        Button { delegate?.quickPaste.show() } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                Text("New request").font(.controlStrong)
                Spacer(minLength: 4)
                Text(model.settings.shortcut.label).font(.small).foregroundStyle(Theme.second)
            }
            .padding(.horizontal, 9).frame(minHeight: 34).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).help("Paste what a client sent. \(model.settings.shortcut.label) does the same from any app.")
    }

    private var places: some View {
        VStack(alignment: .leading, spacing: 2) {
            SidebarRow(title: "Home", symbol: "house", count: model.attention.count, isSelected: model.screen == .home) { model.screen = .home }
            SidebarRow(title: "Chat", symbol: "bubble.left.and.bubble.right", isSelected: isChat) { model.screen = .chat(nil) }
            SidebarRow(title: "Meetings", symbol: "waveform", isSelected: isMeeting) { model.screen = .meetings }
            SidebarRow(title: "Past requests", symbol: "clock", isSelected: model.screen == .history) { model.screen = .history }
        }
    }
    private var isChat: Bool { if case .chat = model.screen { true } else { false } }
    private var isMeeting: Bool {
        switch model.screen {
        case .meetings, .meeting: true
        default: false
        }
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Projects").font(.smallStrong).foregroundStyle(Theme.third).accessibilityAddTraits(.isHeader)
                Spacer()
                IconButton(title: "Add a project", symbol: "plus") { model.isAddingProject = true }
            }.padding(.leading, 8)
            ForEach(model.projects) { project in ProjectRow(project: project) }
            if model.projects.isEmpty {
                Text("Add a project to start.").font(.small).foregroundStyle(Theme.second).padding(.horizontal, 8)
            }
        }
    }
}

private struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        SidebarRow(title: project.name, symbol: "folder", count: model.waitingCount(in: project.id), isSelected: isSelected) {
            model.screen = .project(project.id)
        }
        .contextMenu { Button("Project Settings") { model.screen = .projectSettings(project.id) } }
        .accessibilityAction(named: "Project settings") { model.screen = .projectSettings(project.id) }
    }
    private var isSelected: Bool { model.screen == .project(project.id) || model.screen == .projectSettings(project.id) }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    var count = 0
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 18)
                Text(title).font(isSelected ? .controlStrong : .control).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                WaitingCount(count: count)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .background(isSelected ? Theme.ink.opacity(0.1) : isHovered ? Theme.ink.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }.help(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Whether the AI the app runs through is ready, and how full its plan is when it says.
private struct EngineLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.settings.engine
        VStack(alignment: .leading, spacing: 4) {
            if let trouble = model.trouble(with: engine), !trouble.endsByItself {
                needsYou(trouble)
            } else if model.trouble(with: engine) != nil {
                line("\(engine.subscriptionName) plan limit reached. Work goes on by itself later.", "gauge.high").padding(.horizontal, 8)
            } else if model.probes[engine] != nil {
                line("\(engine.programName) is ready", "checkmark").padding(.horizontal, 8)
            } else { line("Looking for \(engine.programName)", "circle.dotted").padding(.horizontal, 8) }
            if model.trouble(with: engine) == nil, let usage = planUsage(of: engine), usage.isWarning {
                line(usage.used.map { "Plan is \($0.formatted(.percent.precision(.fractionLength(0)))) used" } ?? "Plan is nearly used up", "gauge.high").padding(.horizontal, 8)
            }
        }.foregroundStyle(Theme.second)
    }
    /// Yellow, because nothing can run before the user has done it.
    private func needsYou(_ trouble: EngineTrouble) -> some View {
        Button { model.screen = .settings } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12, weight: .medium)).padding(.top, 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(trouble.short).font(.controlStrong)
                    Text(model.checking.contains(trouble.engine) ? "Checking again" : "Work waits until then. See how.").font(.small)
                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.onMarker).padding(.horizontal, 8).padding(.vertical, 7)
            .background(Theme.marker, in: RoundedRectangle(cornerRadius: 6)).contentShape(RoundedRectangle(cornerRadius: 6)).hoverShade()
        }.buttonStyle(.plain).help("\(trouble.need). Settings shows what to do.")
    }
    /// The usage comes with a run's events, and those change `live`.
    private func planUsage(of engine: EngineID) -> PlanUsage? {
        _ = model.live.count
        return model.assistant.live.planUsage(of: engine)
    }
    private func line(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.small).fixedSize(horizontal: false, vertical: true)
    }
}
