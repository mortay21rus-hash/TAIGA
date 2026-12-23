import Foundation
import Security

func localized(_ ru: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("en") == true ? en : ru
}

struct InstallError: LocalizedError {
    let errorDescription: String?
    init(_ ru: String, _ en: String) { errorDescription = localized(ru, en) }

    static let invalid = InstallError(
        "Не удалось подтвердить подпись, сборку или тип приложения. Проверьте образ и выбранную копию TAIGA.",
        "The signature, build or application type could not be verified. Check the disk image and selected copy of TAIGA.")
    static let storage = InstallError(
        "Для этого профиля нужна прежняя копия TAIGA. Выберите её на диске и повторите обновление.",
        "This profile requires the previous copy of TAIGA. Select that app on disk and try again.")
    static let busy = InstallError(
        "Профиль занят или предыдущее обновление не завершено. Проверьте открытые окна TAIGA и повторите попытку.",
        "The profile is busy or an earlier update is incomplete. Check your TAIGA windows and try again.")
    static let unsafePath = InstallError(
        "Нужна доступная для записи папка на локальном диске. Проверьте права доступа и путь к TAIGA.",
        "A writable folder on a local disk is required. Check permissions and the path to TAIGA.")
}

struct Signature: Equatable {
    let hash: String
    let certificate: Data

    init(_ url: URL) throws {
        var code: SecStaticCode?
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let digest = dictionary[kSecCodeInfoUnique as String] as? Data, !digest.isEmpty,
              let chain = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = chain.first else { throw InstallError.invalid }
        hash = digest.map { String(format: "%02x", $0) }.joined()
        certificate = SecCertificateCopyData(leaf) as Data
    }
}

struct Product: Sendable {
    let id: String
    let name: String
    let build: Int
    let digest: String
    let archive: URL
    let certificate: Data
    let profile: URL

    static func packaged() throws -> Product {
        let bundle = Bundle.main
        let signature = try Signature(bundle.bundleURL)
        guard let id = bundle.object(forInfoDictionaryKey: "TAIGAProduct") as? String,
              let name = ["app.taiga.browser": "TAIGA", "app.taiga.browser.agent": "TAIGA Agent"][id],
              let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(version), build > 0,
              let digest = bundle.object(forInfoDictionaryKey: "TAIGACDHash") as? String,
              let archive = bundle.url(forResource: "Browser", withExtension: "zip") else {
            throw InstallError.invalid
        }
        let profile = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
        return Product(id: id, name: name, build: build, digest: digest,
                       archive: archive, certificate: signature.certificate, profile: profile)
    }

    var appName: String { name + ".app" }
    func service(_ hash: String) -> String { "TAIGA \(id) Storage v2 \(hash)" }

    func inspect(_ url: URL) throws -> Release {
        guard url.pathExtension == "app", url.path == url.resolvingSymlinksInPath().path else { throw InstallError.unsafePath }
        let signature = try Signature(url)
        guard signature.certificate == certificate else { throw InstallError.invalid }
        let data = try Data(contentsOf: url.appending(path: "Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let info = plist as? [String: Any], info["CFBundleIdentifier"] as? String == id,
              info["TAIGASupportFolder"] as? String == name, info["CFBundleExecutable"] as? String == "TAIGA",
              info["TAIGAStorageTransferVersion"] as? Int == 1, info["TAIGAProfileLockVersion"] as? Int == 1,
              let number = info["CFBundleVersion"] as? String, let build = Int(number), build > 0 else {
            throw InstallError.invalid
        }
        let metadata = try Data(contentsOf: url.appending(path: "Contents/Resources/engine.json"))
        let engine = try JSONDecoder().decode(Engine.self, from: metadata)
        return Release(build: build, digest: signature.hash, engine: engine)
    }
}

struct Engine: Decodable, Equatable {
    let verified: Bool?
    let chromiumVersion: String
    let proprietaryCodecs: Bool
    let features: [String: Bool]

    func supports(_ previous: Engine) -> Bool {
        let old = previous.chromiumVersion.components(separatedBy: ".").compactMap(Int.init)
        let new = chromiumVersion.components(separatedBy: ".").compactMap(Int.init)
        return verified == true && old.count == 4 && new.count == 4 && !new.lexicographicallyPrecedes(old)
            && (!previous.proprietaryCodecs || proprietaryCodecs)
            && previous.features.allSatisfy { !$0.value || features[$0.key] == true }
    }
}

struct Release: Equatable {
    let build: Int
    let digest: String
    let engine: Engine

    func checkUpgrade(to product: Product) throws {
        if build > product.build {
            throw InstallError("Уже установлена более новая сборка \(build). Понижение версии заблокировано.",
                               "A newer build (\(build)) is already installed. Downgrades are blocked.")
        }
        if build == product.build && digest != product.digest { throw InstallError.invalid }
    }
}
