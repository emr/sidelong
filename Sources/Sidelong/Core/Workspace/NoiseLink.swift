import CryptoKit
import Foundation

/// The encrypted connection with an agent on another computer: Noise_XX_25519_AESGCM_SHA256 (noiseprotocol.org), where both
/// sides prove a key of their own. The other half is agent/internal/link/link.go.
enum Noise {
    static let prologue = Data("sidelong-agent/1".utf8)
    static let maxFrame = 65535

    enum Failure: Error { case badMessage }

    /// One direction's key once the handshake is done. A message only opens in its turn, so none can be replayed.
    struct Cipher {
        fileprivate(set) var key: SymmetricKey?
        fileprivate(set) var count: UInt64 = 0

        private var nonce: AES.GCM.Nonce {
            // Four zero bytes, then the count.
            try! AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.bigEndian) { Data($0) })
        }

        mutating func seal(_ data: Data, _ context: Data = Data()) throws -> Data {
            guard let key else { return data }
            let box = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: context)
            count += 1
            return box.ciphertext + box.tag
        }

        mutating func open(_ data: Data, _ context: Data = Data()) throws -> Data {
            guard let key else { return data }
            guard data.count >= 16 else { throw Failure.badMessage }
            let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: data.dropLast(16), tag: data.suffix(16))
            let opened = try AES.GCM.open(box, using: key, authenticating: context)
            count += 1
            return opened
        }
    }

    /// The three messages at the start. Call `write` and `read` in turn, the initiator first, until `isDone`.
    struct Handshake {
        private let isInitiator: Bool
        private let own: Curve25519.KeyAgreement.PrivateKey
        private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        private(set) var peerKey: Data?
        private var peerEphemeral: Data?
        private var cipher = Cipher()
        private var chaining: Data
        /// The same on both sides only when nobody sits in between.
        private(set) var hash: Data
        private var step = 0
        var isDone: Bool { step == 3 }

        init(isInitiator: Bool, key: Curve25519.KeyAgreement.PrivateKey) {
            self.isInitiator = isInitiator
            own = key
            hash = Data("Noise_XX_25519_AESGCM_SHA256".utf8)   // 28 bytes, padded to 32
            hash += Data(count: 32 - hash.count)
            chaining = hash
            mix(Noise.prologue)
        }

        mutating func write() throws -> Data {
            var out = Data()
            func add(_ d: Data) { out += d }
            if step < 2 {
                let e = ephemeral.publicKey.rawRepresentation
                add(e); mix(e)
            }
            if step == 1 { try mixKey(ephemeral, peerEphemeral) }
            if step > 0 {
                add(try sealed(own.publicKey.rawRepresentation))
                try mixKey(own, peerEphemeral)
            }
            add(try sealed(Data()))
            step += 1
            return out
        }

        mutating func read(_ message: Data) throws {
            var left = Data(message)
            func take(_ n: Int) throws -> Data {
                guard left.count >= n else { throw Failure.badMessage }
                defer { left = Data(left.dropFirst(n)) }
                return Data(left.prefix(n))
            }
            if step < 2 {
                let e = try take(32)
                peerEphemeral = e
                mix(e)
            }
            if step == 1 { try mixKey(ephemeral, peerEphemeral) }
            if step > 0 {
                let key = try opened(try take(48))
                peerKey = key
                try mixKey(ephemeral, key)
            }
            guard try opened(left).isEmpty else { throw Failure.badMessage }
            step += 1
        }

        /// The keys for what follows.
        func split() -> (send: Cipher, receive: Cipher) {
            let (a, b) = Self.derive(chaining, Data())
            let first = Cipher(key: SymmetricKey(data: a)), second = Cipher(key: SymmetricKey(data: b))
            return isInitiator ? (first, second) : (second, first)
        }

        private mutating func mix(_ data: Data) { hash = Data(SHA256.hash(data: hash + data)) }

        private mutating func mixKey(_ mine: Curve25519.KeyAgreement.PrivateKey, _ theirs: Data?) throws {
            guard let theirs else { throw Failure.badMessage }
            let secret = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs))
            let (next, key) = Self.derive(chaining, secret.withUnsafeBytes { Data($0) })
            chaining = next
            cipher = Cipher(key: SymmetricKey(data: key))
        }

        private mutating func sealed(_ data: Data) throws -> Data {
            let out = try cipher.seal(data, hash)
            mix(out)
            return out
        }

        private mutating func opened(_ data: Data) throws -> Data {
            let out = try cipher.open(data, hash)
            mix(data)
            return out
        }

        /// Noise's HKDF with two outputs.
        private static func derive(_ chaining: Data, _ input: Data) -> (Data, Data) {
            func hmac(_ key: Data, _ data: Data) -> Data {
                Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
            }
            let key = hmac(chaining, input)
            let first = hmac(key, Data([1]))
            return (first, hmac(key, first + Data([2])))
        }
    }

    /// The code both screens show while pairing. Each side's random number is fixed (`commitment`) before it learns the
    /// other's, so someone in between, who has two different handshakes, can't make the two codes the same in one try. They could try again
    /// and again, which WorkspaceStore doesn't allow.
    enum Pairing {
        static let nonceSize = 16
        static func nonce() -> Data { Data((0..<nonceSize).map { _ in UInt8.random(in: .min ... .max) }) }

        static func commitment(_ nonce: Data, handshake: Data) -> Data {
            Data(SHA256.hash(data: Data("commit".utf8) + handshake + nonce))
        }

        static func code(agent: Data, mac: Data, handshake: Data) -> String {
            let sum = Data(SHA256.hash(data: Data("code".utf8) + handshake + agent + mac))
            let n = sum.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000
            return String(format: "%03d %03d", Int(n / 1000), Int(n % 1000))
        }
    }

    /// What Sidelong announces on the network, so an agent finds the Mac it's paired with.
    static func id(of key: Data) -> String {
        String(key.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").prefix(16))
    }
}

extension ComputerID {
    /// `key`: the computer's public key.
    init(key: Data) { self.init(Noise.id(of: key)) }
}

/// Turns the bytes of a connection into messages and back, after the handshake. A message is JSON in one frame or more: the
/// first byte of each tells whether it goes on in the next.
struct MessageStream {
    private var send: Noise.Cipher
    private var receive: Noise.Cipher
    private var partial = Data()
    private static let maxChunk = Noise.maxFrame - 16 - 1, maxMessage = 4 << 20

    init(_ handshake: Noise.Handshake) { (send, receive) = handshake.split() }

    mutating func frames(for message: Data) throws -> Data {
        var out = Data(), left = message[...]
        repeat {
            let chunk = left.prefix(Self.maxChunk)
            left = left.dropFirst(chunk.count)
            out += Self.frame(try send.seal(Data([left.isEmpty ? 0 : 1]) + chunk))
        } while !left.isEmpty
        return out
    }

    /// The message that ends with this frame, or nil when it goes on.
    mutating func message(from frame: Data) throws -> Data? {
        let part = try receive.open(frame)
        guard let goesOn = part.first, partial.count + part.count <= Self.maxMessage else { throw Noise.Failure.badMessage }
        partial += part.dropFirst()
        guard goesOn == 0 else { return nil }
        defer { partial = Data() }
        return partial
    }

    static func frame(_ data: Data) -> Data { Data([UInt8(data.count >> 8), UInt8(data.count & 0xFF)]) + data }
}
