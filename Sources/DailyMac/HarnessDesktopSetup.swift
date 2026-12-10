import CryptoKit
import Darwin
import Foundation

extension HarnessAutoSetup {
    enum DesktopConnection: String { case disconnected, configured, needsRepair }
    enum DesktopIssue: LocalizedError {
        case changed, unsupported
        var errorDescription: String? {
            switch self {
            case .changed: return "Harness 刚刚改动了桌面配置。请重试。"
            case .unsupported: return "无法安全合并桌面配置。其他插件和当前配置均已保留。"
            }
        }
    }

    private var desktopGrant: String { "desktop-account-observer-v1" }
    private var patchName: String { "cordis.patch.yml" }
    private var patchLimit: Int { 1024 * 1024 }
    private var profile: URL { dshHome.appendingPathComponent("profiles/desktop", isDirectory: true) }
    private var observerID: String { "luma-harness-desktop-account" }

    func hasDesktopGrant() throws -> Bool {
        guard FileManager.default.fileExists(atPath: directory.path) else { return false }
        return try withDirectory(create: false) { dir in
            var file = stat()
            if fstatat(dir, desktopGrant, &file, AT_SYMLINK_NOFOLLOW) == 0 { return true }
            if errno == ENOENT { return false }
            throw CocoaError(.fileReadNoPermission)
        }
    }

    func desktopConnection() throws -> DesktopConnection {
        let grant = try FileManager.default.fileExists(atPath: directory.path)
            ? withDirectory(create: false) { try permission($0, name: desktopGrant) } : nil
        let patch = try withProfile(create: false) { try profileFile($0)?.data } ?? nil
        guard let patch, patch.range(of: Data(observerID.utf8)) != nil else { return grant == nil ? .disconnected : .needsRepair }
        guard let grant else {
            return try edit(patch, action: "check", module: directory, grant: "").state
        }
        let source = try observerSource()
        let name = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined() + ".mjs"
        guard try withDirectory(create: false, { try read($0, name: name, limit: source.count) }) == source else { return .needsRepair }
        return try edit(patch, action: "check", module: directory.appendingPathComponent(name), grant: grant).state
    }

    func connectDesktop(automatic: Bool = false) throws {
        guard desktop != nil else { throw CocoaError(.fileNoSuchFile) }
        try withDirectory(create: true) { dir in
            let oldGrant = try permission(dir, name: desktopGrant)
            let grant = oldGrant ?? UUID().uuidString
            let module = try publish(try observerSource(), dir: dir, ext: "mjs")
            try withProfile(create: true) { fd in
                let previous = try profileFile(fd)
                let result = try edit(previous?.data ?? Data("[]\n".utf8), action: automatic ? "autoConnect" : "connect", module: module, grant: grant)
                guard result.data.count <= patchLimit else { throw DesktopIssue.unsupported }
                try ensureSalt(dir)
                if oldGrant == nil { try write(Data(grant.utf8), dir: dir, name: desktopGrant) }
                do {
                    if previous?.data != result.data { try replace(result.data, previous: previous, in: fd) }
                } catch {
                    if oldGrant == nil { unlinkat(dir, desktopGrant, 0) }
                    throw error
                }
            }
        }
    }

    func disconnectDesktop() throws {
        // Revoke the in-memory host's capability first; removing a broken profile may fail.
        try withDirectory(create: true) { dir in
            guard unlinkat(dir, desktopGrant, 0) == 0 || errno == ENOENT else { throw CocoaError(.fileWriteNoPermission) }
            try withProfile(create: false) { fd in
                guard let previous = try profileFile(fd), previous.data.range(of: Data(observerID.utf8)) != nil else { return }
                let result = try edit(previous.data, action: "disconnect", module: directory, grant: "")
                if previous.data != result.data { try replace(result.data, previous: previous, in: fd) }
            }
        }
    }

    @discardableResult private func withProfile<T>(create: Bool, _ body: (Int32) throws -> T) throws -> T? {
        let fm = FileManager.default
        for path in [dshHome, dshHome.appendingPathComponent("profiles"), profile] {
            guard path.resolvingSymlinksInPath().standardizedFileURL.path == path.standardizedFileURL.path else { throw CocoaError(.fileWriteNoPermission) }
            if create, !fm.fileExists(atPath: path.path) {
                do { try fm.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
                catch { if !fm.fileExists(atPath: path.path) { throw error } }
            }
            var info = stat()
            guard lstat(path.path, &info) == 0 else { if !create && errno == ENOENT { return nil }; throw CocoaError(.fileReadNoPermission) }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw CocoaError(.fileReadNoPermission) }
        }
        let fd = open(profile.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(fd) }
        return try body(fd)
    }

    private struct ProfileFile {
        let data: Data
        let mode: mode_t
        let ino: ino_t
    }
    private func profileFile(_ dir: Int32, _ name: String = "cordis.patch.yml") throws -> ProfileFile? {
        let fd = openat(dir, name, O_NOFOLLOW | O_CLOEXEC | O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { if errno == ENOENT { return nil }; throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o022 == 0, info.st_size <= patchLimit else { throw DesktopIssue.unsupported }
        let data = try handle.read(upToCount: patchLimit + 1) ?? Data()
        guard data.count <= patchLimit else { throw DesktopIssue.unsupported }
        return ProfileFile(data: data, mode: info.st_mode & 0o777, ino: info.st_ino)
    }

    private func replace(_ data: Data, previous: ProfileFile?, in dir: Int32) throws {
        let temp = ".luma-" + UUID().uuidString
        try write(data, dir: dir, name: temp)
        var cleanup = true
        defer { if cleanup { unlinkat(dir, temp, 0) } }
        guard let previous else {
            guard renameatx_np(dir, temp, dir, patchName, UInt32(RENAME_EXCL)) == 0 else { throw DesktopIssue.changed }
            return
        }
        let check = try profileFile(dir)
        guard check?.ino == previous.ino, check?.data == previous.data, check?.mode == previous.mode else { throw DesktopIssue.changed }
        guard fchmodat(dir, temp, previous.mode, 0) == 0, renameatx_np(dir, temp, dir, patchName, UInt32(RENAME_SWAP)) == 0 else { throw DesktopIssue.changed }
        // SWAP allows us to see a writer which won the narrow compare/rename race.
        let displaced = try? profileFile(dir, temp)
        if displaced?.ino != previous.ino || displaced?.data != previous.data || displaced?.mode != previous.mode {
            cleanup = false
            if (try? profileFile(dir)?.data) == data, renameatx_np(dir, temp, dir, patchName, UInt32(RENAME_SWAP)) == 0 { cleanup = true }
            throw DesktopIssue.changed
        }
    }

    /// Psych's syntax tree never constructs Ruby objects, resolves aliases or runs
    /// Cordis tags. Splice only the identified sequence member's source span.
    private static let patchEditor = #"""
    require 'json'
    require 'psych'
    STDIN.set_encoding('UTF-8'); STDOUT.set_encoding('UTF-8')
    begin
      src, action, path, dir, grant, id = JSON.parse(STDIN.read)
      raise unless src.valid_encoding?
      doc = Psych.parse_stream(src)
      raise if doc.children.size > 1
      seq = doc.children.first&.root
      unless seq
        raise unless src.lines.all? { |line| line.strip.empty? || line.lstrip.start_with?('#') }
        src = "# luma-harness-original-empty-v1\n[]\n" + src
        seq = Psych.parse(src).root
      end
      raise unless seq.is_a?(Psych::Nodes::Sequence) && !seq.anchor
      scalar = Psych::Nodes::Scalar
      mapping = Psych::Nodes::Mapping
      sequence = Psych::Nodes::Sequence
      fields = lambda { |n|
        next {} unless n.is_a?(mapping)
        pairs = n.children.each_slice(2).to_a
        next {} unless pairs.all? { |k,_| k.is_a?(scalar) } && pairs.map { |k,_| k.value }.uniq.size == pairs.size
        Hash[pairs.map { |k,v| [k.value,v] }]
      }
      # Traverse scalar IDs without following references; ambiguous or nested ownership is rejected.
      hits = []
      todo = [seq]
      until todo.empty?
        n = todo.pop
        if n.is_a?(mapping)
          n.children.each_slice(2) { |k,v| hits << n if k.is_a?(scalar) && k.value == 'id' && v.is_a?(scalar) && v.value == id }
        end
        todo.concat(n.children) if n.children
      end
      indexes = []
      overrides = []
      disabled = false
      seq.children.each_with_index do |r,i|
        top = fields.call(r); entries = top['insert']
        # The native plugin manager writes an independent top-level id/disabled
        # override. An explicit repair can enable it; detach removes only our own.
        if hits.include?(r) && top.keys.sort == %w[disabled id]
          v = top['disabled']
          raise unless v.is_a?(scalar) && v.plain && ['true','false'].include?(v.value)
          if action == 'removeOverride'
            nodes = [r]
            until nodes.empty?
              n = nodes.pop
              raise if n.respond_to?(:anchor) && n.anchor
              nodes.concat(n.children) if n.children
            end
          end
          overrides << r
          disabled = v.value == 'true'
          next
        end
        next unless top.keys == ['insert'] && entries.is_a?(sequence) && entries.children.size == 1
        e = entries.children.first
        next unless hits.include?(e)
        entry = fields.call(e); cfg = fields.call(entry['config'])
        simple = lambda { |v| v.is_a?(scalar) ? v.value : nil }
        name = simple.call(entry['name']); original_grant = simple.call(cfg['grant'])
        raise unless entry.keys.sort == %w[config id name] && cfg.keys.sort == %w[grant host] && simple.call(cfg['host']) == 'desktop' &&
                     name && File.dirname(name) == dir && File.basename(name) =~ /\A[0-9a-f]{64}\.mjs\z/ &&
                     original_grant && original_grant =~ /\A[0-9a-f-]{36}\z/i && [r,entries,e,entry['config']].none?(&:anchor)
        nested = [r]
        until nested.empty?
          node = nested.pop
          raise if node.respond_to?(:anchor) && node.anchor
          nested.concat(node.children) if node.children
        end
        indexes << [i,name == path && original_grant == grant]
      end
      raise unless hits.size == indexes.size + overrides.size && indexes.size <= 1 && overrides.size <= 1
      index, exact = indexes.first
      if action == 'autoConnect'
        raise if disabled || (index && !exact)
        action = 'connect'
      end
      state = exact && !disabled ? 'configured' : index ? 'needsRepair' : 'disconnected'
      if action == 'removeOverride'
        raise unless indexes.empty?
        index = seq.children.index(overrides.first)
      end
      row = JSON.generate({'insert'=>[{'id'=>id,'name'=>path,'config'=>{'grant'=>grant,'host'=>'desktop'}}]})
      lines = src.lines
      starts = [0]; lines.each { |l| starts << starts.last + l.length }
      pos = lambda { |l,c| starts.fetch(l) + c }
      if index && ((action == 'connect' && !exact) || ['disconnect','removeOverride'].include?(action))
        r = seq.children[index]
        start = pos.call(r.start_line,r.start_column)
        if seq.style == 2
          finish = pos.call(r.end_line,r.end_column)
          if action == 'connect'
            src[start...finish] = row
          elsif seq.children.size == 1
            comma = src[finish..-1].match(/\A[ \t\r\n]*,/)
            src[start...(finish + (comma ? comma[0].length : 0))] = ''
          elsif index < seq.children.size - 1
            m = src[finish..-1].match(/\A[ \t\r\n]*,/); raise unless m
            src[start...(finish + m[0].length)] = ''
          else
            m = src[0...start].match(/,[ \t\r\n]*\z/); raise unless m
            src[m.begin(0)...finish] = ''
          end
        else
          first = starts[r.start_line]
          raise unless src[first...start] =~ /\A *- *\z/
          stack = [r]; last = r.start_line
          until stack.empty?
            n = stack.pop
            if !n.children || n.style == 2 && !n.is_a?(scalar)
              last = [last,n.end_line - ((n.end_column == 0 && n.end_line > n.start_line) ? 1 : 0)].max
            end
            stack.concat(n.children) if n.children
          end
          finish = starts[[last+1,lines.length].min]
          indent = ' ' * seq.start_column
          src[first...finish] = action == 'connect' ? "#{indent}- #{row}\n" : seq.children.size == 1 ? "#{indent}[]\n" : ''
        end
      elsif !index && action == 'connect'
        at = pos.call(seq.start_line,seq.start_column)
        if seq.style == 2
          raise unless src[at] == '['
          src.insert(at+1,row + (seq.children.empty? ? '' : ','))
        else
          raise unless src[at] == '-'
          src.insert(starts[seq.start_line],(' ' * seq.start_column) + '- ' + row + "\n")
        end
      end
      if ['disconnect','removeOverride'].include?(action) && src.start_with?("# luma-harness-original-empty-v1\n[]\n")
        src = src.delete_prefix("# luma-harness-original-empty-v1\n[]\n")
      elsif action == 'connect' && disabled
        # The first splice may move the override. Get the new scalar span.
        fixed = Psych.parse(src).root.children.map { |r| fields.call(r) }.find { |t|
          t.keys.sort == %w[disabled id] && t['id'].value == id
        }
        flag = fixed.fetch('disabled')
        # An anchored boolean may be shared with another plugin.
        raise if flag.anchor
        starts = [0]; src.lines.each { |l| starts << starts.last + l.length }
        src[pos.call(flag.start_line,flag.start_column)...pos.call(flag.end_line,flag.end_column)] = 'false'
      end
      STDOUT.write(state+"\n")
      STDOUT.write(src) unless action == 'check'
    rescue StandardError, SystemStackError
      exit 2
    end
    """#

    private func edit(_ data: Data, action: String, module: URL, grant: String) throws -> (state: DesktopConnection, data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { throw DesktopIssue.unsupported }
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        child.arguments = ["--disable-gems", "-EUTF-8:UTF-8", "-e", Self.patchEditor]
        child.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        child.standardInput = input; child.standardOutput = output; child.standardError = FileHandle.nullDevice
        try child.run()
        do {
            try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode([text, action, module.path, directory.path, grant, observerID]))
        } catch { try? input.fileHandleForWriting.close(); child.waitUntilExit(); throw error }
        try input.fileHandleForWriting.close()
        let result = try output.fileHandleForReading.readToEnd() ?? Data()
        child.waitUntilExit()
        guard child.terminationStatus == 0, let lf = result.firstIndex(of: 10),
              let state = DesktopConnection(rawValue: String(decoding: result[..<lf], as: UTF8.self)) else { throw DesktopIssue.unsupported }
        let updated = Data(result.dropFirst(lf + 1))
        if action == "disconnect", updated.range(of: Data(observerID.utf8)) != nil {
            // Work on the same in-memory edit. Both rows are removed together or
            // neither is published, including when a foreign alias would break.
            return try edit(updated, action: "removeOverride", module: module, grant: grant)
        }
        return (state, updated)
    }
}
