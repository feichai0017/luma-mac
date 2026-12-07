import AppKit
import Darwin
import Foundation

struct AppPreferenceReset {
    let directory: URL
    var allowed: [URL] = [CareApps.localRoot, CareApps.userRoot]
    var running: (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    static let local = Self(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Luma/PreferenceBackups", isDirectory: true))

    private func bundleID(_ app: CareInstalledApp) throws -> String {
        guard let id = app.bundleID, id.utf8.count <= 200, app.canRemove,
              id.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil,
              allowed.contains(where: { CareFiles.inside(app.url, root: $0) }),
              CareFiles.canonical(app.url)?.path == app.url.path,
              CareStamp.read(app.url) == app.stamp, Bundle(url: app.url)?.bundleIdentifier == id else {
            throw CareFailure("应用身份或安装位置已改变，请刷新应用列表。")
        }
        return id
    }

    private func withLock<T>(_ action: () throws -> T) throws -> T {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
              (info.st_mode & 0o077) == 0, CareFiles.canonical(directory)?.path == directory.path else {
            throw CareFailure("偏好备份目录必须是当前用户的私有目录。")
        }
        let fd = open(directory.appendingPathComponent("lock").path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_CREAT, 0o600)
        guard fd >= 0 else { throw CareFailure("无法访问偏好备份目录。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CareFailure("另一个偏好操作正在使用备份。") }
        return try action()
    }

    private func file(_ id: String) -> URL { directory.appendingPathComponent(id + ".plist") }
    func hasBackup(_ app: CareInstalledApp) -> Bool {
        guard let id = try? bundleID(app) else { return false }
        return CareStamp.read(file(id))?.isRegular == true
    }

    private func read(_ id: String) throws -> [String: Any] {
        guard CFPreferencesSynchronize(id as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw CareFailure("macOS 无法同步这个应用的用户偏好。")
        }
        return CFPreferencesCopyMultiple(nil, id as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any] ?? [:]
    }

    private func check(_ id: String, keys: Dictionary<String, Any>.Keys) throws {
        guard !running(id) else { throw CareFailure("请先退出此应用，再处理它的偏好。") }
        guard !keys.contains(where: { CFPreferencesAppValueIsForced($0 as CFString, id as CFString) }) else {
            throw CareFailure("此应用包含组织管理的偏好，未执行更改。")
        }
    }

    private func snapshot(_ values: [String: Any], id: String) throws {
        let bytes = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        guard bytes.count <= 8 * 1024 * 1024 else { throw CareFailure("偏好超过 8 MiB，未执行重置。") }
        let temp = directory.appendingPathComponent(UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CareFailure("无法创建偏好备份。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temp) }
        try handle.write(contentsOf: bytes); try handle.synchronize()
        guard renamex_np(temp.path, file(id).path, UInt32(RENAME_EXCL)) == 0 else {
            throw CareFailure("已存在恢复点，或无法保存新备份。")
        }
    }

    func reset(_ app: CareInstalledApp) throws {
        let id = try bundleID(app)
        try withLock {
            guard CareStamp.read(file(id)) == nil else { throw CareFailure("已有恢复点，请先还原或丢弃备份。") }
            let values = try read(id)
            guard !values.isEmpty else { throw CareFailure("此应用没有可访问的普通用户偏好。") }
            try check(id, keys: values.keys)
            try snapshot(values, id: id)
            guard NSDictionary(dictionary: try read(id)).isEqual(to: values) else { throw CareFailure("偏好在操作期间改变，已保留恢复点。") }
            try check(id, keys: values.keys)
            CFPreferencesSetMultiple(nil, Array(values.keys) as CFArray, id as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard Set(try read(id).keys).isDisjoint(with: values.keys) else { throw CareFailure("系统未完成重置，已保留恢复点。") }
        }
    }

    func restore(_ app: CareInstalledApp) throws {
        let id = try bundleID(app)
        try withLock {
            let url = file(id)
            guard let stamp = CareStamp.read(url), stamp.isRegular, stamp.size <= 8 * 1024 * 1024,
                  let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] else {
                throw CareFailure("找不到有效的偏好恢复点。")
            }
            let current = try read(id)
            try check(id, keys: saved.keys)
            let intersecting = current.filter { saved[$0.key] != nil }
            let prior = saved.filter { intersecting[$0.key] != nil }
            guard NSDictionary(dictionary: intersecting).isEqual(to: prior) else {
                throw CareFailure("应用已写入同名的新设置。为保留这些更改，未执行还原。")
            }
            CFPreferencesSetMultiple(saved as CFDictionary, nil, id as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            let recovered = try read(id).filter { saved[$0.key] != nil }
            guard NSDictionary(dictionary: recovered).isEqual(to: saved) else { throw CareFailure("未能核实还原结果，恢复点仍保留。") }
            try FileManager.default.removeItem(at: url)
        }
    }

    func discard(_ app: CareInstalledApp) throws {
        let id = try bundleID(app)
        try withLock { try FileManager.default.removeItem(at: file(id)) }
    }
}
