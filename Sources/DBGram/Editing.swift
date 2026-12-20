import AppKit
import DBGramCore
import SchmKit
import SwiftUI

/// The text field that appears over a name on the canvas. Return or a click elsewhere commits, Esc cancels.
final class NameEditor: NSTextField, NSTextFieldDelegate {
    /// Where the name is drawn, in world coordinates.
    let worldRect: CGRect
    private let commit: (String) -> Void
    private var isDone = false

    init(text: String, worldRect: CGRect, font: NSFont, commit: @escaping (String) -> Void) {
        self.worldRect = worldRect
        self.commit = commit
        super.init(frame: .zero)
        stringValue = text
        self.font = font
        delegate = self
        isBordered = true
        drawsBackground = true
        focusRingType = .exterior
        usesSingleLineMode = true
        cell?.isScrollable = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): finish(commits: true)
        case #selector(NSResponder.cancelOperation(_:)): finish(commits: false)
        default: return false
        }
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) { finish(commits: true) }

    func finish(commits: Bool) {
        guard !isDone else { return }
        isDone = true
        let text = stringValue, canvas = superview
        if currentEditor() != nil { window?.makeFirstResponder(canvas) }
        removeFromSuperview()
        // The commit reloads the canvas, which must not happen while the window is still switching focus.
        if commits { DispatchQueue.main.async { [commit] in commit(text) } }
    }
}

/// Picks a column type: a list of the types valid for the engine, and a field for types with parameters.
struct TypePicker: View {
    let current: String
    let choices: [String]
    let onPick: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(current: String, choices: [String], onPick: @escaping (String) -> Void) {
        self.current = current
        self.choices = choices
        self.onPick = onPick
        _text = State(initialValue: current)
    }

    private var shown: [String] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || text == current ? choices : choices.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Type", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .focused($focused)
                .onSubmit { onPick(text) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.self) { type in
                        Button { onPick(type) } label: {
                            HStack {
                                Text(type).font(.system(.callout, design: .monospaced))
                                Spacer()
                                if type == current { Image(systemName: "checkmark").font(.caption) }
                            }
                            .padding(.vertical, 3).padding(.horizontal, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 220)
            Text("Return applies the text, also with parameters: varchar(50)").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { focused = true }
    }
}

/// A name in the inspector with a pencil that turns it into a text field.
struct RenamableName<Label: View>: View {
    let name: String
    let canEdit: Bool
    let onRename: (String) -> Void
    @ViewBuilder let label: Label
    @State private var isEditing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        if isEditing {
            TextField("Name", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onAppear { focused = true }
                .onSubmit { commit() }
                .onExitCommand { isEditing = false }
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
        } else {
            label
            if canEdit {
                Button { text = name; isEditing = true } label: { Image(systemName: "pencil").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                    .help("Rename \(name)")
            }
        }
    }

    private func commit() {
        guard isEditing else { return }
        isEditing = false
        onRename(text)
    }
}

/// A column's type in the inspector; a click opens the type picker when the file can be edited.
struct EditableType: View {
    let column: SchmColumn
    let typeText: String
    let canEdit: Bool
    let color: AnyShapeStyle
    let choices: () -> [String]
    let onChange: (String) -> Void
    @State private var isPicking = false

    var body: some View {
        let label = Text(typeText).font(.system(.caption, design: .monospaced)).foregroundStyle(color)
        if canEdit {
            Button { isPicking = true } label: {
                HStack(spacing: 3) {
                    label
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 7)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change the type of \(column.name)")
            .popover(isPresented: $isPicking) {
                TypePicker(current: column.ty.text, choices: choices()) { type in
                    isPicking = false
                    onChange(type)
                }
            }
        } else {
            label
        }
    }
}
