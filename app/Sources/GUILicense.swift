// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit
import Security
import LocalAuthentication

protocol GUILicenseStorage { func read() throws -> Data?; func write(_ data: Data) throws }
struct GUILicensePayload: Codable {
    let schema: Int
    let product: String
    let id: String
    let plan: String
    let issuedAt: Double
    let expiresAt: Double?
}
struct GUILicenseStatus: Codable {
    let state: String
    let message: String
    let canUsePaidFeatures: Bool
    let daysRemaining: Int
    let plan: String?
}
struct GUIKeychainStorage: GUILicenseStorage {
    private var query: [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.atlaspaces.roomy.gui-access.v1", kSecAttrAccount as String: "installation"]
        if Bundle.main.bundleIdentifier == "com.atlaspaces.roomy.scheduler" || CommandLine.arguments.contains("--automation-license-check") {
            let context = LAContext(); context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        return query
    }
    func read() throws -> Data? {
        var q=query; q[kSecReturnData as String]=true; q[kSecMatchLimit as String]=kSecMatchLimitOne
        var result: CFTypeRef?; let status=SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data=result as? Data else { throw licenseError("无法读取钥匙串中的试用记录（\(status)），请检查系统提示后重试。") }
        return data
    }
    func write(_ data: Data) throws {
        let updated=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw licenseError("无法更新钥匙串中的许可记录（\(updated)）。") }
        var q=query; q[kSecValueData as String]=data; q[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status=SecItemAdd(q as CFDictionary,nil)
        guard status == errSecSuccess else { throw licenseError("无法保存钥匙串中的许可记录（\(status)）。") }
    }
}
private func licenseError(_ message: String) -> NSError { NSError(domain:"RoomyLicense",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
final class GUILicenseManager {
    private struct Record: Codable { let startedAt: Double; var lastSeen: Double; var token: String? }
    private let publicKey: Data
    private let storage: GUILicenseStorage
    private let lock=NSLock()
    init(publicKey: Data, storage: GUILicenseStorage) { self.publicKey=publicKey;self.storage=storage }
    private func record(now: Date) throws -> Record {
        guard let data=try storage.read() else { return Record(startedAt:now.timeIntervalSince1970,lastSeen:now.timeIntervalSince1970,token:nil) }
        guard let record=try? JSONDecoder().decode(Record.self,from:data), record.startedAt.isFinite,record.lastSeen.isFinite,record.startedAt>0,record.lastSeen>=record.startedAt else { throw licenseError("许可记录损坏，已保留原记录。请联系支持处理，免费命令行和恢复功能仍可使用。") }
        return record
    }
    private func verified(_ token: String) throws -> GUILicensePayload {
        let parts=token.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:".",omittingEmptySubsequences:false)
        guard token.utf8.count<=16384,parts.count==2,let payload=Data(base64Encoded:String(parts[0])),let signature=Data(base64Encoded:String(parts[1])),
              let key=try? Curve25519.Signing.PublicKey(rawRepresentation:publicKey),key.isValidSignature(signature,for:payload),
              let value=try? JSONDecoder().decode(GUILicensePayload.self,from:payload),value.schema==1,value.product=="roomy-gui",UUID(uuidString:value.id) != nil,
              value.issuedAt.isFinite,value.issuedAt>0,["annual","lifetime"].contains(value.plan),
              (value.plan=="lifetime" ? value.expiresAt==nil : value.expiresAt.map { $0.isFinite && $0>value.issuedAt }==true) else { throw licenseError("许可证无效、内容被修改或不属于 Roomy。") }
        return value
    }
    func status(now: Date=Date()) throws -> GUILicenseStatus {
        lock.lock();defer{lock.unlock()};return try current(now:now)
    }
    private func current(now: Date) throws -> GUILicenseStatus {
        var record=try record(now:now);let time=now.timeIntervalSince1970
        if time+300<record.lastSeen || time+300<record.startedAt { return GUILicenseStatus(state:"clockChanged",message:"系统时间早于上次使用时间，请校准时间后重试。恢复功能和免费 CLI 仍可使用。",canUsePaidFeatures:false,daysRemaining:0,plan:nil) }
        record.lastSeen=max(record.lastSeen,time);try storage.write(JSONEncoder().encode(record))
        if let token=record.token {
            let license=try verified(token)
            if license.issuedAt>time+300 { throw licenseError("许可证签发时间晚于当前系统时间，请校准后重试。") }
            let valid=license.expiresAt.map { record.lastSeen<$0 } ?? true
            return GUILicenseStatus(state:valid ? "licensed":"expired",message:valid ? (license.plan=="lifetime" ? "终身许可已激活":"年度许可已激活") : "年度许可已到期。恢复功能和免费 CLI 仍可使用。",canUsePaidFeatures:valid,daysRemaining:license.expiresAt.map { max(0,Int(ceil(($0-record.lastSeen)/86400))) } ?? 0,plan:license.plan)
        }
        let end=record.startedAt+7*86400,days=max(0,Int(ceil((end-record.lastSeen)/86400))),valid=record.lastSeen<end
        return GUILicenseStatus(state:valid ? "trial":"expired",message:valid ? "完整试用剩余 \(days) 天":"7 天试用已结束。激活后继续界面处理，恢复功能和免费 CLI 始终可用。",canUsePaidFeatures:valid,daysRemaining:days,plan:nil)
    }
    func activate(_ token: String, now: Date=Date()) throws {
        lock.lock();defer{lock.unlock()};let license=try verified(token);var record=try record(now:now)
        let time=max(now.timeIntervalSince1970,record.lastSeen)
        guard license.issuedAt<=now.timeIntervalSince1970+300,license.expiresAt.map({ $0>time }) ?? true else { throw licenseError("许可证尚未生效或已经到期。") }
        record.token=token.trimmingCharacters(in:.whitespacesAndNewlines);record.lastSeen=time
        try storage.write(JSONEncoder().encode(record))
    }
}
private var licenseHostBundle: Bundle {
    guard Bundle.main.bundleIdentifier == "com.atlaspaces.roomy.scheduler" else { return Bundle.main }
    let url = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard let host = Bundle(url: url), host.bundleIdentifier == "com.atlaspaces.roomy" else { return Bundle.main }
    return host
}
private let guiLicense: GUILicenseManager? = {
    guard let text=licenseHostBundle.object(forInfoDictionaryKey:"RoomyLicensePublicKey") as? String,let data=Data(base64Encoded:text),data.count==32 else{return nil}
    return GUILicenseManager(publicKey:data,storage:GUIKeychainStorage())
}()
func guiLicenseStatus() throws -> GUILicenseStatus {
    if licenseHostBundle.object(forInfoDictionaryKey: "RoomyAccessMode") as? String == "free" {
        return GUILicenseStatus(state: "free", message: "免费使用", canUsePaidFeatures: true, daysRemaining: 0, plan: nil)
    }
    guard let guiLicense else{
        guard licenseHostBundle.object(forInfoDictionaryKey:"RoomyDistribution") as? String != "release" else { throw licenseError("正式构建缺少有效的许可配置，请下载完整的 Roomy 安装包。") }
        return GUILicenseStatus(state:"development",message:"开发构建；正式版需配置许可证公钥。免费 CLI 不受激活限制。",canUsePaidFeatures:true,daysRemaining:0,plan:nil)}
    return try guiLicense.status()
}
func activateGUILicense(_ token: String) throws { guard let guiLicense else{throw licenseError("开发构建尚未配置许可证公钥。")} ;try guiLicense.activate(token) }
func requireGUIAccess() throws { let status=try guiLicenseStatus();guard status.canUsePaidFeatures else{throw licenseError(status.message)} }
