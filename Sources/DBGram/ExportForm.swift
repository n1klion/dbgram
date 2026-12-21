import SchmConvert
import SchmKit
import SwiftUI

/// Picks the collections to save as Mongoose schemas, and the file to save them in.
struct ExportForm: View {
    let model: DocumentModel
    @AppStorage("ExportForm.markdown") private var markdown = true
    @State private var chosen: Set<String>
    @Environment(\.dismiss) private var dismiss
    private let sections: [(title: String, collections: [String])]
    private let existing: [String]

    init(model: DocumentModel) {
        self.model = model
        sections = MongooseExport.sections(model.file)
        existing = MongooseExport.existing(model.file)
        _chosen = State(initialValue: Set(sections.flatMap(\.collections)))
    }

    private var all: Set<String> { Set(sections.flatMap(\.collections)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Export Mongoose Schemas").font(.headline)
            Picker("Format", selection: $markdown) {
                Text("Markdown (.md)").tag(true)
                Text("JavaScript (.js)").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack {
                Button("Select All") { chosen = all }.disabled(chosen == all)
                Button("Deselect All") { chosen = [] }.disabled(chosen.isEmpty)
                Spacer()
                Text("\(chosen.count) of \(all.count)").font(.caption).foregroundStyle(.secondary)
            }
            List {
                ForEach(sections, id: \.title) { section in
                    Section {
                        ForEach(section.collections, id: \.self) { id in
                            Toggle(name(id), isOn: binding(for: [id]))
                        }
                    } header: {
                        Toggle(section.title, isOn: binding(for: section.collections)).font(.subheadline.weight(.semibold))
                    }
                }
                if !existing.isEmpty {
                    Section {
                        ForEach(existing, id: \.self) { id in
                            Label(name(id), systemImage: "link").foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Existing collections").font(.subheadline.weight(.semibold))
                    }
                }
            }
            .frame(minHeight: 260)
            if !existing.isEmpty {
                Text("Existing collections have only an `_id`: they aren't written, and fields that point to them keep their `ref`.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export…") {
                    let picked = chosen, markdown = markdown
                    dismiss()
                    DispatchQueue.main.async { model.exportMongoose(picked, markdown: markdown) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360, height: 480)
    }

    private func name(_ id: String) -> String { model.file.tables.first { $0.id == id }?.name ?? id }

    /// On when every one of `ids` is chosen; turning it on or off does the same to all of them.
    private func binding(for ids: [String]) -> Binding<Bool> {
        Binding(
            get: { ids.allSatisfy(chosen.contains) },
            set: { on in if on { chosen.formUnion(ids) } else { chosen.subtract(ids) } })
    }
}
