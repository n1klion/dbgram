import AppKit

if let status = CLI.run(CommandLine.arguments) {
    exit(status)
}
// No window restoration: it would bring back stale and empty windows. Recent files are on the start screen.
UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true, "NSQuitAlwaysKeepsWindows": false])
DBGramApp.main()
