import CryptoKit
import Darwin
import Foundation
import Security

struct ReleaseKeychainError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

func check(_ status: OSStatus) throws {
    guard status == errSecSuccess else {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        throw ReleaseKeychainError(message)
    }
}

func privatePath(_ url: URL, kind: mode_t) throws {
    var info = stat()
    guard lstat(url.path, &info) == 0,
          info.st_uid == getuid(), info.st_mode & S_IFMT == kind,
          info.st_mode & 0o077 == 0 else {
        throw ReleaseKeychainError("Expected an owner-only, non-symlink path at \(url.path)")
    }
}

func run(_ arguments: [String]) throws {
    if arguments.first == "verify-sparkle", arguments.count == 4 {
        guard let publicKey = Data(base64Encoded: arguments[1]),
              let signature = Data(base64Encoded: arguments[2]) else {
            throw ReleaseKeychainError("Invalid Sparkle public key or signature")
        }
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        let message = try Data(contentsOf: URL(fileURLWithPath: arguments[3]), options: .mappedIfSafe)
        guard verifier.isValidSignature(signature, for: message) else {
            throw ReleaseKeychainError("The Sparkle signature does not match Fritz’s configured public key")
        }
        return
    }

    guard let command = arguments.first, arguments.count >= 2 else {
        throw ReleaseKeychainError("Expected init, unlock, import-sparkle, or verify-sparkle")
    }
    let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let keychainURL = directory.appendingPathComponent("signing.keychain-db")
    let passwordURL = directory.appendingPathComponent("keychain-password")
    let fileManager = FileManager.default
    var keychain: SecKeychain?

    if command == "init", arguments.count == 2 {
        umask(0o077)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            var random = Data(count: 32)
            try check(random.withUnsafeMutableBytes {
                SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
            })
            let password = random.base64EncodedString()
            try Data(password.utf8).write(to: passwordURL, options: .withoutOverwriting)
            try check(SecKeychainCreate(keychainURL.path, UInt32(password.utf8.count),
                                        password, false, nil, &keychain))
        } catch {
            try? fileManager.removeItem(at: passwordURL)
            throw error
        }
        return
    }

    try privatePath(directory, kind: S_IFDIR)
    try privatePath(keychainURL, kind: S_IFREG)
    try privatePath(passwordURL, kind: S_IFREG)
    let password = try Data(contentsOf: passwordURL)
    try check(SecKeychainOpen(keychainURL.path, &keychain))
    guard let keychain else {
        throw ReleaseKeychainError("Could not open the dedicated release keychain")
    }
    try check(password.withUnsafeBytes {
        SecKeychainUnlock(keychain, UInt32($0.count), $0.baseAddress, true)
    })

    if command == "unlock", arguments.count == 2 {
        return
    }
    if command == "import-sparkle", arguments.count == 3 {
        let key = FileHandle.standardInput.readDataToEndOfFile()
        guard let encoded = String(data: key, encoding: .utf8)?.trimmingCharacters(in: .newlines),
              let decoded = Data(base64Encoded: encoded), [32, 96].contains(decoded.count) else {
            throw ReleaseKeychainError("Standard input must contain an existing Sparkle key export")
        }
        var trustedTool: SecTrustedApplication?
        try check(SecTrustedApplicationCreateFromPath("/usr/bin/security", &trustedTool))
        guard let trustedTool else {
            throw ReleaseKeychainError("Could not establish access for the macOS security tool")
        }
        var access: SecAccess?
        try check(SecAccessCreate("Fritz Sparkle release signing key" as CFString,
                                  [trustedTool] as CFArray, &access))
        guard let access else {
            throw ReleaseKeychainError("Could not set access for the Sparkle key")
        }
        try check(SecItemAdd([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "https://sparkle-project.org",
            kSecAttrAccount: arguments[2],
            kSecUseKeychain: keychain,
            kSecAttrAccess: access,
            kSecValueData: Data(encoded.utf8),
        ] as CFDictionary, nil))
        return
    }
    throw ReleaseKeychainError("Expected init, unlock, import-sparkle, or verify-sparkle")
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("error: release keychain: \(error.localizedDescription)\n".utf8))
    exit(1)
}
