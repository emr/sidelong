import Foundation
import Security

/// Passwords in the login Keychain. Never log what `read` returns.
///
/// The app is ad-hoc signed by default, so its code signature changes with every build: an item that trusted the app
/// itself would ask for Keychain access after each reinstall. So items also trust /usr/bin/security, and reads and
/// deletes go through that tool.
enum Keychain {
    private static let tool = "/usr/bin/security"

    /// Runs a short process: call it off the main actor.
    static func read(service: String, account: String? = nil) -> String? {
        guard let out = run(["find-generic-password", "-s", service] + (account.map { ["-a", $0] } ?? []) + ["-w"]) else { return nil }
        let password = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return password.isEmpty ? nil : password
    }

    static func delete(service: String, account: String) { _ = run(["delete-generic-password", "-s", service, "-a", account]) }

    /// Replaces any stored one. Written with the Security API (not a `security` argument, which other processes could
    /// see), with an access list of this app and /usr/bin/security.
    static func save(_ password: String, service: String, account: String) throws {
        delete(service: service, account: account)
        var trusted: [SecTrustedApplication] = []
        for path in [nil, tool] as [String?] {
            var app: SecTrustedApplication?
            if SecTrustedApplicationCreateFromPath(path, &app) == errSecSuccess, let app { trusted.append(app) }
        }
        var access: SecAccess?
        let status = SecAccessCreate(service as CFString, trusted as CFArray, &access)
        guard status == errSecSuccess, let access else { throw Failure(status: status) }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: service,
            kSecAttrAccess as String: access,
            kSecValueData as String: Data(password.utf8),
        ]
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw Failure(status: added) }
    }

    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Couldn't save to Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")"
        }
    }

    private static func run(_ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
