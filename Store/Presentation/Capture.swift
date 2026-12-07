// Appended to the Store app source in an isolated build by render.py.
// No credential, web session, provider monitor or live folder is opened.
import Darwin

private extension FolderSession {
    func showSampleFolder() {
        let root = URL(fileURLWithPath:"/Volumes/Studio/创作空间")
        var samples = CareCatalog(root:root,rootStamp:CareStamp(stat()))
        let files:[(String,Int64)] = [
            ("影片/春日短片 · 母版.mov",2_340_000_000),
            ("素材/现场录音.wav",864_000_000),
            ("归档/设计工程.zip",612_000_000),
            ("素材/产品影像素材.mov",486_000_000),
            ("归档/画册排版.psb",338_000_000),
            ("影片/片尾动画.mov",215_000_000)
        ]
        samples.large = files.map { name,size in
            var metadata = stat()
            metadata.st_size = size
            return CareFile(url:root.appending(path:name),stamp:CareStamp(metadata))
        }
        samples.old = [samples.large[2], samples.large[4]]
        let keeper = samples.large[1]
        let copy = CareFile(url: root.appending(path: "备份/现场录音.wav"), stamp: keeper.stamp)
        samples.duplicates = [CareDuplicate(keeper: keeper, copies: [copy])]
        samples.filesChecked = 42
        self.catalog = samples
    }
}

@main private struct PresentationCapture {
    @MainActor static func main() throws {
        let section = Int(CommandLine.arguments[1])!
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let verify = CommandLine.arguments.contains("--verify-review")
        if verify {
            app.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        }
        app.appearance = NSAppearance(named:.darkAqua)
        let time = Date(timeIntervalSince1970:1_787_661_600)
        var work = AccountProfile(name:"研究工作室",provider:.deepseek,source:.deepseek,plan:"项目 API 账户")
        work.snapshot = .init(updated:time,metrics:[
            .init(title:"可用余额",value:248,unit:"CNY",kind:.balance),
            .init(title:"充值余额",value:220,unit:"CNY",kind:.paid),
            .init(title:"赠送余额",value:28,unit:"CNY",kind:.granted)
        ],notes:[])
        var personal = AccountProfile(name:"个人订阅",provider:.claude,source:.manual,plan:"个人工作区")
        personal.manualPercent = 36
        personal.manualObserved = time
        var design = AccountProfile(name:"设计工具",provider:.openrouter,source:.routerKey)
        design.snapshot = .init(updated:time,metrics:[
            .init(title:"剩余额度",value:19,unit:"USD",kind:.balance),
            .init(title:"累计用量",value:6,unit:"USD",kind:.spent)
        ],notes:[])
        let state = AccountBookState(profiles:[work,personal,design],activeID:work.id)
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain([AccountBook.storageKey:try JSONEncoder().encode(state)],forName:UserDefaults.argumentDomain)
        let session = FolderSession()
        session.showSampleFolder()

        // render.py inserts the TabView from the shipping Store target here.
        let content = CAPTURE_STORE_TABS
        let size = NSSize(width:960,height:600)
        let window = NSWindow(contentRect:.init(origin:.zero,size:size),styleMask:[.borderless],backing:.buffered,defer:false)
        window.appearance = app.appearance
        window.backgroundColor = .windowBackgroundColor
        let host = NSHostingView(rootView:content)
        window.contentView = host
        window.setContentSize(size)
        window.setFrameTopLeftPoint(NSPoint(x:-3000,y:1500))
        window.orderBack(nil)
        RunLoop.main.run(until:Date().addingTimeInterval(0.65))
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        if verify {
            func element(_ identifier: String) -> AnyObject? {
                var pending: [AnyObject] = [window]
                var visited = Set<ObjectIdentifier>()
                while let item = pending.popLast() {
                    guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
                    if item.accessibilityIdentifier?() == identifier { return item }
                    if let children = item.accessibilityChildren?() as? [NSObject] { pending.append(contentsOf: children) }
                }
                return nil
            }
            guard element("store.duplicateReview") == nil,
                  element("store.results.重复文件")?.accessibilityPerformPress?() == true else {
                throw CocoaError(.coderInvalidValue)
            }
            let deadline = Date().addingTimeInterval(3)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                if element("store.duplicateReview") != nil { print("PASS: opened the duplicate group review from its count"); return }
            } while Date() < deadline
            throw CocoaError(.coderValueNotFound)
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1440,pixelsHigh:900,bitsPerSample:8,samplesPerPixel:4,
                hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else { throw CocoaError(.coderInvalidValue) }
        rep.size = size
        host.cacheDisplay(in:host.bounds,to:rep)
        guard let raster = rep.cgImage, let space = CGColorSpace(name:CGColorSpace.sRGB),
              let rgb = CGContext(data:nil,width:1440,height:900,bitsPerComponent:8,bytesPerRow:1440*4,
                                  space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.coderInvalidValue) }
        let rect = CGRect(x:0,y:0,width:1440,height:900)
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            rgb.setFillColor(NSColor.windowBackgroundColor.usingColorSpace(.sRGB)!.cgColor)
            rgb.fill(rect)
        }
        rgb.draw(raster,in:rect)
        guard let flattened = rgb.makeImage(), let png = NSBitmapImageRep(cgImage:flattened).representation(using:.png,properties:[:]) else { throw CocoaError(.coderInvalidValue) }
        FileHandle.standardOutput.write(png)
    }
}
