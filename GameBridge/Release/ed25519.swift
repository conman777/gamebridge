// Small system CryptoKit backend. No key generation, Keychain access or network.
import CryptoKit
import Foundation

enum BackendError: Error { case invalid(String) }

func read(_ path: String, maximum: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    var value = Data()
    while let chunk = try handle.read(upToCount: min(65536, maximum + 1 - value.count)), !chunk.isEmpty {
        value.append(chunk)
        guard value.count <= maximum else { throw BackendError.invalid("Input exceeds size limit") }
    }
    return value
}

func privateKey(_ path: String) throws -> Curve25519.Signing.PrivateKey {
    let input = try read(path, maximum: 16384)
    let der: Data
    if input.first == 0x30 { der = input }
    else if let text = String(data: input, encoding: .utf8), text.contains("-----BEGIN") {
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard lines.first == "-----BEGIN PRIVATE KEY-----", lines.last == "-----END PRIVATE KEY-----",
              lines.count >= 3, let decoded = Data(base64Encoded: lines.dropFirst().dropLast().joined()) else {
            throw BackendError.invalid("Expected an unencrypted PKCS8 Ed25519 PRIVATE KEY PEM")
        }
        der = decoded
    } else { der = input }
    // RFC 8410: version 0, Ed25519 OID with absent parameters, nested 32-byte seed.
    let prefix = Data([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06,
                       0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20])
    guard der.count == prefix.count + 32, der.prefix(prefix.count) == prefix else {
        throw BackendError.invalid("Expected exact RFC8410 Ed25519 PKCS8 seed encoding")
    }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: der.dropFirst(prefix.count))
}

func perform() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let operation = args.first, operation == "sign" || operation == "verify", args.count % 2 == 1 else {
        throw BackendError.invalid("Expected sign/verify and named file arguments")
    }
    var options = [String: String]()
    for index in stride(from: 1, to: args.count, by: 2) {
        guard options[args[index]] == nil else { throw BackendError.invalid("Duplicate argument") }
        options[args[index]] = args[index + 1]
    }
    let required: Set<String> = operation == "sign"
        ? ["--key", "--public-key", "--payload", "--signature"]
        : ["--public-key", "--payload", "--signature"]
    guard Set(options.keys) == required else { throw BackendError.invalid("Unexpected file arguments") }
    let publicData = try read(options["--public-key"]!, maximum: 32)
    guard publicData.count == 32 else { throw BackendError.invalid("Expected exactly 32 raw public key bytes") }
    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicData)
    let message = try read(options["--payload"]!, maximum: 16 * 1024 * 1024)
    if operation == "sign" {
        let key = try privateKey(options["--key"]!)
        guard key.publicKey.rawRepresentation == publicData else {
            throw BackendError.invalid("Private key does not match trusted public key")
        }
        let signature = try key.signature(for: message)
        guard signature.count == 64, publicKey.isValidSignature(signature, for: message) else {
            throw BackendError.invalid("Signing self-check failed")
        }
        try signature.write(to: URL(fileURLWithPath: options["--signature"]!), options: .withoutOverwriting)
    } else {
        let signature = try read(options["--signature"]!, maximum: 64)
        guard signature.count == 64, publicKey.isValidSignature(signature, for: message) else {
            throw BackendError.invalid("Invalid Ed25519 signature")
        }
    }
}

do { try perform() }
catch {
    // Never include key bytes or the input paths in diagnostic output.
    let message: String
    if case BackendError.invalid(let reason) = error { message = reason }
    else { message = "Ed25519 operation failed" }
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
