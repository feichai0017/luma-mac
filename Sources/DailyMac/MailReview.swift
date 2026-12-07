import AppKit
import Foundation

struct MailAccount: Codable, Identifiable, Hashable { let id: String; let name: String }
struct MailFolder: Codable, Identifiable, Hashable {
    let parts: [String]
    var id: [String] { parts }
    var title: String { parts.joined(separator: " › ") }
    var isTrash: Bool {
        guard let last = parts.last else { return false }
        return ["trash", "bin", "deleted messages", "deleted items", "wastebasket", "废纸篓", "废件箱", "已删除邮件", "已删除", "回收站", "垃圾桶", "papierkorb", "corbeille", "papelera", "ごみ箱"].contains(last.lowercased())
    }
}

struct MailReviewMessage: Codable, Identifiable, Hashable {
    let id: Int
    let mailID: String
    let subject: String
    let sender: String
    let unsubscribe: String
    var webLink: URL? {
        // RFC 2369 alternates are enclosed in angle brackets. Pass only intact
        // HTTPS URLs without userinfo to the browser after the user agrees.
        for piece in unsubscribe.prefix(8192).split(separator: "<", omittingEmptySubsequences: false).dropFirst() {
            guard let end = piece.firstIndex(of: ">") else { continue }
            let raw = String(piece[..<end])
            guard !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
                  !raw.contains("\\"), let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
                  let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
                  let url = parts.url else { continue }
            return url
        }
        return nil
    }
}

struct MailReviewResult: Codable {
    var accounts: [MailAccount]?
    var folders: [MailFolder]?
    var messages: [MailReviewMessage]?
    var inspected: Int?
    var unreadable: Int?
    var moved: [Int]?
    var failed: [Int]?
    var error: String?
}

private struct MailOperation: Encodable {
    let command: String
    var account = ""
    var source: [String] = []
    var destination: [String] = []
    var targets: [MailTarget] = []
}
private struct MailTarget: Encodable { let id: Int; let mailID: String }

enum MailReviewBridge {
    static func accounts() async throws -> [MailAccount] {
        try await perform(MailOperation(command: "accounts")).accounts ?? []
    }

    static func folders(account: MailAccount) async throws -> [MailFolder] {
        try await perform(MailOperation(command: "folders", account: account.id)).folders ?? []
    }

    static func scan(account: MailAccount, folder: MailFolder) async throws -> MailReviewResult {
        try await perform(MailOperation(command: "scan", account: account.id, source: folder.parts))
    }

    static func move(account: MailAccount, source: MailFolder, trash: MailFolder, selected: [MailReviewMessage]) async throws -> MailReviewResult {
        guard trash.isTrash, trash != source, !selected.isEmpty, selected.count <= 80,
              selected.allSatisfy({ !$0.mailID.isEmpty }) else { throw MailError.invalid }
        let targets = selected.map { MailTarget(id: $0.id, mailID: $0.mailID) }
        return try await perform(MailOperation(command: "move", account: account.id, source: source.parts, destination: trash.parts, targets: targets))
    }

    private static func perform(_ op: MailOperation) async throws -> MailReviewResult {
        try await Task.detached(priority: .userInitiated) {
            let request = try JSONEncoder().encode(op)
            let proc = Process(), input = Pipe(), output = Pipe()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-l", "JavaScript", "-e", script]
            proc.standardInput = input
            proc.standardOutput = output
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            let deadline = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: deadline)
            defer { deadline.cancel() }
            try input.fileHandleForWriting.write(contentsOf: request)
            try input.fileHandleForWriting.close()
            let result = try output.fileHandleForReading.readToEnd() ?? Data()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, let payload = try? JSONDecoder().decode(MailReviewResult.self, from: result) else { throw MailError.connection }
            if let error = payload.error { throw error == "permission" ? MailError.permission : MailError.connection }
            return payload
        }.value
    }

    // Data crosses the process boundary as JSON on stdin. No account, folder,
    // message identifier or header is ever interpolated into this program.
    static let script = #"""
    ObjC.import("Foundation")
    function run() {
      try {
        const input = $.NSFileHandle.fileHandleWithStandardInput.readDataToEndOfFile;
        const q = JSON.parse(ObjC.unwrap($.NSString.alloc.initWithDataEncoding(input, $.NSUTF8StringEncoding)));
        const mail = Application("com.apple.mail");
        if (q.command === "accounts") {
          const names = mail.accounts.name(), ids = mail.accounts.id();
          return JSON.stringify({accounts: ids.slice(0,64).map((id,i) => ({id:String(id),name:String(names[i])}))});
        }
        const account = mail.accounts.byId(q.account);
        if (String(account.id()) !== q.account) throw new Error("account changed");
        function locate(parts) {
          if (!Array.isArray(parts) || !parts.length || parts.length > 2) throw new Error("folder unavailable");
          let box = account;
          for (const name of parts) box = box.mailboxes.byName(name);
          if (String(box.name()) !== parts[parts.length - 1] || String(box.account().id()) !== q.account) throw new Error("folder changed");
          return box;
        }
        if (q.command === "folders") {
          const boxes = [];
          const names = account.mailboxes.name().slice(0,80);
          for (const name of names) {
            if (boxes.length >= 160) break;
            boxes.push({parts:[name]});
            const parent = account.mailboxes.byName(name);
            let children = [];
            try { children = parent.mailboxes.name().slice(0, 160-boxes.length); } catch (_) {}
            for (const child of children) boxes.push({parts:[name,child]});
          }
          return JSON.stringify({folders:boxes});
        }
        const box = locate(q.source);
        if (q.command === "scan") {
          const count = Math.min(box.messages.length,80), output = [];
          const cutoff = Date.now() - 30*86400000;
          let unreadable = 0;
          for (let i = 0; i < count; i++) {
            try {
              const m = box.messages[i];
              if (m.dateReceived().getTime() < cutoff) continue;
              const headers = m.headers.whose({name:"List-Unsubscribe"}).content();
              if (!headers.length) continue;
              const id = Number(m.id());
              if (!Number.isSafeInteger(id)) continue;
              output.push({id:id, mailID:String(m.messageId() || "").slice(0,2048), subject:String(m.subject() || "").slice(0,400),
                           sender:String(m.sender() || "").slice(0,320), unsubscribe:String(headers[0]).slice(0,8192)});
            } catch (_) { unreadable++; }
          }
          return JSON.stringify({messages:output,inspected:count,unreadable:unreadable});
        }
        if (q.command !== "move" || !Array.isArray(q.targets) || !q.targets.length || q.targets.length > 80) throw new Error("invalid operation");
        const target = locate(q.destination), moved = [], failed = [];
        if (JSON.stringify(q.source) === JSON.stringify(q.destination)) throw new Error("same mailbox");
        for (const record of q.targets) {
          try {
            if (!Number.isSafeInteger(record.id) || !record.mailID) throw new Error("unknown item");
            const m = box.messages.byId(record.id);
            if (Number(m.id()) !== record.id || String(m.messageId()) !== record.mailID ||
                String(m.mailbox().account().id()) !== q.account || String(m.mailbox().name()) !== q.source[q.source.length-1]) throw new Error("message changed");
            mail.move(m, {to:target});
            moved.push(record.id);
          } catch (_) { failed.push(record.id); }
        }
        return JSON.stringify({moved:moved, failed:failed});
      } catch (error) {
        return JSON.stringify({error: Number(error.errorNumber || error.number) === -1743 || /not authorized|not authorised|不允许|未获授权/i.test(String(error)) ? "permission":"connection"});
      }
    }
    """#
}

private enum MailError: LocalizedError {
    case invalid, permission, connection
    var errorDescription: String? {
        switch self {
        case .permission: return "未获得“邮件”自动化权限。可在系统设置的“隐私与安全性 → 自动化”中允许后重试。"
        case .connection: return "无法完成 Apple 邮件操作。请检查邮件是否已配置、自动化权限以及所选邮箱是否仍存在，再刷新查看结果。"
        case .invalid: return "所选邮件或目标废纸篓已变化，请重新扫描。"
        }
    }
}
