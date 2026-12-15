// Prints a throwaway Sparkle EdDSA key pair (for scripts/test-update.sh only; never use it for releases).
// Usage: swift scripts/gen-test-key.swift <private-key-file>    (the public key goes to stdout)
// Private key file format, as read by sign_update --ed-key-file: base64 of the 32-byte seed.
import CryptoKit
import Foundation

guard CommandLine.arguments.count == 2 else { FileHandle.standardError.write(Data("usage: gen-test-key.swift <private-key-file>\n".utf8)); exit(2) }
let key = Curve25519.Signing.PrivateKey()
let pub = key.publicKey.rawRepresentation
try key.rawRepresentation.base64EncodedString().write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
print(pub.base64EncodedString())
