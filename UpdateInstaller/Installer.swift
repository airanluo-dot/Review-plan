import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

private typealias Failure = SoftwareUpdateFailure

/// Neither path nor a program to execute can be supplied by the client. The
/// target is always the enclosing application running the calling process.
private struct Product {
    let url: URL
    let version: SoftwareVersion
    let hash: Data
    let team: String?
    let volume: dev_t
    let inode: ino_t

    static func checkedCode(_ url: URL, identifier: String, nested: Bool) throws -> NSDictionary {
        var code: SecStaticCode?
        let flags = SecCSFlags(
            rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures
                | (nested ? kSecCSCheckNestedCode : 0))
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
        else { throw Failure.invalidApp }
        var details: CFDictionary?
        guard
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &details)
                == errSecSuccess, let info = details as NSDictionary?,
            info[kSecCodeInfoIdentifier] as? String == identifier,
            let codeFlags = (info[kSecCodeInfoFlags] as? NSNumber)?.intValue, codeFlags & 0x10000 != 0
        else { throw Failure.invalidApp }
        return info
    }

    init(_ location: URL, incoming: Bool = false) throws {
        let root = location.standardizedFileURL.resolvingSymlinksInPath()
        var statInfo = stat()
        guard root.pathExtension == "app", lstat(root.path, &statInfo) == 0, statInfo.st_mode & S_IFMT == S_IFDIR,
            statInfo.st_uid == getuid() || statInfo.st_uid == 0,
            !root.path.contains("/AppTranslocation/"), !root.path.hasPrefix("/Volumes/ReviewPlan"),
            let data = try? Data(contentsOf: root.appendingPathComponent("Contents/Info.plist")),
            let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            info["CFBundleIdentifier"] as? String == SoftwareRelease.bundleID,
            info["CFBundleExecutable"] as? String == "ReviewPlan",
            let version = SoftwareVersion(bundleInfo: info)
        else { throw Failure.notInstalled }
        let signed = try Self.checkedCode(root, identifier: SoftwareRelease.bundleID, nested: true)
        guard let hash = signed[kSecCodeInfoUnique] as? Data, !hash.isEmpty,
            let entitlements = signed[kSecCodeInfoEntitlementsDict] as? [String: Any],
            (entitlements["com.apple.security.app-sandbox"] as? Bool) == true,
            entitlements["com.apple.security.cs.disable-library-validation"] as? Bool != true
        else { throw Failure.invalidApp }
        if incoming {
            let allowed: Set<String> = [
                "com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-write",
                "com.apple.security.files.bookmarks.app-scope", "com.apple.security.network.client",
                "com.apple.security.device.audio-input",
            ]
            guard Set(entitlements.keys) == allowed, entitlements.values.allSatisfy({ $0 as? Bool == true }),
                info["LSMinimumSystemVersion"] as? String == "27.0"
            else { throw Failure.invalidApp }
            let helper = root.appendingPathComponent("Contents/XPCServices/UpdateInstaller.xpc")
            let helperInfo = try Self.checkedCode(helper, identifier: SoftwareRelease.serviceID, nested: false)
            guard (helperInfo[kSecCodeInfoEntitlementsDict] as? NSDictionary)?.count ?? 0 == 0 else {
                throw Failure.invalidApp
            }
        }
        self.hash = hash
        self.team = signed[kSecCodeInfoTeamIdentifier] as? String
        self.url = root
        self.version = version
        self.volume = statInfo.st_dev
        self.inode = statInfo.st_ino
    }

    func checkPeer(_ pid: pid_t) throws {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
            app.bundleIdentifier == SoftwareRelease.bundleID,
            app.executableURL?.resolvingSymlinksInPath().path
                == url.appendingPathComponent("Contents/MacOS/ReviewPlan").path
        else { throw Failure.uncertain }
        var code: SecCode?
        let attr = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attr, [], &code) == errSecSuccess, let code,
            SecCodeCheckValidity(code, [], nil) == errSecSuccess
        else { throw Failure.invalidApp }
        var information: CFDictionary?
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
            SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess,
            (information as NSDictionary?)?[kSecCodeInfoUnique] as? Data == hash
        else { throw Failure.invalidApp }
    }

    func unchanged(at path: URL) -> Bool {
        var current = stat()
        return lstat(path.path, &current) == 0 && current.st_dev == volume && current.st_ino == inode
            && current.st_mode & S_IFMT == S_IFDIR
    }
}

private final class Installer: NSObject, UpdateInstalling, @unchecked Sendable {
    let installed: Product
    let caller: pid_t
    static let serial = DispatchQueue(label: "ReviewPlan.software-update.install")

    init(installed: Product, caller: pid_t) {
        self.installed = installed
        self.caller = caller
    }

    func install(
        _ envelope: Data, archive: Data, inBackground: Bool, allowBeta: Bool, reply: @escaping (Int) -> Void
    ) {
        Self.serial.async { [self] in
            do {
                try replace(envelope: envelope, bytes: archive, background: inBackground, allowBeta: allowBeta)
                reply(0)
            } catch let reason as Failure { reply(reason.rawValue) } catch { reply(Failure.package.rawValue) }
        }
    }

    private func exchange(_ current: Product, _ next: Product) throws {
        let a = installed.url
        let b = next.url
        guard current.unchanged(at: a), next.unchanged(at: b) else { throw Failure.uncertain }
        guard renameatx_np(AT_FDCWD, a.path, AT_FDCWD, b.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure.permissions
        }
    }

    private func replace(envelope: Data, bytes: Data, background: Bool, allowBeta: Bool) throws {
        let release = try SoftwareRelease.verified(envelope)
        guard allowBeta || release.channel == .stable else { throw Failure.manifest }
        try release.requireNewer(than: installed.version)
        try release.validateArchive(bytes)
        try installed.checkPeer(caller)
        let fm = FileManager.default, root = installed.url, parent = root.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parent.path),
            (try? root.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) != true
        else {
            throw Failure.permissions
        }
        let values = try parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let space = values.volumeAvailableCapacityForImportantUsage, space < release.length * 6 {
            throw Failure.insufficientSpace
        }
        // A private, unique sibling on the same volume permits an atomic
        // exchange. Never remove an external destination or an unknown file.
        let stage = parent.appendingPathComponent(".ReviewPlan-Update-" + UUID().uuidString, isDirectory: true)
        guard mkdir(stage.path, 0o700) == 0 else { throw Failure.permissions }
        var owned = stat()
        guard lstat(stage.path, &owned) == 0, owned.st_uid == getuid(), owned.st_mode & S_IFMT == S_IFDIR else {
            throw Failure.permissions
        }
        var preserve = false
        defer {
            var check = stat()
            if !preserve, lstat(stage.path, &check) == 0, check.st_dev == owned.st_dev, check.st_ino == owned.st_ino
            {
                try? fm.removeItem(at: stage)
            }
        }
        let archive = stage.appendingPathComponent("update.zip")
        try bytes.write(to: archive, options: .withoutOverwriting)
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        extract.arguments = ["-x", "-k", archive.path, stage.path]
        extract.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        extract.standardOutput = FileHandle.nullDevice
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0,
            Set(try fm.contentsOfDirectory(atPath: stage.path)) == Set(["update.zip", "ReviewPlan.app"])
        else {
            throw Failure.package
        }
        let candidate = stage.appendingPathComponent("ReviewPlan.app", isDirectory: true)
        guard candidate.resolvingSymlinksInPath().path == candidate.path else { throw Failure.invalidApp }
        let next = try Product(candidate, incoming: true)
        guard next.version == release.version,
            installed.team == nil || next.team == installed.team
        else { throw Failure.invalidApp }
        try installed.checkPeer(caller)
        let current = try Product(root)
        guard current.hash == installed.hash, current.inode == installed.inode,
            NSRunningApplication.runningApplications(withBundleIdentifier: SoftwareRelease.bundleID).allSatisfy({
                $0.processIdentifier == caller || $0.bundleURL?.resolvingSymlinksInPath().path != root.path
            })
        else { throw Failure.busy }
        try exchange(installed, next)
        preserve = true
        do {
            guard next.unchanged(at: root), try Product(root, incoming: true).hash == next.hash else {
                throw Failure.uncertain
            }
            try relaunch(location: root, background: background)
            // Only the prior authenticated bundle can be removed. If the
            // staging folder was changed, leave it for explicit inspection.
            preserve = !installed.unchanged(at: candidate)
        } catch {
            guard next.unchanged(at: root), installed.unchanged(at: candidate),
                renameatx_np(AT_FDCWD, root.path, AT_FDCWD, candidate.path, UInt32(RENAME_SWAP)) == 0
            else { throw Failure.rollback }
            preserve = false
            throw Failure.launch
        }
    }

    private func relaunch(location: URL, background: Bool) throws {
        let signal = DispatchSemaphore(value: 0)
        let result = LaunchResult()
        let options = NSWorkspace.OpenConfiguration()
        options.activates = !background
        options.createsNewApplicationInstance = true
        options.promptsUserIfNeeded = !background
        options.arguments = ["--reviewplan-upgrade-from", String(caller)]
        NSWorkspace.shared.openApplication(at: location, configuration: options) { [caller] app, error in
            result.accept(
                app != nil && error == nil && app?.processIdentifier != caller
                    && app?.bundleURL?.resolvingSymlinksInPath().path == location.path)
            signal.signal()
        }
        guard signal.wait(timeout: .now() + .seconds(45)) == .success, result.started else { throw Failure.launch }
    }
}

private final class LaunchResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func accept(_ next: Bool) { lock.withLock { value = next } }
    var started: Bool { lock.withLock { value } }
}

final class InstallerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        do {
            let service = Bundle.main.bundleURL.standardizedFileURL.resolvingSymlinksInPath()
            let host = service.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            guard service.path == host.appendingPathComponent("Contents/XPCServices/UpdateInstaller.xpc").path,
                connection.effectiveUserIdentifier == getuid()
            else { return false }
            let product = try Product(host)
            try product.checkPeer(connection.processIdentifier)
            let digest = product.hash.map { String(format: "%02x", $0) }.joined()
            connection.setCodeSigningRequirement("cdhash H\"\(digest)\"")
            connection.exportedInterface = NSXPCInterface(with: UpdateInstalling.self)
            connection.exportedObject = Installer(installed: product, caller: connection.processIdentifier)
            connection.resume()
            return true
        } catch { return false }
    }
}

@main enum Service {
    static func main() {
        let delegate = InstallerDelegate()
        let listener = NSXPCListener.service()
        listener.delegate = delegate
        withExtendedLifetime(delegate) { listener.resume() }
    }
}
