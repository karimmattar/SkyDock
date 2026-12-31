import AppKit
import SwiftUI
import SkyDockKit

/// Opens the project settings of a folder.
struct ProjectRef: Identifiable, Equatable {
    let path: String
    var id: String { path }
}

/// A folder's project settings: instructions every new chat there starts with, and the agent,
/// model and permissions it starts on. Saved in SkyDock's agent service (`projects.set`).
struct ProjectSettingsSheet: View {
    let path: String
    @ObservedObject var hub: AgentHub
    let done: () -> Void
    @State private var instructions = ""
    @State private var provider: AgentProvider?
    @State private var model = ""
    @State private var permissionMode = ""
    @State private var saving = false
    @State private var error: String?
    @State private var loaded = false

    private var name: String { (path as NSString).lastPathComponent }
    private var existing: ProjectSettings? { hub.project(for: path) }

    private var models: [AgentModelInfo] {
        guard let provider else { return [] }
        var list = hub.status(of: provider)?.models ?? []
        if !model.isEmpty, !list.contains(where: { $0.id == model }) { list.append(AgentModelInfo(id: model, name: model)) }
        return list
    }

    private var modes: [SessionModeInfo] {
        guard let provider else { return [] }
        let reported = hub.status(of: provider)?.modes ?? []
        return reported.isEmpty ? ProviderCatalog.profile(for: provider).knownModes : reported
    }

    private var draft: ProjectSettings {
        ProjectSettings(path: path, instructions: instructions, provider: provider,
                        model: provider == nil || model.isEmpty ? nil : model,
                        permissionMode: provider == nil || permissionMode.isEmpty ? nil : permissionMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            HStack(spacing: DS.Space.m) {
                UITile(symbol: "folder.badge.gearshape", size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(name) Project").font(.title3.weight(.semibold))
                    Text((path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(Color.uiMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Instructions").font(.body.weight(.medium))
                TextArea(text: $instructions, prompt: "Run make test before you finish. Follow the style in docs/style.md.",
                         minHeight: 140)
                    .accessibilityLabel("Project instructions")
                Text("Every new chat in this folder sends these to the agent with its first message, such as how to build and test, or the style to follow.")
                    .font(.caption)
                    .foregroundStyle(Color.uiMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            UISection("New chats start with", footer: provider == nil
                      ? "Pick an agent to choose its model and permissions here. Each agent names its own."
                      : "Chats with another agent use that agent's own defaults; the instructions apply to every agent.") {
                SelectRow("Agent", selection: $provider,
                          options: [(AgentProvider?.none, "The one you pick")]
                              + AgentProvider.allCases.map { (AgentProvider?.some($0), "\($0.displayName) · \($0.agentName)") },
                          dividerAfter: 0)
                SelectRow("Model", selection: $model, options: [("", "The agent's default")] + models.map { ($0.id, $0.name) },
                          dividerAfter: 0)
                    .disabled(provider == nil)
                SelectRow("Permissions", selection: $permissionMode,
                          options: [("", "The agent's default")] + modes.map { ($0.id, $0.name) }, dividerAfter: 0)
                    .disabled(provider == nil)
            }

            if let error { StatusNote(text: error, kind: .error).font(.callout) }

            HStack {
                if existing != nil {
                    Button("Clear All", role: .destructive) {
                        instructions = ""
                        provider = nil
                        model = ""
                        permissionMode = ""
                    }
                }
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || !hub.isConnected)
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 520)
        .uiWindow()
        .onAppear(perform: load)
        .onChange(of: provider) { _ in
            guard loaded else { return }
            // Models and modes belong to one agent.
            model = ""
            permissionMode = ""
        }
    }

    private func load() {
        if let existing {
            instructions = existing.instructions
            provider = existing.provider
            model = existing.model ?? ""
            permissionMode = existing.permissionMode ?? ""
        }
        if let provider, hub.status(of: provider) == nil { hub.reloadProviders() }
        DispatchQueue.main.async { loaded = true }
    }

    private func save() {
        saving = true
        error = nil
        hub.saveProject(draft) { failure in
            saving = false
            if let failure { error = failure } else { done() }
        }
    }
}
