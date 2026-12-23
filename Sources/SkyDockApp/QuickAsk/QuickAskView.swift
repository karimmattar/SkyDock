import AppKit
import SwiftUI
import SkyDockKit

/// The Quick Ask panel under the notch: a question, the text you selected, the model, and the
/// answer as it streams in.
struct QuickAskView: View {
    @ObservedObject var model: QuickAskModel
    /// Renders blur within the window (snapshots have nothing behind them to blur).
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    @FocusState private var fieldFocused: Bool

    static let width: CGFloat = 580
    static let cornerRadius: CGFloat = 18
    static let answerHeight: CGFloat = 300

    /// The panel's height for what it shows (the window is sized to fit, so no empty glass
    /// swallows clicks).
    static func height(for model: QuickAskModel) -> CGFloat {
        var height: CGFloat = 56 + 38
        if model.showsSelection || (model.phase == .asking && model.selection == nil && !model.canReadSelection) { height += 34 }
        if model.phase == .answering { height += answerHeight }
        if model.error != nil || model.needsProvider { height += 30 }
        return height
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.showsSelection, let selection = model.selection {
                selectionChip(selection)
            } else if model.phase == .asking, model.selection == nil, !model.canReadSelection {
                Button(action: model.allowReadingSelection) {
                    Label("Allow Accessibility to ask about selected text", systemImage: "text.cursor")
                }
                .buttonStyle(.link)
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: 34)
            }
            if model.phase == .answering {
                Divider().opacity(0.6)
                answerArea
            }
            if model.needsProvider {
                notice {
                    Text("Add a model provider in Settings → AI → Models to ask a model.")
                    Button("Open Settings", action: model.openGatewaySettings).buttonStyle(.link)
                }
            } else if let error = model.error {
                notice { Text(error).foregroundStyle(Color.orange).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Divider().opacity(0.6)
            footer
        }
        .frame(width: Self.width)
        .glassSurface(in: RoundedRectangle.continuous(Self.cornerRadius)) {
            VisualEffectBackground(blending: blending)
        }
        .onReceive(model.$focusRequest) { _ in
            DispatchQueue.main.async { fieldFocused = true }
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 10) {
            GatewayChatMark(size: 24)
            if model.phase == .asking {
                TextField("Ask anything", text: $model.question)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($fieldFocused)
                    .onSubmit(model.ask)
                    .disabled(model.sending)
                    .accessibilityLabel("Question")
            } else {
                Text(model.askedQuestion)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            if model.sending { ProgressView().controlSize(.small) }
            modelMenu
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
    }

    private var modelMenu: some View {
        Menu {
            ForEach(model.models) { item in
                Button {
                    model.choose(model: item.id)
                } label: {
                    if item.id == model.modelID { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                }
            }
            if !model.models.isEmpty { Divider() }
            Button("Model Settings…", action: model.openGatewaySettings)
        } label: {
            Text(model.modelName)
                .font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(model.phase == .answering)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        .help("The model that answers")
        .accessibilityLabel("Model: \(model.modelName)")
    }

    private func selectionChip(_ selection: QuickAsk.Selection) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "text.quote")
            Text(selection.summary).lineLimit(1)
            if model.phase == .asking {
                Button { model.includeSelection = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Ask without the selected text")
                .accessibilityLabel("Ask without the selected text")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
        .help(String(selection.text.prefix(600)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .frame(height: 34, alignment: .top)
    }

    private var answerArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.answer.text.isEmpty && model.working {
                        WorkingIndicator(text: "\(model.modelName) is answering…")
                    } else if !model.answer.text.isEmpty {
                        MarkdownView(text: model.answer.text)
                    }
                    if let problem = model.answer.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(Color.orange)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.answer.text) { _ in
                if model.working { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .frame(height: Self.answerHeight)
    }

    private func notice<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) { content() }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: 30)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(footerNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if model.phase == .answering {
                if model.working {
                    Button("Stop", action: model.stop)
                }
                Button("Copy", action: model.copyAnswer)
                    .disabled(!model.canCopy)
                    .help("Copy the answer (⌘C)")
                Button("Continue in Agents", action: model.continueInWindow)
                    .help("Open this chat in the Agents window (⌘↩)")
            } else {
                Text("↩ Ask   esc Close")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    private var footerNote: String {
        var note = "Answers with your models"
        if let cost = model.usage?.costAmount, cost > 0 {
            note += " · " + UsageBadge.cost(cost, currency: model.usage?.costCurrency)
        }
        return note
    }
}
