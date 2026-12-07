import CoreWLAN
import Darwin
import Foundation

enum DeskDocumentVersions {
    struct Revision: Identifiable {
        let id = UUID()
        let document: URL
        let stamp: CareStamp
        let version: NSFileVersion
    }
    struct Review {
        let document: URL
        let rows: [Revision]
        let protectedCount: Int
    }
    private static func stamp(_ url: URL) throws -> CareStamp {
        var inode = stat()
        guard lstat(url.path, &inode) == 0, inode.st_uid == getuid(), let stamp = CareStamp.read(url),
              stamp.isRegular, stamp.isOnline, (try url.resourceValues(forKeys: [.volumeIsLocalKey])).volumeIsLocal == true else {
            throw CareFailure("请选择一个已下载、属于当前用户的本地普通文件。")
        }
        try CareLocality().requireLocal(url)
        return stamp
    }

    private static func read(_ document: URL) throws -> Review {
        let identity = try stamp(document)
        guard let current = NSFileVersion.currentVersionOfItem(at: document) else {
            throw CareFailure("系统没有返回这个文档的当前版本。")
        }
        let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: document) ?? []
        let all = NSFileVersion.otherVersionsOfItem(at: document) ?? []
        let rows = all.filter { item in
            item.hasLocalContents && !item.isConflict && !item.isEqual(current) &&
            !conflicts.contains(where: { $0.isEqual(item) })
        }.map { Revision(document: document, stamp: identity, version: $0) }.sorted {
            ($0.version.modificationDate ?? .distantPast) > ($1.version.modificationDate ?? .distantPast)
        }
        guard try stamp(document) == identity else { throw CareFailure("文档已变化，请重新读取版本。") }
        return Review(document: document, rows: rows, protectedCount: all.count - rows.count)
    }

    static func inspect(_ selected: URL) throws -> Review {
        let supplied = try stamp(selected)
        guard let url = CareFiles.canonical(selected), try stamp(url) == supplied else {
            throw CareFailure("选定文档的位置发生变化。")
        }
        var coordination: NSError?
        var result: Result<Review, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { local in
            result = Result { try read(local) }
        }
        if let coordination { throw coordination }
        guard let result else { throw CareFailure("系统未能协调读取文档版本。") }
        return try result.get()
    }

    static func remove(_ choice: Revision) throws {
        var coordination: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: choice.document, options: [], error: &coordination) { local in
            result = Result {
                guard local.standardizedFileURL == choice.document.standardizedFileURL,
                      try stamp(local) == choice.stamp else { throw CareFailure("文档已移动或变化，请重新选择旧版本。") }
                let updated = try read(local)
                guard let match = updated.rows.first(where: { $0.version.isEqual(choice.version) }) else {
                    throw CareFailure("这个旧版本已不可用或正在解决冲突。请刷新列表。")
                }
                try match.version.remove()
            }
        }
        if let coordination { throw coordination }
        guard let result else { throw CareFailure("系统未能协调移除这个版本。") }
        try result.get()
    }
}

struct DeskWiFi {
    enum Connection: Equatable { case off, connected(Data), unknown }
    struct Snapshot {
        let device: String
        let profiles: [Data]
        let connection: Connection
        let complete: Bool
        var unique: [Data] { Array(Set(profiles)).sorted { $0.lexicographicallyPrecedes($1) } }

        func removable(_ ssid: Data) -> Bool {
            guard complete, let name = DeskWiFi.safeName(ssid),
                  profiles.filter({ candidate in
                      guard let text = String(data: candidate, encoding: .utf8) else { return false }
                      return text.compare(name, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
                  }).count == 1, profiles.contains(ssid) else { return false }
            switch connection {
            case .off: return true
            case .connected(let active):
                guard let other = String(data: active, encoding: .utf8) else { return false }
                return other.compare(name, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != .orderedSame
            case .unknown: return false
            }
        }
    }

    static func safeName(_ bytes: Data) -> String? {
        guard (1...32).contains(bytes.count), let name = String(data: bytes, encoding: .utf8),
              Data(name.utf8) == bytes, !name.hasPrefix("-"), !name.contains("\u{fffd}"),
              !["<redacted>", "<hidden>", "(null)"].contains(name.lowercased()),
              name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name
    }

    private static func command(_ args: [String]) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        process.arguments = args
        process.environment = ["LC_ALL": "C", "LANG": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        defer { timeout.cancel(); try? pipe.fileHandleForReading.close() }
        let outcome = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, outcome.count < 65_536,
              let response = String(data: outcome, encoding: .utf8) else {
            throw CareFailure("系统未能完成 Wi-Fi 请求，可以在「系统设置」中继续。")
        }
        return response.trimmingCharacters(in: .newlines)
    }

    static func snapshot() throws -> Snapshot {
        let client = CWWiFiClient.shared()
        guard let hardware = client.interface(), let device = hardware.interfaceName,
              device.range(of: "^en[0-9]+$", options: .regularExpression) != nil,
              let config = hardware.configuration() else {
            throw CareFailure("macOS 未提供 Wi-Fi 偏好列表。请打开 Wi-Fi 设置的「高级」查看。")
        }
        let items = config.networkProfiles.array
        let names = items.compactMap { ($0 as? CWNetworkProfile)?.ssidData }
        let power = try command(["-getairportpower", device])
        let connection: Connection
        if !hardware.powerOn(), power == "Wi-Fi Power (\(device)): Off" { connection = .off }
        else if hardware.powerOn(), let current = hardware.ssidData(), safeName(current) != nil {
            connection = .connected(current)
        } else { connection = .unknown }
        let singleInterface = client.interfaceNames() == [device]
        return Snapshot(device: device, profiles: names, connection: connection, complete: singleInterface && names.count == items.count)
    }

    // Re-read the raw profile identity and current association immediately before the single-network command.
    static func forget(_ selected: Data, from reviewed: Snapshot,
                       state: () throws -> Snapshot = DeskWiFi.snapshot,
                       forgetOne: (String, String) throws -> Void = { device, name in
                           _ = try command(["-removepreferredwirelessnetwork", device, name])
                       }) throws {
        let current = try state()
        guard reviewed.device == current.device, let name = safeName(selected), reviewed.removable(selected),
              current.removable(selected) else { throw CareFailure("网络已变化、正在使用或无法确认，请刷新或进入系统设置。") }
        try forgetOne(current.device, name)
        let final = try state()
        guard final.device == current.device, final.complete, !final.profiles.contains(selected) else {
            throw CareFailure("macOS 未确认这个网络已移除，请在系统设置核对。")
        }
    }
}
