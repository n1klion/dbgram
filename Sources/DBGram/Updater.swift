import AppKit
import Sparkle
import SwiftUI
import UpdateKit

/// Sparkle glue. Created only by the GUI app (`DBGramApp`), never by the `dbgram` command line,
/// which exits in `CLI.run` before any of this exists.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate, ObservableObject {
    static let shared = Updater()

    private var controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false

    /// A shipped build has SUFeedURL and SUPublicEDKey (see scripts/build-app.sh). `swift run`, and
    /// builds made without sparkle/public-ed-key.txt, have neither, so the updater stays off instead of
    /// showing Sparkle's configuration error.
    private static var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        return info["SUFeedURL"] is String && info["SUPublicEDKey"] is String
    }

    var isAvailable: Bool { controller != nil }

    /// Development builds (`DEBUG`, or Info.plist `DBGramDevBuild`, set by `DEV_BUILD=1 scripts/build-app.sh`).
    nonisolated private static var isDevelopmentBuild: Bool {
        #if DEBUG
        return true
        #else
        return Bundle.main.object(forInfoDictionaryKey: "DBGramDevBuild") as? Bool == true
        #endif
    }

    func start() {
        guard controller == nil, Self.isConfigured,
              ProcessInfo.processInfo.environment["DBGRAM_SCREENSHOT"] == nil else { return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        controller = c
        c.updater.publisher(for: \.canCheckForUpdates).receive(on: DispatchQueue.main).assign(to: &$canCheck)
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var updater: SPUUpdater? { controller?.updater }

    // MARK: SPUUpdaterDelegate

    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UpdatePolicy.allowedChannels(includePreReleases: UserDefaults.standard.bool(forKey: UpdatePolicy.betaDefaultsKey))
    }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UpdatePolicy.feedOverride(environment: ProcessInfo.processInfo.environment,
                                  isDevelopmentBuild: Self.isDevelopmentBuild)
    }
}

/// App menu item: "Check for Updates…".
struct CheckForUpdatesCommand: View {
    @ObservedObject var updater: Updater
    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}

/// Settings window (⌘,).
struct SettingsView: View {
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
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            automaticChecks = updater.updater?.automaticallyChecksForUpdates ?? false
            automaticDownloads = updater.updater?.automaticallyDownloadsUpdates ?? false
        }
    }
}
