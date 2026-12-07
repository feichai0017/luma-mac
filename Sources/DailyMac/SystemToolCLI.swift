import Foundation
import Darwin

enum SystemToolCLI {
    static var location: URL? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/puremac")
        return FileManager.default.isExecutableFile(atPath:tool.path) ? tool : nil
    }
    static func run(_ arguments: [String]) -> Int32? {
        guard arguments.first == "toolbox" else { return nil }
        guard let url = location else {
            FileHandle.standardError.write(Data("Use the packaged Luma.app to run the bundled PureMac CLI.\n".utf8)); return 1
        }
        let argv = ([url.path] + arguments.dropFirst()).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        execv(url.path, argv)
        perror("puremac"); return 1
    }
}
