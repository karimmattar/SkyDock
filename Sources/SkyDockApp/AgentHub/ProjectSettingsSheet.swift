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
                Image(systemName: "folder.badge.gearshape")
                    .font(.system(size: 22))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(name) Project").font(.title3.weight(.semibold))
                    Text((path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            VStack(alignment: .leading, spacing: DS.Space.xs) {
                Text("Instructions").font(.headline)
                TextEditor(text: $instructions)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 150)
                    .background(RoundedRectangle.continuous(DS.Radius.group).fill(Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle.continuous(DS.Radius.group).strokeBorder(Color.primary.opacity(0.1)))
                    .accessibilityLabel("Project instructions")
                Text("Every new chat in this folder sends these to the agent with its first message, such as how to build and test, or the style to follow.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("New chats start with").font(.headline)
                Grid(alignment: .leading, horizontalSpacing: DS.Space.m, verticalSpacing: DS.Space.s) {
                    GridRow {
                        Text("Agent").foregroundStyle(.secondary)
                        Picker("Agent", selection: $provider) {
                            Text("The one you pick").tag(AgentProvider?.none)
                            Divider()
                            ForEach(AgentProvider.allCases) { item in
                                Text("\(item.displayName) · \(item.agentName)").tag(AgentProvider?.some(item))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280, alignment: .leading)
                    }
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Picker("Model", selection: $model) {
                            Text("The agent's default").tag("")
                            if !models.isEmpty { Divider() }
                            ForEach(models) { item in Text(item.name).tag(item.id) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280, alignment: .leading)
                        .disabled(provider == nil)
                    }
                    GridRow {
                        Text("Permissions").foregroundStyle(.secondary)
                        Picker("Permissions", selection: $permissionMode) {
                            Text("The agent's default").tag("")
                            if !modes.isEmpty { Divider() }
                            ForEach(modes, id: \.id) { mode in Text(mode.name).tag(mode.id) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 280, alignment: .leading)
                        .disabled(provider == nil)
                    }
                }
                Text(provider == nil
                     ? "Pick an agent to choose its model and permissions here. Each agent names its own."
                     : "Chats with another agent use that agent's own defaults; the instructions apply to every agent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
