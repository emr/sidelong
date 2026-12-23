import Foundation
import Security

/// The Anthropic Admin API key (sk-ant-admin…), kept in the login Keychain. It's only ever sent to
/// api.anthropic.com, and never logged.
///
/// The app is ad-hoc signed, so its code signature changes with every build: an item that trusted the app
/// itself would ask for Keychain access after each reinstall. So the item also trusts /usr/bin/security,
/// and reads and deletes go through that tool (the same way the Claude module reads Claude Code's token).
enum AdminKey {
    static let service = "Sidelong Anthropic Admin API key"
    static let account = "admin"
    private static let tool = "/usr/bin/security"

    static func read() -> String? {
        guard let out = run(["find-generic-password", "-s", service, "-a", account, "-w"]) else { return nil }
        let key = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    static func delete() { _ = run(["delete-generic-password", "-s", service, "-a", account]) }

    /// Replaces any stored key. Written with the Security API (not a `security` argument, which other
    /// processes could see), with an access list of this app and /usr/bin/security.
    static func save(_ key: String) throws {
        delete()
        var trusted: [SecTrustedApplication] = []
        for path in [nil, tool] as [String?] {
            var app: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(path, &app) == errSecSuccess, let app { trusted.append(app) }
        }
        var access: SecAccess?
        let status = SecAccessCreate(service as CFString, trusted as CFArray, &access)
        guard status == errSecSuccess, let access else { throw KeyError.keychain(status) }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: service,
            kSecAttrAccess as String: access,
            kSecValueData as String: Data(key.utf8),
        ]
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw KeyError.keychain(added) }
    }

    enum KeyError: LocalizedError {
        case keychain(OSStatus)
        var errorDescription: String? {
            if case .keychain(let s) = self {
                return "Couldn't save to Keychain: \(SecCopyErrorMessageString(s, nil) as String? ?? "error \(s)")"
            }
            return nil
        }
    }

    private static func run(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
