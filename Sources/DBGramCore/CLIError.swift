import Foundation

/// A command line problem: what to print on standard error and the exit status.
public struct CLIError: Error, Equatable, LocalizedError {
    /// 2 for a wrong command line (like the Rust CLI), 1 for a name that isn't in the file.
    public var status: Int32
    public var message: String

    public var errorDescription: String? { message }

    public init(_ message: String, status: Int32 = 2) {
        self.message = message
        self.status = status
    }
}

/// What a command printed and how it ended. Commands return this so tests can check them without a process.
public struct CLIOutput: Equatable {
    public var stdout = ""
    public var stderr = ""
    public var status: Int32 = 0

    public init(stdout: String = "", stderr: String = "", status: Int32 = 0) {
        self.stdout = stdout
        self.stderr = stderr
        self.status = status
    }
}
