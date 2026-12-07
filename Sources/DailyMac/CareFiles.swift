import Foundation
import Darwin
import CryptoKit
import UniformTypeIdentifiers

struct CareStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let allocated: Int64
    let links: UInt16
    let size: Int64
    let mode: mode_t
    let flags: UInt32
    let mtime: Int
    let modifiedNanos: Int
    let changed: Int
    let changedNanos: Int

    init(_ stat: stat) {
        device = stat.st_dev
        inode = stat.st_ino
        allocated = Int64(stat.st_blocks) * 512
        links = stat.st_nlink
        size = stat.st_size
        mode = stat.st_mode
        flags = stat.st_flags
        mtime = stat.st_mtimespec.tv_sec
        modifiedNanos = stat.st_mtimespec.tv_nsec
        changed = stat.st_ctimespec.tv_sec
        changedNanos = stat.st_ctimespec.tv_nsec
    }

    static func read(_ url: URL) -> Self? {
        var value = stat()
        return lstat(url.path, &value) == 0 ? Self(value) : nil
    }
    var isRegular: Bool { (mode & S_IFMT) == S_IFREG }
    var isDirectory: Bool { (mode & S_IFMT) == S_IFDIR }
    var isOnline: Bool { (flags & UInt32(SF_DATALESS)) == 0 }
    func sameObject(as other: Self) -> Bool { device == other.device && inode == other.inode }
}

struct CareFile: Identifiable, Sendable {
    let url: URL
    let stamp: CareStamp
    var id: URL { url }
    var downloadSource: String? = nil
    var modified: Date { Date(timeIntervalSince1970: Double(stamp.mtime)) }
}

enum DownloadOrder: String, CaseIterable {
    case newest = "修改时间", size = "大小", name = "名称"

    func filter(_ rows: [CareFile], query: String, source: String, ascending: Bool,
                ignored: Set<String>, showIgnored: Bool) -> [CareFile] {
        rows.filter { file in
            ignored.contains(file.url.path) == showIgnored &&
                (source.isEmpty || file.downloadSource == source) &&
                (query.isEmpty || file.url.lastPathComponent.localizedStandardContains(query))
        }.sorted { a, b in
            switch self {
            case .newest where a.modified != b.modified: return ascending ? a.modified < b.modified : a.modified > b.modified
            case .size where a.stamp.size != b.stamp.size: return ascending ? a.stamp.size < b.stamp.size : a.stamp.size > b.stamp.size
            case .name:
                let comparison = a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent)
                if comparison != .orderedSame { return comparison == (ascending ? .orderedAscending : .orderedDescending) }
                fallthrough
            default: return a.url.path < b.url.path
            }
        }
    }
}

struct CareDuplicate: Identifiable, Sendable {
    let keeper: CareFile
    let copies: [CareFile]
    var id: URL { keeper.url }
}

enum FolderFileKind: String, CaseIterable, Sendable {
    case image = "图像", video = "视频", audio = "音频", document = "文稿与源码"
    case archive = "归档与安装包", shared = "硬链接文件", other = "其他文件"

    static func classify(_ url: URL, links: UInt16) -> Self {
        if links > 1 { return .shared }
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return .other }
        if ["dmg", "iso", "pkg", "mpkg", "xip", "gz", "xz", "zst", "bz2", "tgz", "7z", "rar"].contains(ext) { return .archive }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .presentation) ||
            type.conforms(to: .spreadsheet) || type.conforms(to: .compositeContent) ||
            ["json","yaml","yml","toml","csv","docx","xlsx","pptx","rs","go","kt"].contains(ext) { return .document }
        return .other
    }
}

struct FolderFileTotals: Sendable {
    var bytes: Int64 = 0
    var count = 0
    var largest = [CareFile]()

    mutating func record(_ file: CareFile) {
        bytes += file.stamp.allocated
        count += 1
        if largest.count < 8 || file.stamp.allocated >= largest.last!.stamp.allocated {
            largest.append(file)
            largest.sort { a, b in
                a.stamp.allocated == b.stamp.allocated ? a.url.path < b.url.path : a.stamp.allocated > b.stamp.allocated
            }
            if largest.count > 8 { largest.removeLast() }
        }
    }
}

struct CareCatalog: Sendable {
    let root: URL
    let rootStamp: CareStamp
    var breakdown: [FolderFileKind: FolderFileTotals] = [:]
    var downloads: [CareFile] = []
    var large: [CareFile] = []
    var old: [CareFile] = []
    var duplicates: [CareDuplicate] = []
    var filesChecked = 0
    var skipped = 0
    var cloudLocations = 0
    var limited = false
    var comparisonLimited = false
}

struct CareFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct CareTrashReport {
    var moved = 0
    var errors: [String] = []
}

/// Ask the OS for fresh locality information. File Provider sync roots need an
/// independent path check because their items can report isUbiquitousItem == false.
struct CareLocality {
    enum Location { case local, cloud, unknown }
    let syncRoots: [String]
    let readFlag: (URL) throws -> Bool?

    static func readSystemFlag(_ fresh: URL) throws -> Bool? {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey,.isDirectoryKey,.isRegularFileKey,
                                          .volumeIsLocalKey,.fileResourceIdentifierKey]
        let values = try fresh.resourceValues(forKeys:keys)
        if let flag = values.isUbiquitousItem { return flag }
        // macOS commonly omits the NSURL resource key on ordinary local files.
        // Confirm the resource and its local volume before asking FileManager's
        // direct ubiquity API. Thrown reads and incomplete metadata stay unknown.
        guard values.fileResourceIdentifier != nil, values.volumeIsLocal == true,
              values.isDirectory == true || values.isRegularFile == true else { return nil }
        return FileManager.default.isUbiquitousItem(at:fresh)
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         readFlag: @escaping (URL) throws -> Bool? = CareLocality.readSystemFlag) {
        let library = home.appendingPathComponent("Library")
        let roots = ["CloudStorage","Mobile Documents"].map { library.appendingPathComponent($0) }
        syncRoots = Array(Set(roots.flatMap { root -> [String] in
            var spellings = [root.path, root.standardizedFileURL.path]
            if let actual = CareFiles.canonical(root) {
                spellings += [actual.path, actual.standardizedFileURL.path]
            }
            return spellings.map { $0.lowercased() }
        }))
        self.readFlag = readFlag
    }

    func location(_ url: URL) -> Location {
        let path = url.standardizedFileURL.path.lowercased()
        if syncRoots.contains(where:{ path == $0 || path.hasPrefix($0 + "/") }) { return .cloud }
        do {
            guard let cloud = try readFlag(URL(fileURLWithPath:url.path)) else { return .unknown }
            return cloud ? .cloud : .local
        } catch { return .unknown }
    }

    func requireLocal(_ url: URL) throws {
        switch location(url) {
        case .local: return
        case .cloud: throw CareFailure("此项目位于同步目录，请在工具库的「云盘本地副本」中管理。")
        case .unknown: throw CareFailure("未能确认此项目为本地文件，已跳过。同步文件可在「云盘本地副本」中管理。")
        }
    }
}

enum CareFiles {
    static let largeLimit: Int64 = 100_000_000
    static let oldInterval: TimeInterval = 180 * 86_400
    static let fileLimit = 30_000
    static let comparisonBudget: Int64 = 4_000_000_000
    private static let chunk = 256 * 1024

    static func canonical(_ url: URL) -> URL? {
        var buffer = [CChar](repeating:0,count:Int(PATH_MAX))
        guard realpath(url.path, &buffer) != nil else { return nil }
        return URL(fileURLWithPath:String(cString:buffer))
    }

    static func inside(_ child: URL, root: URL) -> Bool {
        child.path.hasPrefix(root.path + "/")
    }

    static func allowedRoot(_ root: URL) -> Bool {
        let homeLibrary = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").standardizedFileURL.path
        let forbidden = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private", "/dev", homeLibrary]
        guard root.path != "/", !forbidden.contains(where: { root.path == $0 || root.path.hasPrefix($0 + "/") }) else { return false }
        let components = root.pathComponents
        return !components.contains(where: { part in
            part.hasPrefix(".") || ["app","photoslibrary","photolibrary","musiclibrary","fcpbundle","bundle","framework","sparsebundle"].contains(URL(fileURLWithPath:part).pathExtension.lowercased())
        })
    }

    static let downloadsFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.standardizedFileURL

    // macOS quarantine metadata identifies the downloading application. Only keep the
    // source name; the originating website and quarantine event ID are unnecessary.
    static func downloadSource(_ path: URL) -> String? {
        var buffer = [UInt8](repeating: 0, count: 1024)
        let count = buffer.withUnsafeMutableBytes { raw in
            getxattr(path.path, "com.apple.quarantine", raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        if count > 0, let value = String(bytes: buffer.prefix(count), encoding: .utf8) {
            let parts = value.split(separator: ";", omittingEmptySubsequences: false)
            if parts.count >= 3 {
                let agents = ["Safari": "Safari", "Google Chrome": "Chrome", "com.google.Chrome": "Chrome",
                              "Slack": "Slack", "com.tinyspeck.slackmacgap": "Slack", "com.apple.Safari": "Safari"]
                if let name = agents[String(parts[2])] { return name }
            }
        }
        return ["dmg", "xip", "pkg", "mpkg"].contains(path.pathExtension.lowercased()) ? "安装包 · 来源未标记" : nil
    }

    static func scan(_ chosen: URL, now: Date = Date(), maxFiles: Int = fileLimit,
                     hashBudget: Int64 = comparisonBudget, restrictRoot: Bool = true, includeDownloads: Bool = false, measureSpace: Bool = false, locality:CareLocality = CareLocality()) throws -> CareCatalog {
        guard let root = canonical(chosen) else { throw CareFailure("文件夹位置不可用。") }
        try locality.requireLocal(root)
        guard (!restrictRoot || allowedRoot(root)), let rootStamp = CareStamp.read(root), rootStamp.isDirectory,
              (try root.resourceValues(forKeys:[.isPackageKey])).isPackage != true else {
            throw CareFailure("请选择存放个人文件的普通文件夹。")
        }
        var catalog = CareCatalog(root: root, rootStamp: rootStamp)
        var inaccessible = 0
        guard let walk = FileManager.default.enumerator(at:root, includingPropertiesForKeys:[.isPackageKey, .isSymbolicLinkKey],
                options:[.skipsHiddenFiles, .skipsPackageDescendants], errorHandler:{ _, _ in inaccessible += 1; return true }) else {
            throw CareFailure("无法读取所选文件夹。")
        }
        var bySize: [Int64: [CareFile]] = [:]
        var linkedInodes = Set<ino_t>()
        let cutoff = now.addingTimeInterval(-oldInterval)
        var visited = 0
        for case let path as URL in walk {
            try Task.checkCancellation()
            visited += 1
            if visited > maxFiles { catalog.limited = true; break }
            guard let stamp = CareStamp.read(path), stamp.device == rootStamp.device else {
                walk.skipDescendants(); inaccessible += 1; continue
            }
            switch locality.location(path) {
            case .cloud:
                catalog.cloudLocations += 1
                if stamp.isDirectory { walk.skipDescendants() }
                continue
            case .unknown:
                inaccessible += 1
                if stamp.isDirectory { walk.skipDescendants() }
                continue
            case .local: break
            }
            if stamp.isDirectory && (!stamp.isOnline || (restrictRoot && !allowedRoot(path)) ||
                    (try? path.resourceValues(forKeys:[.isPackageKey]).isPackage) == true ||
                    ["photoslibrary","photolibrary","musiclibrary","fcpbundle","sparsebundle"].contains(path.pathExtension.lowercased())) {
                walk.skipDescendants(); continue
            }
            guard stamp.isRegular, stamp.isOnline else { continue }
            var file = CareFile(url:path, stamp:stamp)
            catalog.filesChecked += 1
            if measureSpace {
                if stamp.links == 1 || linkedInodes.insert(stamp.inode).inserted {
                    let kind = FolderFileKind.classify(path, links: stamp.links)
                    catalog.breakdown[kind, default: FolderFileTotals()].record(file)
                }
                continue
            }
            if includeDownloads, let source = downloadSource(path) ?? (downloadsFolder.map { inside(path, root: $0) } == true ? "未标注来源" : nil) {
                file.downloadSource = source
                catalog.downloads.append(file)
            }
            if stamp.size >= largeLimit { catalog.large.append(file) }
            if file.modified < cutoff { catalog.old.append(file) }
            if stamp.size > 0 { bySize[stamp.size, default:[]].append(file) }
        }
        catalog.skipped = inaccessible
        catalog.downloads.sort { $0.modified > $1.modified }
        catalog.large.sort { $0.stamp.size > $1.stamp.size }
        catalog.old.sort { $0.modified < $1.modified }

        var remaining = max(0,hashBudget)
        for size in bySize.keys.sorted() {
            try Task.checkCancellation()
            guard let candidates = bySize[size], candidates.count > 1 else { continue }
            // Ignore alternate names of one inode; removing a hard link cannot reclaim the data.
            var unique = Set<ino_t>()
            let files = candidates.sorted { $0.url.path < $1.url.path }.filter { unique.insert($0.stamp.inode).inserted }
            guard files.count > 1 else { continue }
            var digestGroups = [SHA256.Digest: [CareFile]]()
            for file in files {
                guard remaining >= size else { catalog.comparisonLimited = true; break }
                remaining -= size
                do { digestGroups[try hash(file,locality:locality), default:[]].append(file) }
                catch is CancellationError { throw CancellationError() }
                catch { catalog.skipped += 1 }
            }
            for group in digestGroups.values where group.count > 1 {
                let keeper = group[0]
                var copies = [CareFile]()
                for candidate in group.dropFirst() {
                    guard size <= remaining / 2 else { catalog.comparisonLimited = true; break }
                    remaining -= size * 2
                    do { if try equalContents(keeper,candidate,locality:locality) { copies.append(candidate) } }
                    catch is CancellationError { throw CancellationError() }
                    catch { catalog.skipped += 1 }
                }
                if !copies.isEmpty { catalog.duplicates.append(CareDuplicate(keeper:keeper, copies:copies)) }
            }
        }
        catalog.duplicates.sort { $0.keeper.stamp.size == $1.keeper.stamp.size ? $0.id.path < $1.id.path : $0.keeper.stamp.size > $1.keeper.stamp.size }
        return catalog
    }

    private static func openFile(_ item: CareFile) throws -> FileHandle {
        guard item.stamp.isRegular, item.stamp.isOnline,
              item.url.path == canonical(item.url)?.path else {
            throw CareFailure("文件位置已变化。")
        }
        let descriptor = open(item.url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw CareFailure("无法读取文件。") }
        let handle = FileHandle(fileDescriptor:descriptor, closeOnDealloc:true)
        var value = stat()
        guard fstat(descriptor,&value) == 0, CareStamp(value) == item.stamp else {
            try? handle.close(); throw CareFailure("文件自扫描后已变化。")
        }
        return handle
    }

    private static func hash(_ file: CareFile,locality:CareLocality) throws -> SHA256.Digest {
        try locality.requireLocal(file.url)
        let handle = try openFile(file)
        defer { try? handle.close() }
        var digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount:chunk), !data.isEmpty else { break }
            digest.update(data:data)
        }
        guard CareStamp.read(file.url) == file.stamp else { throw CareFailure("文件已更新。") }
        return digest.finalize()
    }

    static func equalContents(_ left: CareFile, _ right: CareFile,locality:CareLocality = CareLocality()) throws -> Bool {
        try locality.requireLocal(left.url)
        try locality.requireLocal(right.url)
        let first = try openFile(left)
        defer { try? first.close() }
        let second = try openFile(right)
        defer { try? second.close() }
        while true {
            try Task.checkCancellation()
            let a = try first.read(upToCount:chunk) ?? Data()
            let b = try second.read(upToCount:chunk) ?? Data()
            if a != b { return false }
            if a.isEmpty { break }
        }
        return CareStamp.read(left.url) == left.stamp && CareStamp.read(right.url) == right.stamp
    }

    static func trash(catalog: CareCatalog, selected: [CareFile], preserve: [URL: CareFile], locality:CareLocality = CareLocality(),
                      sink: (URL) throws -> Void = { try FileManager.default.trashItem(at:$0,resultingItemURL:nil) }) -> CareTrashReport {
        let allAuthorized = Dictionary((catalog.large + catalog.old + catalog.downloads + catalog.duplicates.flatMap(\.copies)).map { ($0.url,$0.stamp) }, uniquingKeysWith:{ first,_ in first })
        let selectedURLs = Set(selected.map(\.url))
        var report = CareTrashReport()
        for file in selected {
            do {
                guard let currentRoot = CareStamp.read(catalog.root), currentRoot.sameObject(as:catalog.rootStamp),
                      allAuthorized[file.url] == file.stamp, file.stamp.isRegular, file.stamp.isOnline,
                      inside(file.url,root:catalog.root),
                      file.url.path == canonical(file.url)?.path,
                      CareStamp.read(file.url) == file.stamp else { throw CareFailure("位置或内容已变化，请重新扫描。") }
                if let keeper = preserve[file.url] {
                    guard !selectedURLs.contains(keeper.url), inside(keeper.url,root:catalog.root),
                          try equalContents(keeper,file,locality:locality) else { throw CareFailure("保留文件已变化。") }
                }
                try locality.requireLocal(file.url)
                guard CareStamp.read(file.url) == file.stamp else { throw CareFailure("文件已变化，请重新扫描。") }
                try sink(file.url)
                report.moved += 1
            } catch { report.errors.append(file.url.lastPathComponent + " · " + error.localizedDescription) }
        }
        return report
    }
}
