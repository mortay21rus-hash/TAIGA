import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class Setup {
    private(set) var installation: Installation?
    private(set) var plan: Installation.Plan?
    private(set) var progress: String?
    private(set) var failure: String?
    private(set) var finished = false
    private(set) var working = false

    var name: String { installation?.product.name ?? "TAIGA" }
    var ready: Bool {
        guard let installation, let plan else { return false }
        return finished || (!plan.recovery && plan.installed?.digest == installation.product.digest)
    }
    var action: String {
        if failure != nil { return localized("Повторить", "Retry") }
        if ready { return localized("Открыть \(name)", "Open \(name)") }
        if plan?.recovery == true { return localized("Продолжить", "Continue") }
        return plan?.installed == nil ? localized("Установить", "Install") : localized("Обновить", "Update")
    }
    var title: String {
        if failure != nil { return localized("Установка приостановлена", "Installation paused") }
        if finished { return localized("\(name) готов к работе", "\(name) is ready") }
        if ready { return localized("Эта версия уже установлена", "This version is already installed") }
        if plan?.recovery == true { return localized("Завершить установку", "Resume installation") }
        if plan?.installed != nil { return localized("Обновление \(name)", "Update \(name)") }
        return localized("Установка \(name)", "Install \(name)")
    }
    var detail: String {
        if let failure { return failure }
        if let progress { return progress }
        guard let installation, let plan else { return "" }
        let build = installation.product.build
        if ready { return localized("Сборка \(build)", "Build \(build)") }
        if let old = plan.installed {
            return localized("Сборка \(old.build) → \(build). Браузер откроется при необходимости и закроется после сохранения сессии. Профиль и расширения останутся на месте.",
                             "Build \(old.build) → \(build). The browser will open if needed and quit after saving your session. Your profile and extensions stay in place.")
        }
        return localized("Сборка \(build) для Apple Silicon. Последующие обновления можно установить из нового образа DMG.",
                         "Build \(build) for Apple Silicon. To update later, run the installer in a newer disk image.")
    }

    private func locate(_ product: Product) throws -> URL {
        let open = Browser.running(product.id).compactMap(\.bundleURL)
        if let first = open.first { return first }
        let system = URL(filePath: "/Applications", directoryHint: .isDirectory)
        let home = URL.homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)
        let common = [system, home].map { $0.appending(path: product.appName, directoryHint: .isDirectory) }
        let known = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: product.id)
        let choices = Set((common + known).filter { url in
            !url.pathComponents.contains(where: { $0.hasPrefix(".") || $0 == "AppTranslocation" }) &&
            !url.deletingLastPathComponent().pathComponents.contains(where: { $0.hasSuffix(".app") }) &&
            FileManager.default.fileExists(atPath: url.path) &&
            (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == false
        }.map { $0.standardizedFileURL.path })
        if choices.count > 1 {
            throw InstallError("Найдено несколько копий \(product.name). Выберите нужное приложение.",
                               "Multiple copies of \(product.name) were found. Choose the app to update.")
        }
        if let path = choices.first { return URL(filePath: path, directoryHint: .isDirectory) }
        return FileManager.default.isWritableFile(atPath: system.path) ? common[0] : common[1]
    }

    func inspect(_ chosen: URL? = nil) async {
        guard !working else { return }
        working = true
        progress = localized("Проверяем подпись и версию…", "Checking signature and version…")
        failure = nil
        plan = nil
        installation = nil
        do {
            let product = try await Task.detached { try Product.packaged() }.value
            let destination = try chosen ?? locate(product)
            let installer = Installation(product: product, destination: destination)
            installation = installer
            plan = try await Task.detached { try installer.plan() }.value
        } catch { failure = error.localizedDescription }
        progress = nil
        working = false
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.prompt = localized("Выбрать", "Choose")
        panel.directoryURL = URL(filePath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await inspect(url) }
        }
    }

    func perform() async {
        guard !working else { return }
        if failure != nil { await inspect(installation?.destination); return }
        guard let installation, let plan else { return }
        working = true
        defer { working = false; progress = nil }
        do {
            if ready {
                let current = try await Task.detached { try installation.plan() }.value
                guard !current.recovery, current.installed?.digest == installation.product.digest else {
                    throw InstallError.busy
                }
                _ = try await NSWorkspace.shared.openApplication(at: installation.destination, configuration: .init())
                working = false
                NSApp.terminate(nil)
            } else {
                try await Task.detached {
                    try await installation.install(plan) { message in
                        Task { @MainActor in if self.working { self.progress = message } }
                    }
                }.value
                finished = true
            }
        } catch { failure = error.localizedDescription }
    }
}

struct InstallerView: View {
    let setup: Setup

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 92, height: 92).accessibilityHidden(true)
            Text(setup.title).font(.system(size: 23, weight: .semibold))
            Text(setup.detail)
                .font(.system(size: 14)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineSpacing(3)
                .frame(minHeight: setup.ready ? 22 : 55).fixedSize(horizontal: false, vertical: true)
            if setup.working {
                ProgressView().controlSize(.small).frame(height: 32)
            } else {
                HStack(spacing: 6) {
                    if let destination = setup.installation?.destination {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text((destination.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).help(destination.path)
                    }
                    if !setup.finished {
                        Button(localized("Выбрать копию…", "Choose copy…")) { setup.choose() }
                            .buttonStyle(.link)
                    }
                }
                .font(.callout).frame(height: 32)
            }
            Divider()
            HStack {
                Button(localized(setup.ready ? "Закрыть" : "Отмена", setup.ready ? "Close" : "Cancel")) {
                    NSApp.terminate(nil)
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(setup.action) { Task { await setup.perform() } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .disabled(setup.working).controlSize(.large)
        }
        .padding(.horizontal, 32).padding(.top, 16).padding(.bottom, 22)
        .frame(width: 468).background(.regularMaterial)
    }
}
