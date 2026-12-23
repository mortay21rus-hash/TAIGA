// Separate entry point compiled only into disposable Development disk images.
import AppKit

@main struct InstallerProbe {
    @MainActor static func main() async {
        do {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            let bundle = Bundle.main
            let root = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory).resolvingSymlinksInPath()
            guard root.lastPathComponent.hasPrefix("taiga-dmg-test-"),
                  let id = bundle.object(forInfoDictionaryKey: "TAIGAProduct") as? String,
                  id == "app.taiga.browser.dev",
                  let digest = bundle.object(forInfoDictionaryKey: "TAIGACDHash") as? String,
                  let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let build = Int(version), let archive = bundle.url(forResource: "Browser", withExtension: "zip")
            else { throw InstallError.invalid }
            let product = Product(id: id, name: "TAIGA Development", build: build, digest: digest,
                                  archive: archive, certificate: try Signature(bundle.bundleURL).certificate,
                                  profile: root.appending(path: "profile", directoryHint: .isDirectory))
            let installer = Installation(product: product, destination: root.appending(path: product.appName))
            let plan = try installer.plan()
            if plan.installed?.digest == digest && !plan.recovery { print("current"); return }
            if plan.installed != nil && !Browser.running(id).isEmpty {
                guard Browser.running(id).allSatisfy({ $0.bundleURL?.path == installer.destination.path })
                else { throw InstallError.busy }
            }
            try await installer.install(plan, openBrowser: { path in
                guard CommandLine.arguments.count == 3, CommandLine.arguments[2].hasPrefix("app.taiga.qa.dmg.")
                else { throw InstallError.busy }
                try await Browser.open(path, environment: [
                    "TAIGA_DATA_DIR": product.profile.path,
                    "TAIGA_DEFAULTS_SUITE": CommandLine.arguments[2]
                ])
            }) { print($0) }
            print("installed \(build)")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
