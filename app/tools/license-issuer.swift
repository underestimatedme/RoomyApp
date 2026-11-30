// Operator utility, distributed separately from the standalone CLI.
import Foundation
import CryptoKit
import Security

func fail(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }
let args = Array(CommandLine.arguments.dropFirst())
guard args == ["public-key"] || (args.count == 2 && args[0] == "issue" && ["annual", "lifetime"].contains(args[1])) else { fail("Usage: license-issuer public-key | issue annual|lifetime") }
let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.atlaspaces.roomy.license-signing", kSecAttrAccount as String: "ed25519-v1"]
var read = query; read[kSecReturnData as String] = true; read[kSecMatchLimit as String] = kSecMatchLimitOne
var result: CFTypeRef?
let status = SecItemCopyMatching(read as CFDictionary, &result)
let key: Curve25519.Signing.PrivateKey
if status == errSecItemNotFound {
    key = Curve25519.Signing.PrivateKey()
    var insert = query; insert[kSecValueData as String] = key.rawRepresentation; insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { fail("Cannot save license signing key in Keychain") }
} else {
    guard status == errSecSuccess, let data = result as? Data, let existing = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) else { fail("Cannot read license signing key; existing key was not replaced") }
    key = existing
}
if args[0] == "public-key" { print(key.publicKey.rawRepresentation.base64EncodedString()); exit(0) }
let now = Date().timeIntervalSince1970
var payload: [String: Any] = ["schema": 1, "product": "roomy-gui", "id": UUID().uuidString, "plan": args[1], "issuedAt": now]
if args[1] == "annual" { payload["expiresAt"] = now + 365 * 86400 }
let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
print(data.base64EncodedString() + "." + (try key.signature(for: data)).base64EncodedString())
