import AppKit
import Foundation
import Darwin

struct CareInstalledApp: Identifiable, Sendable {
    let url: URL
    let name: String
    let bundleID: String?
    let version: String
    let stamp: CareStamp
    let system: Bool
    var lastUsed: Date? = nil
    let usageDescriptions: [String: String]

    func unused(asOf now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard let lastUsed, let cutoff = calendar.date(byAdding: .month, value: -6, to: now) else { return false }
        return lastUsed < cutoff
    }
    var id: URL { url }

    var canRemove: Bool {
        guard !system, let bundleID, bundleID != Bundle.main.bundleIdentifier else { return false }
        return !bundleID.hasPrefix("com.apple.") && !bundleID.hasPrefix("org.lumaworkbench.")
    }
}

struct CareAppDetail: Sendable {
    let bytes: Int64
    let partial: Bool
    let matches: [URL]
}

enum CareApps {
    static let localRoot = URL(fileURLWithPath:"/Applications",isDirectory:true)
    static let systemRoot = URL(fileURLWithPath:"/System/Applications",isDirectory:true)
    static var userRoot: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications",isDirectory:true) }

    static func inventory(roots: [URL] = [localRoot, systemRoot, userRoot]) -> [CareInstalledApp] {
        var result: [CareInstalledApp] = []
        var seen = Set<URL>()
        for root in roots {
            guard let walk = FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isPackageKey],
                        options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if Task.isCancelled { return [] }
                guard let stamp = CareStamp.read(url), stamp.isDirectory else { walk.skipDescendants(); continue }
                if url.pathExtension.lowercased() != "app" {
                    if walk.level >= 2 { walk.skipDescendants() }
                    continue
                }
                walk.skipDescendants()
                guard seen.insert(url).inserted,
                      let metadata = info(url) else { continue }
                let lastUsed = NSMetadataItem(url: url)?.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date
                let name = (metadata["CFBundleDisplayName"] as? String) ?? (metadata["CFBundleName"] as? String) ?? url.deletingPathExtension().lastPathComponent
                let version = (metadata["CFBundleShortVersionString"] as? String) ?? (metadata["CFBundleVersion"] as? String) ?? "未知"
                result.append(CareInstalledApp(url:url,name:name,bundleID:metadata["CFBundleIdentifier"] as? String,version:version,
                                               stamp:stamp,system:CareFiles.inside(url,root:systemRoot),
                                               lastUsed: lastUsed, usageDescriptions:metadata.reduce(into: [:]) { entries, field in
                    guard field.key.hasPrefix("NS"), field.key.hasSuffix("UsageDescription"),
                          let value = field.value as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    entries[field.key] = String(value.prefix(2_048))
                }))
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func info(_ app: URL) -> [String:Any]? {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard let stamp = CareStamp.read(url), stamp.isRegular, stamp.size <= 4_194_304, let data = try? Data(contentsOf:url),
              let dict = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else { return nil }
        return dict
    }

    static func details(_ app: CareInstalledApp, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> CareAppDetail {
        var bytes: Int64 = 0
        var partial = false
        var count = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 4
        var inodes = Set<ino_t>()
        let walk = FileManager.default.enumerator(at:app.url,includingPropertiesForKeys:[],options:[],errorHandler:{ _,_ in partial = true; return true })
        if let walk {
            for case let url as URL in walk {
                count += 1
                if Task.isCancelled || count > 80_000 || (count % 128 == 0 && ProcessInfo.processInfo.systemUptime > deadline) {
                    partial = true; break
                }
                var info = stat()
                guard lstat(url.path,&info) == 0, info.st_dev == app.stamp.device else { partial = true; walk.skipDescendants(); continue }
                if (info.st_mode & S_IFMT) == S_IFREG && inodes.insert(info.st_ino).inserted { bytes += info.st_blocks * 512 }
            }
        } else { partial = true }
        guard let id = app.bundleID, !id.isEmpty, id.count < 256, id != ".", id != "..",
              id.range(of:"^[A-Za-z0-9._-]+$",options:.regularExpression) != nil else {
            return CareAppDetail(bytes:bytes,partial:partial,matches:[])
        }
        let library = home.appendingPathComponent("Library")
        let paths = ["Caches/" + id, "Preferences/" + id + ".plist", "Application Support/" + id,
                     "Containers/" + id, "Saved Application State/" + id + ".savedState", "HTTPStorages/" + id, "WebKit/" + id]
        let matches = paths.map { library.appendingPathComponent($0) }.filter { CareStamp.read($0) != nil }
        return CareAppDetail(bytes:bytes,partial:partial,matches:matches)
    }

    static func trash(_ app: CareInstalledApp, runningIDs: Set<String>,
                      allowed: [URL] = [localRoot,userRoot],
                      sink: (URL) throws -> Void = { try FileManager.default.trashItem(at:$0,resultingItemURL:nil) }) throws {
        guard app.canRemove, let id = app.bundleID, !runningIDs.contains(id),
              allowed.contains(where:{ CareFiles.inside(app.url,root:$0) }),
              app.url.path == CareFiles.canonical(app.url)?.path,
              CareStamp.read(app.url) == app.stamp, info(app.url)?["CFBundleIdentifier"] as? String == id else {
            throw CareFailure("请先退出应用并刷新清单。系统应用及已变更的位置无法在此卸载。")
        }
        try sink(app.url)
    }
}
