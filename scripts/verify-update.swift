// Checks an update the way an installed copy will: swift verify-update.swift <file> <signature> <public key>, both in base64.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let file = FileManager.default.contents(atPath: arguments[1]),
      let signature = Data(base64Encoded: arguments[2]),
      let publicKey = Data(base64Encoded: arguments[3]),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
      key.isValidSignature(signature, for: file)
else {
    FileHandle.standardError.write(Data("The update's signature doesn't match the app's public key.\n".utf8))
    exit(1)
}
