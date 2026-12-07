import Foundation

@main struct CareSmoke {
    static func require(_ ok: Bool, _ message: String) throws {
        if !ok { throw CareFailure(message) }
    }
    static func main() throws {
        let fm = FileManager.default
        let scratch = CareFiles.canonical(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))!
        let root = scratch.appendingPathComponent("Cases")
        let sink = scratch.appendingPathComponent("Recovered items")
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        try fm.createDirectory(at:sink,withIntermediateDirectories:true)
        func write(_ string: String, _ url: URL) throws { try Data(string.utf8).write(to:url) }
        let keeper = root.appendingPathComponent("A.md")
        let duplicate = root.appendingPathComponent("B.md")
        let different = root.appendingPathComponent("C.md")
        try write("abcdef",keeper); try write("abcdef",duplicate); try write("fedcba",different)
        try fm.linkItem(at:keeper,to:root.appendingPathComponent("AA-hardlink.md"))
        try fm.createSymbolicLink(at:root.appendingPathComponent("external-link"),withDestinationURL:scratch)
        let package = root.appendingPathComponent("Photos.photoslibrary")
        try fm.createDirectory(at:package,withIntermediateDirectories:true)
        try write("abcdef",package.appendingPathComponent("secret"))
        let large = root.appendingPathComponent("sparse.bin")
        fm.createFile(atPath:large.path,contents:Data())
        let handle = try FileHandle(forWritingTo:large)
        try handle.truncate(atOffset:UInt64(CareFiles.largeLimit))
        try handle.close()
        try fm.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -200*86400)],ofItemAtPath:large.path)
        func catalog(_ max: Int = 30_000,_ budget: Int64 = CareFiles.comparisonBudget) throws -> CareCatalog {
            try CareFiles.scan(root,maxFiles:max,hashBudget:budget,restrictRoot:false)
        }
        let report = try catalog()
        try require(report.large.map(\.url) == [large] && report.old.map(\.url) == [large],"Large and old classification")
        try require(report.duplicates.count == 1 && report.duplicates[0].copies.map(\.url) == [duplicate],"Duplicate, hardlink, package and cross-link isolation")
        try require(try catalog(1).limited,"Traversal budget")
        try require(try catalog(30_000,1).comparisonLimited,"Read budget")
        try require(!CareFiles.allowedRoot(URL(fileURLWithPath:"/System/Library")) && !CareFiles.allowedRoot(URL(fileURLWithPath:"/Applications/PureMac.app/Contents")),"System and bundle paths")
        let space = try CareFiles.scan(root, restrictRoot: false, measureSpace: true)
        try require(space.breakdown[.shared]?.count == 1 && space.breakdown[.shared]?.bytes == CareStamp.read(keeper)?.allocated, "Hard-linked entries count once in the space chart")
        try require(space.breakdown.values.flatMap(\.largest).contains(where: { $0.url == large && $0.stamp.allocated < $0.stamp.size }) && space.large.isEmpty, "Sparse file measured without content comparison")
        let group = report.duplicates[0]
        try write("xxxxxx",keeper)
        var touched = false
        let stale = CareFiles.trash(catalog:report,selected:group.copies,preserve:[duplicate:group.keeper],sink:{_ in touched=true})
        try require(!touched && stale.moved == 0 && stale.errors.count == 1,"Modified keeper must block removal")
        try write("abcdef",keeper)
        let freshReport = try catalog()
        let fresh = freshReport.duplicates[0]
        let moved = CareFiles.trash(catalog:freshReport,selected:fresh.copies,preserve:[duplicate:fresh.keeper],sink:{url in
            try fm.moveItem(at:url,to:sink.appendingPathComponent(url.lastPathComponent))
        })
        try require(moved.moved == 1 && moved.errors.isEmpty && fm.fileExists(atPath:keeper.path),"Explicitly selected item restores to private sink")
        let downloadDir = scratch.appendingPathComponent("downloads")
        try fm.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        let image = downloadDir.appendingPathComponent("example.dmg")
        try write("disk image fixture", image)
        let pdf = downloadDir.appendingPathComponent("guide.pdf")
        try write("a downloaded fixture", pdf)
        let stamp = Array("0081;0;Safari;test".utf8)
        try require(stamp.withUnsafeBytes { setxattr(pdf.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) } == 0, "tag fixture")
        let tagged = try CareFiles.scan(downloadDir, restrictRoot: false, includeDownloads: true)
        try require(Set(tagged.downloads.compactMap(\.downloadSource)) == ["Safari", "安装包 · 来源未标记"], "download source and installers")
        let apps = scratch.appendingPathComponent("Installed")
        let app = apps.appendingPathComponent("Moon.app")
        let contents = app.appendingPathComponent("Contents")
        try fm.createDirectory(at:contents,withIntermediateDirectories:true)
        let id = "org.example.moon"
        try PropertyListSerialization.data(fromPropertyList:["CFBundleName":"Moon","CFBundleIdentifier":id,"CFBundleShortVersionString":"2.5",
            "NSCameraUsageDescription":"Moon previews the camera.", "NSPhotoLibraryAddUsageDescription":"Save an exported image.",
            "NSPhotoLibraryUsageDescription":"  ", "NSContactsUsageDescription":42, "NotAUsageDescription":"ignored"],format:.xml,options:0).write(to:contents.appendingPathComponent("Info.plist"))
        let ownedCache = scratch.appendingPathComponent("Library/Caches/" + id)
        try fm.createDirectory(at:ownedCache,withIntermediateDirectories:true)
        try fm.createDirectory(at:scratch.appendingPathComponent("Library/Caches/" + id + ".extra"),withIntermediateDirectories:true)
        let list = CareApps.inventory(roots:[apps])
        try require(list.count == 1 && list[0].name == "Moon" && list[0].version == "2.5","App inventory")
        try require(list[0].usageDescriptions.count == 2, "Ignore empty, non-text and unrelated Info.plist fields")
        let categories = AppPrivacyCategory.all
        try require(Set(categories.map(\.id)).count == 15 && categories.allSatisfy { $0.settingsURL.scheme == "x-apple.systempreferences" }, "System privacy routes")
        let declaredCategories = categories.filter { !$0.declarations(for: list[0]).isEmpty }
        try require(Set(declaredCategories.map(\.id)) == ["Camera", "Photos"], "Read only declared application purposes")
        try require(declaredCategories.first { $0.id == "Photos" }?.declarations(for: list[0]).first?.0 == "NSPhotoLibraryAddUsageDescription",
                    "Preserve add-only vs read purposes")
        try require(categories.first { $0.id == "AllFiles" }?.declarations(for: list[0]).isEmpty == true, "Do not infer authorization")
        let detail = CareApps.details(list[0],home:scratch)
        try require(detail.bytes > 0 && detail.matches.map(\.path) == [ownedCache.path],"Installed size and exact bundle-ID matches")
        do {
            try CareApps.trash(list[0],runningIDs:[id],allowed:[apps],sink:{_ in touched=true})
            throw CareFailure("Running app removed")
        } catch let error as CareFailure { try require(error.errorDescription != "Running app removed" && !touched,"Running app protection") }
        let visible = DownloadOrder.name.filter(tagged.downloads, query: "guide", source: "Safari", ascending: true, ignored: [], showIgnored: false)
        try require(visible.map(\.url) == [pdf], "Download search scoped to source")
        try require(DownloadOrder.size.filter(tagged.downloads, query: "", source: "", ascending: false, ignored: [pdf.path], showIgnored: true).map(\.url) == [pdf], "Ignored downloads stay separate")
        var oldApp = list[0]; oldApp.lastUsed = nil
        try require(!oldApp.unused(), "Missing last-use date is unknown")
        oldApp.lastUsed = Date(timeIntervalSinceNow: -365 * 86400)
        try require(oldApp.unused(), "Recognized old last-use date")

        let testID = "org.luma-fixture.pref-" + UUID().uuidString
        let sample = apps.appendingPathComponent("Prefs.app/Contents")
        try fm.createDirectory(at: sample, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": testID, "CFBundleName": "TestPrefs", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: sample.appendingPathComponent("Info.plist"))
        let sampleApp = CareApps.inventory(roots: [apps]).first { $0.bundleID == testID }!
        let idref = testID as CFString
        func writePref(_ key: String, _ value: String?) {
            CFPreferencesSetValue(key as CFString, value as CFString?, idref, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            precondition(CFPreferencesSynchronize(idref, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        }
        defer { writePref("fixture", nil); writePref("new", nil) }
        writePref("fixture", "previous")
        let recovery = scratch.appendingPathComponent("Recovery")
        let store = AppPreferenceReset(directory: recovery, allowed: [apps], running: { _ in false })
        try store.reset(sampleApp)
        try require(store.hasBackup(sampleApp) && CFPreferencesCopyValue("fixture" as CFString, idref, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) == nil, "Reset persisted operating-system preferences")
        writePref("fixture", "edited")
        do { try store.restore(sampleApp); throw CareFailure("Unexpected overwrite") }
        catch let error as CareFailure { try require(error.errorDescription?.contains("同名") == true, "Protect externally edited preference") }
        writePref("fixture", nil); writePref("new", "keep")
        try store.restore(sampleApp)
        try require(!store.hasBackup(sampleApp) && (CFPreferencesCopyValue("fixture" as CFString, idref, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String) == "previous" && (CFPreferencesCopyValue("new" as CFString, idref, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String) == "keep", "Restore prior preferences and keep unrelated new keys")
        print("PASS categorized allocated space, download filters, unused apps and reversible CFPreferences reset")
        try CareApps.trash(list[0],runningIDs:[],allowed:[apps],sink:{try fm.moveItem(at:$0,to:sink.appendingPathComponent("Moon.app"))})
        try require(fm.fileExists(atPath:ownedCache.path) && fm.fileExists(atPath:sink.appendingPathComponent("Moon.app").path),"App trash preserves associated data")
        let cloudHome = scratch.appendingPathComponent("CloudHome")
        let drive = cloudHome.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        let thirdParty = cloudHome.appendingPathComponent("Library/CloudStorage/WorkDrive")
        try fm.createDirectory(at:drive,withIntermediateDirectories:true)
        try fm.createDirectory(at:thirdParty,withIntermediateDirectories:true)
        let cloudFile = drive.appendingPathComponent("Demo.txt")
        try write("original cloud file",cloudFile)
        let thirdFile = thirdParty.appendingPathComponent("Example.txt")
        try write("third party file",thirdFile)
        // Third-party providers may return false for Apple's ubiquitous flag.
        let localOnly = CareLocality(home:cloudHome,readFlag:{ _ in false })
        let ordinary = cloudHome.appendingPathComponent("Local.txt")
        try write("local",ordinary)
        try fm.setAttributes([.modificationDate:Date(timeIntervalSinceNow:-200*86400)],ofItemAtPath:ordinary.path)
        let mixed = try CareFiles.scan(cloudHome,restrictRoot:false,locality:localOnly)
        try require(mixed.filesChecked == 1 && mixed.old.map(\.url) == [ordinary] && mixed.cloudLocations == 2,
                    "Skip both sync roots even when the provider flag reports false")
        var calls = 0
        for path in [thirdFile,cloudFile] {
            let forged = CareFile(url:path,stamp:CareStamp.read(path)!)
            var staleCatalog = mixed
            staleCatalog.old.append(forged)
            let refuse = CareFiles.trash(catalog:staleCatalog,selected:[forged],preserve:[:],locality:localOnly,sink:{ _ in calls += 1 })
            try require(refuse.moved == 0 && refuse.errors.first?.contains("云盘本地副本") == true && calls == 0,
                        "Previously catalogued provider path never reaches trash sink")
            do {
                _ = try CareFiles.scan(path.deletingLastPathComponent(),restrictRoot:false,locality:localOnly)
                throw CareFailure("Accepted a provider directory")
            } catch let error as CareFailure {
                try require(error.errorDescription?.contains("云盘本地副本") == true,"Root directs to cloud tools")
            }
        }
        for metadataFails in [true,false] {
            let unavailable = CareLocality(home:cloudHome,readFlag:{ url in
                if url.path == ordinary.path {
                    if metadataFails { throw CocoaError(.fileReadNoPermission) }
                    return nil
                }
                return false
            })
            let skipped = try CareFiles.scan(cloudHome,restrictRoot:false,locality:unavailable)
            try require(skipped.filesChecked == 0 && skipped.skipped > 0 && skipped.old.isEmpty,"Unreadable/unknown metadata skipped during discovery")
            let refuse = CareFiles.trash(catalog:mixed,selected:mixed.old,preserve:[:],locality:unavailable,sink:{ _ in calls += 1 })
            try require(refuse.moved == 0 && refuse.errors.count == 1 && calls == 0,"Unreadable/unknown metadata blocks final move")
        }
        let remoteAfterScan = CareLocality(home:cloudHome,readFlag:{ _ in true })
        let changed = CareFiles.trash(catalog:mixed,selected:mixed.old,preserve:[:],locality:remoteAfterScan,sink:{ _ in calls += 1 })
        try require(changed.moved == 0 && changed.errors.count == 1 && calls == 0,"Read fresh locality again before trashing")
        print("PASS: known File Provider and iCloud roots, failed/absent metadata and changed cloud flags excluded from local removal")
        let roots = CareCloudFiles.roots(home:cloudHome)
        try require(roots.count == 2,"Sync provider discovery")
        let iCloud = roots.first{$0.iCloud}!
        let third = roots.first{!$0.iCloud}!
        let safe = CareCloudStatus(ubiquitous:true,download:.current,uploaded:true,downloading:false,uploading:false,conflicts:false)
        let cloudList = try CareCloudFiles.list(provider:iCloud,directory:drive,read:{ _ in safe })
        try require(cloudList.items.count == 1 && cloudList.items[0].allocated > 0,"Cloud metadata listing")
        let thirdList = try CareCloudFiles.list(provider:third,directory:thirdParty,read:{ _ in fatalError("No iCloud lookup for third party") })
        var requests = [URL]()
        let success = CareCloudFiles.evict(listing:cloudList,selected:[cloudFile],read:{ _ in safe },sink:{requests.append($0)})
        try require(success.moved == 1 && requests == [cloudFile],"Cloud eviction routed to injected API")
        for state in [CareCloudStatus(ubiquitous:true,download:.current,uploaded:false,downloading:false,uploading:true,conflicts:false),
                      CareCloudStatus(ubiquitous:true,download:.current,uploaded:true,downloading:false,uploading:false,conflicts:true),
                      CareCloudStatus(ubiquitous:true,download:.remote,uploaded:true,downloading:false,uploading:false,conflicts:false),
                      CareCloudStatus()] {
            let rejected = CareCloudFiles.evict(listing:cloudList,selected:[cloudFile],read:{ _ in state },sink:{requests.append($0)})
            try require(rejected.moved == 0 && rejected.errors.count == 1 && requests.count == 1,"Conflicting, pending, missing-state or evicted file rejected")
        }
        let thirdRejected = CareCloudFiles.evict(listing:thirdList,selected:[thirdFile],read:{ _ in safe },sink:{requests.append($0)})
        try require(thirdRejected.moved == 0 && requests.count == 1,"Third-party storage remains browse-only")
        try write("edited cloud file",cloudFile)
        let editRejected = CareCloudFiles.evict(listing:cloudList,selected:[cloudFile],read:{ _ in safe },sink:{requests.append($0)})
        try require(editRejected.moved == 0 && requests.count == 1,"Modified cloud file rejected")
        print("PASS: iCloud metadata, explicit eviction via mock, upload/conflict/identity checks and third-party boundaries")
        print("PASS: duplicate content, hard links, package boundaries, budgets, stale evidence, private trash sink, large/old files, app metadata and reversible uninstall")
    }
}
