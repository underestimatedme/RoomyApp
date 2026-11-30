import Foundation
import CryptoKit
private final class MemoryLicenseStorage: GUILicenseStorage {
 var value: Data?
 func read() throws -> Data? { value }
 func write(_ data: Data) throws { value=data }
}
@main struct GUILicenseTests {
 static func main() throws {
  let key=Curve25519.Signing.PrivateKey(), storage=MemoryLicenseStorage(), now=Date(timeIntervalSince1970:1800000000)
  let access=GUILicenseManager(publicKey:key.publicKey.rawRepresentation,storage:storage)
  let initial=try access.status(now:now);precondition(initial.canUsePaidFeatures)
  let expired=try access.status(now:now.addingTimeInterval(8*86400));precondition(!expired.canUsePaidFeatures && expired.state=="expired")
  let license=GUILicensePayload(schema:1,product:"roomy-gui",id:UUID().uuidString,plan:"annual",issuedAt:now.timeIntervalSince1970,expiresAt:now.addingTimeInterval(365*86400).timeIntervalSince1970)
  let payload=try JSONEncoder().encode(license), signature=try key.signature(for:payload)
  let token=payload.base64EncodedString()+"."+signature.base64EncodedString()
  try access.activate(token,now:now.addingTimeInterval(8*86400))
  let reloaded=GUILicenseManager(publicKey:key.publicKey.rawRepresentation,storage:storage)
  let valid=try reloaded.status(now:now.addingTimeInterval(9*86400));precondition(valid.canUsePaidFeatures && valid.state=="licensed")
  do{try access.activate(token+"x",now:now.addingTimeInterval(9*86400));fatalError("tampered signature accepted")}catch{}
  let rollback=try access.status(now:now);precondition(!rollback.canUsePaidFeatures && rollback.state=="clockChanged")
  let renewal=try access.status(now:now.addingTimeInterval(366*86400));precondition(!renewal.canUsePaidFeatures)
  storage.value=Data("broken".utf8)
  do{_ = try access.status(now:now);fatalError("corrupt state must not reset trial")}catch{}
  print("GUI license tests passed: trial expiry, signed activation/reload, tamper, clock rollback, corrupt state")
 }
}
