import Darwin
import Foundation

@main
struct TrashPlanSmoke {
    static func main() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL.resolvingSymlinksInPath()
        let id = ".cargo/registry/cache"
        let path = home.appendingPathComponent(id)
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        var stamp = stat()
        precondition(lstat(path.path, &stamp) == 0)
        let original = CacheItem(id: id, title: "Cargo", detail: "", path: path.path, bytes: 0, partial: false,
                                 scanDevice: UInt64(UInt32(bitPattern: stamp.st_dev)), scanInode: UInt64(stamp.st_ino))
        var calls: [URL] = []
        let moved = CacheTrash.move([original], home: home) { calls.append($0) }
        precondition(moved.moved.count == 1 && calls.map(\.path) == [path.path])
        try fm.moveItem(at: path, to: home.appendingPathComponent("old-cache"))
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        precondition(CacheTrash.move([original], home: home) { _ in fatalError() }.skipped.count == 1)
        try fm.removeItem(at: path)
        try fm.createSymbolicLink(at: path, withDestinationURL: home.appendingPathComponent("old-cache"))
        precondition(CacheTrash.move([original], home: home) { _ in fatalError() }.skipped.count == 1)
        let foreign = CacheItem(id: ".codex/tmp/arg0", title: "Agent", detail: "", path: home.path, bytes: 0, partial: false)
        precondition(!CacheTrash.canMove(foreign))
        print("PASS: selected cache identity, replaced directories, symlinks and protected Agent entries")
    }
}
