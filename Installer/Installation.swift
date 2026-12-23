import Foundation

private var files: FileManager { .default }

// Never unlink the browser's lock files. Its other updater and the browser
// coordinate on these same inodes, including a nonempty recovery marker.
final class PrivateFile {
    let descriptor: Int32

    init(_ url: URL, lock: Bool) throws {
        let flags = (lock ? O_CREAT | O_RDWR : O_RDONLY) | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let fd = open(url.path, flags, 0o600)
        guard fd >= 0 else { throw InstallError.unsafePath }
        var state = stat()
        guard fstat(fd, &state) == 0, state.st_mode & S_IFMT == S_IFREG,
              state.st_nlink == 1, state.st_uid == getuid(), state.st_mode & 0o077 == 0 else {
            close(fd)
            throw InstallError.unsafePath
        }
        if lock && flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            throw InstallError.busy
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    func contents() throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 4097)
        let count = pread(descriptor, &buffer, 4097, 0)
        guard count >= 0 && count <= 4096 else { throw InstallError.busy }
        return Data(buffer.prefix(count))
    }

    static func read(_ url: URL) throws -> Data { try PrivateFile(url, lock: false).contents() }
}

struct Installation: Sendable {
    let product: Product
    let destination: URL
    private var profile: URL { product.profile }
    private var folder: URL { destination.deletingLastPathComponent() }
    private var stage: URL { folder.appending(path: ".taiga-dmg-\(product.id)", directoryHint: .isDirectory) }
    private var candidate: URL { stage.appending(path: product.appName, directoryHint: .isDirectory) }
    private var receipt: URL { stage.appending(path: "transaction.json") }
    private var selector: URL { profile.appending(path: "storage-version.json") }
    private var instance: URL { profile.appending(path: ".instance.lock") }

    struct Plan: Equatable, Sendable {
        let installed: Release?
        let recovery: Bool
    }

    private struct Receipt: Codable, Equatable {
        let path: String
        let before: String?
        let after: String
    }

    private func exists(_ url: URL) throws -> Bool {
        var state = stat()
        if lstat(url.path, &state) != 0 {
            if errno == ENOENT { return false }
            throw InstallError.unsafePath
        }
        guard state.st_mode & S_IFMT != S_IFLNK else { throw InstallError.unsafePath }
        return true
    }

    private func checkPrivateDirectory(_ url: URL) throws {
        var state = stat()
        guard lstat(url.path, &state) == 0, state.st_mode & S_IFMT == S_IFDIR,
              state.st_uid == getuid(), state.st_mode & 0o022 == 0 else { throw InstallError.unsafePath }
    }

    private func service() throws -> String? {
        guard try exists(selector) else {
            if try exists(profile.appending(path: "Chromium")) { throw InstallError.storage }
            return nil
        }
        let value = try JSONDecoder().decode([String: String].self, from: PrivateFile.read(selector))
        guard value.count == 1, let service = value["service"] else { throw InstallError.storage }
        return service
    }

    private func previous(_ installed: Release?) throws -> Receipt? {
        guard try exists(stage) else { return nil }
        try checkPrivateDirectory(stage)
        let record = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: receipt))
        guard record.path == destination.path, record.after == product.digest,
              record.before == installed?.digest || record.after == installed?.digest else {
            throw InstallError.busy
        }
        return record
    }

    func plan() throws -> Plan {
        guard destination.pathExtension == "app", destination.path == destination.standardizedFileURL.path,
              !destination.path.hasPrefix(profile.path + "/"), !profile.path.hasPrefix(destination.path + "/"),
              !folder.pathComponents.contains(where: { $0.hasSuffix(".app") || $0.hasPrefix(".taiga-") })
        else { throw InstallError.unsafePath }
        let installed = try exists(destination) ? try product.inspect(destination) : nil
        try installed?.checkUpgrade(to: product)
        if try exists(profile) { try checkPrivateDirectory(profile) }
        let pending = try previous(installed)
        if let service = try service() {
            let owner = installed?.digest ?? product.digest
            guard service == product.service(owner) ||
                    (pending != nil && installed != nil && service == product.service(product.digest)) else {
                throw InstallError.storage
            }
        }
        return Plan(installed: installed, recovery: pending != nil)
    }

    private func prepare() throws {
        if try !exists(folder) {
            guard folder.standardizedFileURL == URL.homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)
            else { throw InstallError.unsafePath }
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let volume = try folder.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsReadOnlyKey])
        guard volume.volumeIsLocal == true, volume.volumeIsReadOnly == false,
              folder.path == folder.resolvingSymlinksInPath().path, files.isWritableFile(atPath: folder.path)
        else { throw InstallError.unsafePath }
        if try !exists(profile) {
            try files.createDirectory(at: profile, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try checkPrivateDirectory(profile)
    }

    private func extract() throws -> Release {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", product.archive.path, stage.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallError("Не удалось распаковать TAIGA. Проверьте свободное место и образ.",
                               "Could not unpack TAIGA. Check disk space and the disk image.")
        }
        let release = try product.inspect(candidate)
        guard release.build == product.build, release.digest == product.digest,
              release.engine.verified == true else { throw InstallError.invalid }
        return release
    }

    // Authorization selects the new Keychain service before the swap. If the
    // user cancels quit, or the installer stops early, keep the old owner usable.
    private func restoreSelector(_ installed: Release?) throws {
        guard let installed, installed.digest != product.digest, let current = try service() else { return }
        let old = product.service(installed.digest)
        if current == old { return }
        guard current == product.service(product.digest) else { throw InstallError.storage }
        let temporary = profile.appending(path: ".restore-\(UUID().uuidString).json")
        defer { try? files.removeItem(at: temporary) }
        let data = try JSONEncoder().encode(["service": old])
        try data.write(to: temporary, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        guard rename(temporary.path, selector.path) == 0 else { throw InstallError.storage }
    }

    func install(_ expected: Plan, openBrowser: @MainActor @Sendable (URL) async throws -> Void = { url in
        try await Browser.open(url)
    }, progress: @Sendable (String) -> Void) async throws {
        try prepare()
        let update = try PrivateFile(profile.appending(path: ".update.lock"), lock: true)
        defer { withExtendedLifetime(update) {} }
        if try exists(instance), try !PrivateFile.read(instance).isEmpty { throw InstallError.busy }
        guard try plan() == expected else { throw InstallError.busy }
        let old = expected.installed
        if expected.recovery {
            try restoreSelector(old)
            try files.removeItem(at: stage)
        }
        if old?.digest == product.digest { return }
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let record = Receipt(path: destination.path, before: old?.digest, after: product.digest)
        var swapped = false
        var instanceLock: PrivateFile?
        defer { withExtendedLifetime(instanceLock) {} }
        do {
            try JSONEncoder().encode(record).write(to: receipt, options: .atomic)
            progress(localized("Проверяем новую сборку…", "Checking the new build…"))
            let incoming = try extract()
            if let old, !incoming.engine.supports(old.engine) { throw InstallError.invalid }
            let protected = try service() != nil
            if let old, protected {
                progress(localized("Передаём доступ к профилю…", "Transferring profile access…"))
                guard try product.inspect(destination) == old else { throw InstallError.busy }
                if Browser.running(product.id).isEmpty { try await openBrowser(destination) }
                let browser = try await Browser.connect(product, path: destination, installed: old)
                try await browser.transfer(to: candidate)
                guard try service() == product.service(incoming.digest) else { throw InstallError.storage }
                progress(localized("Ждём завершения TAIGA. Проверьте открытые страницы.",
                                   "Waiting for TAIGA to quit. Check your open pages."))
                try await browser.quit()
            }
            progress(localized("Устанавливаем TAIGA…", "Installing TAIGA…"))
            let lock = try PrivateFile(instance, lock: true)
            instanceLock = lock
            guard try lock.contents().isEmpty, Browser.running(product.id).isEmpty,
                  try service() == (protected ? product.service(incoming.digest) : nil),
                  try product.inspect(candidate) == incoming else { throw InstallError.busy }
            if let old {
                guard try product.inspect(destination) == old else { throw InstallError.busy }
            }
            let flags = UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)
            guard renamex_np(candidate.path, destination.path, flags) == 0 else { throw InstallError.unsafePath }
            swapped = true
            guard try product.inspect(destination) == incoming else { throw InstallError.invalid }
        } catch {
            if swapped {
                let flags = UInt32(old == nil ? RENAME_EXCL : RENAME_SWAP)
                guard renamex_np(destination.path, candidate.path, flags) == 0 else { throw InstallError.busy }
            }
            try restoreSelector(old)
            try files.removeItem(at: stage)
            throw error
        }
        try files.removeItem(at: stage)
    }
}
