import Foundation
import Darwin

struct CareCloudRoot: Identifiable, Sendable {
    let url: URL
    let name: String
    let iCloud: Bool
    let stamp: CareStamp
    var id: URL { url }
}

enum CareCloudDownload: Sendable { case current, downloaded, remote, unknown }

struct CareCloudStatus: Sendable {
    var ubiquitous: Bool?
    var download: CareCloudDownload = .unknown
    var uploaded: Bool?
    var downloading: Bool?
    var uploading: Bool?
    var conflicts: Bool?
    var hasError = false

    var permitsEviction: Bool {
        ubiquitous == true && download == .current && uploaded == true && downloading == false &&
        uploading == false && conflicts == false && !hasError
    }

    var label: String {
        if hasError { return "同步出错" }
        if conflicts == true { return "存在冲突" }
        if uploading == true { return "正在上传" }
        if downloading == true { return "正在下载" }
        if download == .remote { return "仅云端" }
        let local: String
        switch download {
        case .current: local = "本地最新"
        case .downloaded: local = "已下载"
        default: local = "本地状态未知"
        }
        return local + " · " + (uploaded.map{$0 ? "已上传":"尚未确认上传"} ?? "上传状态未知")
    }
}

struct CareCloudItem: Identifiable, Sendable {
    let file: CareFile
    let allocated: Int64
    let status: CareCloudStatus
    var id: URL { file.url }
}

struct CareCloudListing: Sendable {
    let provider: CareCloudRoot
    let directory: URL
    let stamp: CareStamp
    let items: [CareCloudItem]
    let limited: Bool
    let skipped: Int
}

enum CareCloudFiles {
    static func roots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [CareCloudRoot] {
        let library = home.appendingPathComponent("Library")
        var list = [CareCloudRoot]()
        let drive = library.appendingPathComponent("Mobile Documents/com~apple~CloudDocs")
        func append(_ url: URL,_ name: String,_ iCloud: Bool) {
            guard let canonical = CareFiles.canonical(url), canonical.path == url.path,
                  let stamp = CareStamp.read(url),stamp.isDirectory else { return }
            list.append(CareCloudRoot(url:canonical,name:name,iCloud:iCloud,stamp:stamp))
        }
        append(drive,"iCloud Drive",true)
        let storage = library.appendingPathComponent("CloudStorage")
        if let folders = try? FileManager.default.contentsOfDirectory(at:storage,includingPropertiesForKeys:[],options:.skipsHiddenFiles) {
            for folder in folders.sorted(by:{$0.path < $1.path}) { append(folder,folder.lastPathComponent,false) }
        }
        return list
    }

    static func status(_ url: URL) throws -> CareCloudStatus {
        // A fresh URL avoids reusing prefetched metadata from the initial list.
        let values = try URL(fileURLWithPath:url.path).resourceValues(forKeys:[
            .isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey,.ubiquitousItemIsUploadedKey,
            .ubiquitousItemIsDownloadingKey,.ubiquitousItemIsUploadingKey,.ubiquitousItemHasUnresolvedConflictsKey,
            .ubiquitousItemUploadingErrorKey,.ubiquitousItemDownloadingErrorKey
        ])
        let state: CareCloudDownload
        switch values.ubiquitousItemDownloadingStatus {
        case .current: state = .current
        case .downloaded: state = .downloaded
        case .notDownloaded: state = .remote
        default: state = .unknown
        }
        return CareCloudStatus(ubiquitous:values.isUbiquitousItem,download:state,uploaded:values.ubiquitousItemIsUploaded,
                downloading:values.ubiquitousItemIsDownloading,uploading:values.ubiquitousItemIsUploading,
                conflicts:values.ubiquitousItemHasUnresolvedConflicts,
                hasError:values.ubiquitousItemUploadingError != nil || values.ubiquitousItemDownloadingError != nil)
    }

    static func list(provider:CareCloudRoot, directory:URL, limit:Int = 2500,
                     read:(URL)throws ->CareCloudStatus = status) throws -> CareCloudListing {
        guard let folder = CareFiles.canonical(directory), folder.path == directory.path,
              folder == provider.url || CareFiles.inside(folder,root:provider.url),
              let currentProvider = CareStamp.read(provider.url), currentProvider.sameObject(as:provider.stamp),
              let root = CareStamp.read(folder),root.isDirectory,root.device == provider.stamp.device else {
            throw CareFailure("请选择此同步服务内的普通文件夹。")
        }
        var ancestor = folder
        while ancestor.path != provider.url.path {
            let package = try ancestor.resourceValues(forKeys:[.isPackageKey]).isPackage
            guard package != true, !["photoslibrary","photolibrary","musiclibrary","fcpbundle","sparsebundle"].contains(ancestor.pathExtension.lowercased()) else {
                throw CareFailure("请选择普通文件夹，文件包由对应应用管理。")
            }
            ancestor = ancestor.deletingLastPathComponent()
        }
        var skipped = 0
        var visited = 0
        var items = [CareCloudItem]()
        guard let enumerator = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[.isPackageKey],
                options:[.skipsHiddenFiles,.skipsPackageDescendants],errorHandler:{_,_ in skipped += 1;return true}) else {
            throw CareFailure("无法读取同步文件夹。")
        }
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            visited += 1
            if visited > limit { break }
            var stat = stat()
            guard lstat(url.path,&stat) == 0, stat.st_dev == root.device else { enumerator.skipDescendants(); skipped += 1; continue }
            let stamp = CareStamp(stat)
            if stamp.isDirectory && !stamp.isOnline { enumerator.skipDescendants(); skipped += 1; continue }
            guard stamp.isRegular else { continue }
            let state: CareCloudStatus
            if provider.iCloud {
                do { state = try read(url) }
                catch { state = CareCloudStatus(); skipped += 1 }
            } else {
                state = CareCloudStatus(download:stamp.isOnline ? .unknown : .remote)
            }
            items.append(CareCloudItem(file:CareFile(url:url,stamp:stamp),allocated:stat.st_blocks*512,status:state))
        }
        return CareCloudListing(provider:provider,directory:folder,stamp:root,
            items:items.sorted { $0.allocated == $1.allocated ? $0.id.path < $1.id.path : $0.allocated > $1.allocated },
            limited:visited > limit,skipped:skipped)
    }

    static func evict(listing: CareCloudListing, selected: Set<URL>,
                      read: (URL)throws ->CareCloudStatus = status,
                      sink:(URL)throws ->Void = { try FileManager.default.evictUbiquitousItem(at:$0) }) -> CareTrashReport {
        var result = CareTrashReport()
        let known = Dictionary(uniqueKeysWithValues:listing.items.map{ ($0.id,$0) })
        for url in selected {
            do {
                guard listing.provider.iCloud, let item = known[url], item.status.permitsEviction,
                      CareFiles.canonical(listing.provider.url)?.path == listing.provider.url.path,
                      CareFiles.canonical(listing.directory)?.path == listing.directory.path,
                      CareFiles.canonical(url)?.path == url.path, CareFiles.inside(url,root:listing.directory),
                      CareStamp.read(listing.provider.url)?.sameObject(as:listing.provider.stamp) == true,
                      CareStamp.read(listing.directory)?.sameObject(as:listing.stamp) == true,
                      item.file.stamp.isOnline, item.file.stamp.isRegular,
                      CareStamp.read(url) == item.file.stamp, try read(url).permitsEviction,
                      CareStamp.read(url) == item.file.stamp else { throw CareFailure("文件或同步状态已变化，未执行。") }
                try sink(url)
                result.moved += 1
            } catch { result.errors.append(url.lastPathComponent + " · " + error.localizedDescription) }
        }
        return result
    }
}
