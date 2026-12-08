import Foundation

/// Launches a fixed local executable. Captures a bounded output tail, and
/// throttles delivery so a noisy command cannot flood the main actor.
@MainActor
final class ToolProcess {
    struct Result {
        let code: Int32
        let output: String
        let cancelled: Bool
        let truncated: Bool
    }
    private var process: Process?
    private var cancelled = false

    func run(executable: URL, arguments: [String], prefixLimit: Int? = nil, discardErrors: Bool = false,
             environment: [String: String] = [:], output: (@MainActor (String) -> Void)? = nil,
             input: FileHandle? = nil, completion: @escaping @MainActor (Result) -> Void) throws {
        guard process == nil else { throw CocoaError(.executableLoad) }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = executable
        task.arguments = arguments
        task.environment = ["LC_ALL": "C", "LANG": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                            "TMPDIR": FileManager.default.temporaryDirectory.path].merging(environment) { _, value in value }
        task.standardOutput = pipe
        task.standardError = discardErrors ? FileHandle.nullDevice : pipe as Any
        task.standardInput = input ?? FileHandle.nullDevice
        try task.run()
        process = task
        cancelled = false
        Task.detached(priority: .utility) { [weak self] in
            let reader = pipe.fileHandleForReading
            defer { try? reader.close() }
            var tail = Data()
            var lastUpdate: TimeInterval = 0
            var truncated = false
            do {
                while let data = try reader.read(upToCount: 16_384), !data.isEmpty {
                    if let prefixLimit, data.count > prefixLimit - tail.count {
                        tail.append(data.prefix(prefixLimit - tail.count))
                        truncated = true
                        if task.isRunning { task.terminate() }
                        // Closing the reader also unblocks an over-producing writer.
                        try? reader.close()
                        break
                    }
                    tail.append(data)
                    if prefixLimit == nil && tail.count > 65_536 {
                        tail.removeFirst(tail.count - 65_536)
                        truncated = true
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    if let output, now - lastUpdate >= 0.25 {
                        lastUpdate = now
                        await output(String(decoding: tail, as: UTF8.self))
                    }
                }
            } catch {
                if task.isRunning { task.terminate() }
                tail.append(Data(("\n" + error.localizedDescription).utf8))
            }
            task.waitUntilExit()
            await self?.finish(code: task.terminationStatus, text: String(decoding: tail, as: UTF8.self),
                               truncated: truncated, completion: completion)
        }
    }

    private func finish(code: Int32, text: String, truncated: Bool, completion: @MainActor (Result) -> Void) {
        process = nil
        completion(Result(code: code, output: text, cancelled: cancelled, truncated: truncated))
    }

    func cancel() {
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }

    deinit { if let process, process.isRunning { process.terminate() } }
}
