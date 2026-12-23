import AppKit

// Reuse TAIGA's native update protocol. The Keychain secret is exchanged only
// by the two signed browsers. It never passes through the installer.
struct Browser {
    let product: Product
    let path: URL
    let pid: pid_t
    private let config: Endpoint

    private struct Endpoint: Decodable {
        let bundle: String
        let port: String
        let token: String
    }
    private struct Reply<T: Decodable>: Decodable { let result: T? }
    private struct Status: Decodable { let build: String; let profileLockVersion: Int }
    private struct Transfer: Decodable { let id: String; let status: String; let code: Int? }
    private struct Warning: Decodable { let open: Bool }
    private struct Quit: Decodable { let requested: Bool }
    private struct Download: Decodable {
        let complete: Bool
        let cancelled: Bool
        let interrupted: Bool?
        let removedFromList: Bool?
    }

    static func running(_ id: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
    }

    @MainActor static func open(_ path: URL, environment: [String: String] = [:]) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.hides = true
        if !environment.isEmpty { configuration.environment = environment }
        _ = try await NSWorkspace.shared.openApplication(at: path, configuration: configuration)
    }

    static func connect(_ product: Product, path: URL, installed: Release) async throws -> Browser {
        let deadline = ContinuousClock.now + .seconds(25)
        repeat {
            let owners = running(product.id)
            guard owners.count <= 1, owners.first?.bundleURL?.path == path.path || owners.isEmpty else {
                throw InstallError.busy
            }
            if let pid = owners.first?.processIdentifier,
               let data = try? PrivateFile.read(product.profile.appending(path: "control.json")),
               let config = try? JSONDecoder().decode(Endpoint.self, from: data),
               config.bundle == product.id, let port = UInt16(config.port), port > 0,
               config.port == String(port), !config.token.isEmpty {
                let browser = Browser(product: product, path: path, pid: pid, config: config)
                if try browser.ownsListener() {
                    let result: Status = try await browser.command("status")
                    guard result.build == String(installed.build), result.profileLockVersion == 1 else {
                        throw InstallError.busy
                    }
                    return browser
                }
            }
            try await Task.sleep(for: .milliseconds(200))
        } while ContinuousClock.now < deadline
        throw InstallError.busy
    }

    private func ownsListener() throws -> Bool {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(filePath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-iTCP@127.0.0.1:" + config.port, "-sTCP:LISTEN", "-Fp"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let owners = String(decoding: output, as: UTF8.self).split(separator: "\n").filter { $0.first == "p" }
        return process.terminationStatus == 0 && owners == ["p\(pid)"]
    }

    private func command<T: Decodable>(_ action: String, _ arguments: [String: String] = [:]) async throws -> T {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.bundleURL?.path == path.path, app.bundleIdentifier == product.id,
              let url = URL(string: "http://127.0.0.1:\(config.port)/command") else { throw InstallError.busy }
        var body = arguments
        body["requiredBundle"] = product.id
        body["action"] = action
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Bearer " + config.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let settings = URLSessionConfiguration.ephemeral
        settings.connectionProxyDictionary = [:]
        let session = URLSession(configuration: settings)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let value = try JSONDecoder().decode(Reply<T>.self, from: data).result else { throw InstallError.busy }
        return value
    }

    private func unsaved() async -> Bool {
        let state: Warning? = try? await command("cdp", ["method": "TAIGA.beforeUnload"])
        return state?.open == true
    }

    private var waiting: InstallError {
        InstallError("Проверьте несохранённые страницы в TAIGA и повторите обновление.",
                     "Check for unsaved pages in TAIGA and try the update again.")
    }

    func transfer(to candidate: URL) async throws {
        if await unsaved() { throw waiting }
        let rows: [Download] = try await command("downloads")
        if rows.contains(where: { $0.removedFromList != true && !$0.complete && !$0.cancelled && $0.interrupted != true }) {
            throw InstallError("Дождитесь окончания загрузок в TAIGA и повторите обновление.",
                               "Wait for TAIGA downloads to finish, then try the update again.")
        }
        guard try ownsListener() else { throw InstallError.busy }
        var job: Transfer = try await command("authorize_update", ["path": candidate.path])
        let id = job.id
        let deadline = ContinuousClock.now + .seconds(45)
        while job.status == "pending" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
            job = try await command("authorize_update")
            guard job.id == id else { throw InstallError.busy }
        }
        guard job.status == "authorized", job.code == 0 else {
            throw InstallError("TAIGA не смогла передать доступ к защищённым данным. Установка остановлена.",
                               "TAIGA could not transfer access to protected data. Installation stopped.")
        }
    }

    func quit() async throws {
        guard try ownsListener() else { throw InstallError.busy }
        let result: Quit = try await command("quit")
        guard result.requested else { throw InstallError.busy }
        let deadline = ContinuousClock.now + .seconds(40)
        while let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            guard ContinuousClock.now < deadline else { throw waiting }
            try await Task.sleep(for: .milliseconds(200))
            if await unsaved() { throw waiting }
        }
    }
}
