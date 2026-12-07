import Foundation

@main
struct VendorUpdateSmoke {
    static func main() throws {
        func item(_ version: String, tags: String = "", attrs: String = "") -> String {
            "<item>\(tags)<enclosure url=\"https://assets.example.invalid/build.zip\" sparkle:version=\"\(version)\" \(attrs)/></item>"
        }
        func doc(_ items: String) -> String {
            "<rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\"><channel>\(items)</channel></rss>"
        }
        func check(_ xml:String) throws -> VendorRelease? {
            try VendorAppcast.newest(in: Data(xml.utf8),installed:"2.9.0",os:"14.3",architecture:"arm64")
        }
        let input = item("2.9") + item("2.10") + item("200",tags:"<sparkle:minimumSystemVersion>15</sparkle:minimumSystemVersion>") +
                    item("900", attrs:"sparkle:os=\"windows\"") + item("201",tags:"<sparkle:minimumUpdateVersion>3</sparkle:minimumUpdateVersion>") +
                    item("99",tags:"<sparkle:channel>beta</sparkle:channel>") + item("100",tags:"<sparkle:maximumSystemVersion>13</sparkle:maximumSystemVersion>") +
                    item("101",tags:"<sparkle:hardwareRequirements>x86_64</sparkle:hardwareRequirements>") + item("102",attrs:"sparkle:deltaFrom=\"1\"") + item("103rc")
        let winner = try check(doc(input))
        precondition(winner?.build == "2.10")
        let first = try check(doc(item("2.9.0")))
        precondition(first == nil)
        let modern = "<item><sparkle:version>3.0</sparkle:version><sparkle:shortVersionString>5</sparkle:shortVersionString><enclosure url=\"https://example.invalid/archive\"/></item>"
        let current = try check(doc(modern))
        precondition(current?.title == "5")
        for xml in ["<!DOCTYPE rss [<!ENTITY x SYSTEM 'file:///etc/passwd'>]>" + doc(item("5")), "<broken>", "<rss/>"] {
            do { _ = try check(xml); fatalError("unsafe or invalid input accepted") } catch { }
        }
        let official = VendorApp.feeds["company.thebrowser.dia"]!
        func app(_ url: String, id: String = "company.thebrowser.dia") -> VendorApp {
            VendorApp(location:URL(fileURLWithPath:"/fixture/Dia.app"),identifier:id,title:"Dia",build:"1",displayVersion:"1",declaredFeed:url)
        }
        precondition(app(official).allowedFeed?.absoluteString == official)
        for url in ["http://localhost/", "file:///tmp/feed", official + "?alt", official + "/../private", "https://127.0.0.1/"] {
            precondition(app(url).allowedFeed == nil)
        }
        precondition(app(official,id:"unknown.id").allowedFeed == nil)
        let staging = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let contents = staging.appendingPathComponent("Example.app/Contents")
        try FileManager.default.createDirectory(at:contents,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:staging) }
        let plist = ["SUFeedURL":"https://unregistered.example.invalid/feed","CFBundleIdentifier":"demo.example","CFBundleVersion":"7"]
        let info = try PropertyListSerialization.data(fromPropertyList:plist,format:.binary,options:0)
        try info.write(to:contents.appendingPathComponent("Info.plist"))
        precondition(app("https://vendor.example/appcast.xml").reviewableFeed != nil)
        for feed in ["https://localhost/feed","https://127.0.0.1/f","https://a:b@vendor.example/feed","https://vendor.example/f?secret=1","http://vendor.example"] {
            precondition(app(feed).reviewableFeed == nil)
        }
        let discovery = VendorApp.installed(in:[staging])
        precondition(discovery.count == 1 && discovery[0].build == "7" && discovery[0].allowedFeed == nil)
        print("PASS: registered HTTPS URLs, local fallback, XML safety, version ordering, OS/platform/channel/architecture and full-update selection")
    }
}
