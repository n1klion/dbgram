import DBGramCore
import SchmKit
import SwiftUI
import UpdateKit

/// Settings window (⌘,).
struct SettingsView: View {
    @ObservedObject var updater: Updater

    var body: some View {
        TabView {
            TypeSettings().tabItem { Label("Types", systemImage: "textformat") }
            UpdateSettings(updater: updater).tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 420)
    }
}

/// Which types the menus offer for a field, and in what order.
struct TypeSettings: View {
    @State private var engine = Engine.mongoDb
    @State private var menu = TypeMenus.menu(.mongoDb)
    @State private var style = NameStyles.style(.mongoDb)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Database", selection: $engine) {
                ForEach([Engine.mongoDb, .postgres, .clickHouse], id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Picker("Field names", selection: $style) {
                ForEach(NameStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("New and renamed fields must be written in this style")
            Text(style == .any
                ? "New field names can have Latin letters, digits and `_`."
                : "New and renamed fields must be written in \(style.title). Names already in the file stay as they are.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Checked types are in the type menus. Drag to change their order; any other type can still be typed.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($menu.items) { $item in
                    HStack {
                        Toggle(isOn: $item.isShown) { Text(item.name).font(.system(.body, design: .monospaced)) }.toggleStyle(.checkbox)
                        Spacer()
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                    }
                }
                .onMove { menu.items.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(height: 300)
            HStack {
                Spacer()
                Button("Restore Defaults") { menu = TypeMenu(engine: engine) }.disabled(menu == TypeMenu(engine: engine))
            }
        }
        .padding(16)
        .onChange(of: engine) { _, new in menu = TypeMenus.menu(new); style = NameStyles.style(new) }
        .onChange(of: style) { _, new in NameStyles.save(new, engine) }
        .onChange(of: menu) { _, new in TypeMenus.save(new, engine) }
    }
}

struct UpdateSettings: View {
    @ObservedObject var updater: Updater
    @AppStorage(UpdatePolicy.betaDefaultsKey) private var includePreReleases = false
    @State private var automaticChecks = false
    @State private var automaticDownloads = false

    var body: some View {
        Form {
            if updater.isAvailable {
                Toggle("Automatically check for updates", isOn: $automaticChecks)
                    .onChange(of: automaticChecks) { _, on in
                        updater.updater?.automaticallyChecksForUpdates = on
                        if !on { automaticDownloads = false }
                    }
                Toggle("Automatically download and install updates", isOn: $automaticDownloads)
                    .disabled(!automaticChecks)
                    .onChange(of: automaticDownloads) { _, on in updater.updater?.automaticallyDownloadsUpdates = on }
                Toggle("Include pre-releases", isOn: $includePreReleases)
                Text("Pre-releases are betas and may be less stable.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Updates are not available in this build.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            automaticChecks = updater.updater?.automaticallyChecksForUpdates ?? false
            automaticDownloads = updater.updater?.automaticallyDownloadsUpdates ?? false
        }
    }
}
