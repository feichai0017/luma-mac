import Darwin
import Foundation
import Security

struct CPALaunchTicket: Codable {
    let client: ConnectClient
    let model: String
    let port: UInt16
    let key: String
    var expires = Date().addingTimeInterval(60)

    var spec: GatewayClientSpec? {
        guard expires > Date(), (try? CPALocalAPI(port:port,key:key)) != nil else { return nil }
        return GatewayClientSpec(client:client,port:port,model:model,key:key)
    }
}

// Each launch owns one expiring Keychain item. Only the randomly generated identifier
// crosses the Terminal command line. The winner of SecItemDelete owns the handoff.
enum CPATickets {
    private static let service = "org.lumaworkbench.cpa.launch-once"
    private static func query(_ id:UUID? = nil) -> [String:Any] {
        var q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,
                              kSecAttrSynchronizable as String:false]
        if let id { q[kSecAttrAccount as String] = id.uuidString }
        return q
    }
    static func discard(_ id:UUID) { SecItemDelete(query(id) as CFDictionary) }

    private static func removeExpired() {
        var q = query()
        q[kSecReturnAttributes as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitAll
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess, let rows = result as? [[String:Any]] else { return }
        for row in rows {
            if let created = row[kSecAttrCreationDate as String] as? Date, created.timeIntervalSinceNow <= -60,
               let account = row[kSecAttrAccount as String] as? String, let id = UUID(uuidString:account) { discard(id) }
        }
    }
    static func put(_ ticket:CPALaunchTicket) throws -> UUID {
        guard ticket.spec != nil else { throw CPAError.session }
        removeExpired()
        let id = UUID()
        var q = query(id)
        q[kSecValueData as String] = try JSONEncoder().encode(ticket)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw CPAError.session }
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+60) { discard(id) }
        return id
    }
    static func take(_ id:UUID) throws -> GatewayClientSpec {
        var q = query(id)
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess,
              SecItemDelete(query(id) as CFDictionary) == errSecSuccess,
              let data = result as? Data, let value = try? JSONDecoder().decode(CPALaunchTicket.self,from:data),
              let spec = value.spec else { throw CPAError.session }
        return spec
    }
}

enum CPAClientLauncher {
    static func run(_ args:[String]) -> Int32? {
        guard args.first == "cpa" else { return nil }
        guard args.count == 3, args[1] == "launch", let id = UUID(uuidString:args[2]) else { return 2 }
        do { return try start(CPATickets.take(id)) }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8))
            return 1
        }
    }
    static func start(_ spec:GatewayClientSpec) throws -> Int32 {
        for name in spec.unset { unsetenv(name) }
        for (name,value) in spec.environment {
            guard setenv(name,value,1) == 0 else { throw CPAError.session }
        }
        // Clients communicate with a numeric loopback origin in this process only.
        for variable in ["NO_PROXY","no_proxy"] {
            let old = getenv(variable).map { String(cString:$0) } ?? ""
            guard setenv(variable,old.isEmpty ? "127.0.0.1,localhost" : old+",127.0.0.1,localhost",1) == 0 else { throw CPAError.session }
        }
        var argv = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({$0 != nil}) else { throw CPAError.session }
        _ = argv.withUnsafeMutableBufferPointer { execvp(spec.executable,$0.baseAddress!) }
        FileHandle.standardError.write(Data(("找不到或无法启动 " + spec.executable + "，请检查终端 PATH。\n").utf8))
        return 127
    }
}
