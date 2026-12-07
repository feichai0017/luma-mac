import Darwin
import Foundation

struct CacheTrashResult: Sendable {
    var moved: [String] = []
    var skipped: [String] = []
}

enum CacheTrash {
    // These entries store downloaded package archives or cache content. The scan
    // also reports user data, CLI session support files and active render caches;
    // none of those are eligible for this workflow.
    static let eligiblePaths: Set<String> = [
        "Library/Caches/Homebrew/downloads", "Library/Caches/pip", ".npm/_cacache",
        ".cargo/registry/cache", ".rustup/downloads", ".cache/zig"
    ]

    static func canMove(_ item: CacheItem) -> Bool {
        eligiblePaths.contains(item.id) && !item.partial && item.scanDevice != nil && item.scanInode != nil
    }

    static func move(_ items: [CacheItem],
                     home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     recycler: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> CacheTrashResult {
        var result = CacheTrashResult()
        let base = home.standardizedFileURL.resolvingSymlinksInPath()
        for item in items where canMove(item) {
            let url = base.appendingPathComponent(item.id).standardizedFileURL
            var statInfo = stat()
            guard url.path == item.path,
                  url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
                  lstat(url.path, &statInfo) == 0, (statInfo.st_mode & S_IFMT) == S_IFDIR,
                  statInfo.st_uid == geteuid(),
                  UInt64(UInt32(bitPattern: statInfo.st_dev)) == item.scanDevice,
                  UInt64(statInfo.st_ino) == item.scanInode else {
                result.skipped.append(item.title + " · 路径、权限或目录已改变，请重新扫描")
                continue
            }
            do {
                try recycler(url)
                result.moved.append(item.title)
            } catch {
                result.skipped.append(item.title + " · " + error.localizedDescription)
            }
        }
        return result
    }
}
