import SwiftUI

private struct FinishTextEditingKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    var finishTextEditing: @MainActor @Sendable () -> Void {
        get { self[FinishTextEditingKey.self] }
        set { self[FinishTextEditingKey.self] = newValue }
    }
}

// This is a background hit target, not an event monitor. Controls above it keep
// their own clicks; only genuinely empty space ends editing in this workspace.
struct EditingFocusBackground: NSViewRepresentable {
    var finishEditing: @MainActor @Sendable () -> Void

    func makeNSView(context: Context) -> EmptySpaceView {
        let view = EmptySpaceView()
        view.finishEditing = finishEditing
        return view
    }

    func updateNSView(_ nsView: EmptySpaceView, context: Context) {
        nsView.finishEditing = finishEditing
    }

    static func dismantleNSView(_ nsView: EmptySpaceView, coordinator: ()) {
        nsView.finishEditing = {}
    }

    final class EmptySpaceView: NSView {
        var finishEditing: @MainActor @Sendable () -> Void = {}
        override func mouseDown(with event: NSEvent) { finishEditing() }
    }
}

struct NumericSlider: View {
    var title: String
    var systemImage: String
    @Binding var value: Double
    var range: ClosedRange<Double>

    var preferenceKey: String
    var defaultValue: Double
    var viewModel: AppViewModel

    @Environment(\.undoManager) var undoManager
    @State private var initialValue: Double?
    @State private var editingSessionID: UUID?
    @FocusState private var isEditingValue: Bool
    @Environment(\.finishTextEditing) private var finishTextEditing: @MainActor @Sendable () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label {
                Text(LocalizedStringKey(title))
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
            }
            .frame(minWidth: 100, idealWidth: 120, alignment: .leading)

            Slider(value: $value, in: range) { editing in
                if editing {
                    initialValue = value
                    editingSessionID = viewModel.sessionID
                } else {
                    defer { initialValue = nil; editingSessionID = nil }
                    guard !AlbumPreferenceStore.keys.contains(preferenceKey) || editingSessionID == viewModel.sessionID else { return }
                    if let old = initialValue, old != value {
                        viewModel.registerSliderUndo(undoManager: undoManager, key: preferenceKey, oldValue: old, newValue: value)
                    }
                }
            }
            .accessibilityLabel(Text(LocalizedStringKey(title)))

            TextField("", value: $value, format: .number)
                .accessibilityLabel(Text(LocalizedStringKey(title)))
                .focused($isEditingValue)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 50)
                .disableAutocorrection(true)
                .onSubmit { endEditing() }
                .onExitCommand { endEditing() }

            Text("pt").foregroundColor(.secondary)

            Button {
                restoreDefaultValue()
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.plain)
            .disabled(value == defaultValue)
            .help("Restore \(L10n.text(title)) to Default")
            .accessibilityLabel("Restore \(L10n.text(title)) to Default")
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            restoreDefaultValue()
        }
    }

    private func endEditing() {
        isEditingValue = false
        finishTextEditing()
    }

    private func restoreDefaultValue() {
        let old = value
        guard old != defaultValue else { return }
        value = defaultValue
        viewModel.registerSliderUndo(undoManager: undoManager, key: preferenceKey, oldValue: old, newValue: defaultValue)
    }
}
