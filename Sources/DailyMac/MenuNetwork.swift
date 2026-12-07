import Darwin
import Foundation
import SystemConfiguration

struct MenuNetworkReading {
    let interface: String
    let received: UInt64
    let sent: UInt64
    let time: TimeInterval

    static func read() -> Self? {
        guard let store = SCDynamicStoreCreate(nil, "Luma menu" as CFString, nil, nil) else { return nil }
        let globals = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]
        let interface = globals.lazy.compactMap {
            (SCDynamicStoreCopyValue(store, $0 as CFString) as? [String: Any])?["PrimaryInterface"] as? String
        }.first
        guard let interface else { return nil }
        let index = if_nametoindex(interface)
        guard index > 0 else { return nil }

        // NET_RT_IFLIST2 supplies 64-bit counters for one interface. VPN and
        // physical link counters must not be added together for the same traffic.
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var length = 0
        guard sysctl(&query, u_int(query.count), nil, &length, nil, 0) == 0, (1...1_048_576).contains(length) else { return nil }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes {
            sysctl(&query, u_int(query.count), $0.baseAddress, &length, nil, 0)
        }
        guard status == 0, length <= data.count else { return nil }
        return data.withUnsafeBytes { bytes in
            var offset = 0
            while offset + 4 <= length {
                let size = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard size >= 4, offset + size <= length else { return nil }
                if bytes[offset + 3] == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size {
                    let info = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if info.ifm_index == index {
                        return Self(interface: interface, received: info.ifm_data.ifi_ibytes, sent: info.ifm_data.ifi_obytes,
                                    time: ProcessInfo.processInfo.systemUptime)
                    }
                }
                offset += size
            }
            return nil
        }
    }

    func rates(since previous: Self) -> (down: Int64, up: Int64)? {
        let elapsed = time - previous.time
        guard previous.interface == interface, received >= previous.received, sent >= previous.sent, elapsed > 0 else { return nil }
        return (Int64(Double(received - previous.received) / elapsed), Int64(Double(sent - previous.sent) / elapsed))
    }
}

struct MenuVolume: Identifiable {
    let id: String
    let name: String
    let availableBytes: Int64
    let totalBytes: Int64

    static func mounted() -> [Self] {
        var table: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&table, MNT_NOWAIT)
        guard count > 0, let table else { return [] }
        defer { free(table) }
        let volumes = UnsafeBufferPointer(start: table, count: Int(count))
        return volumes.compactMap { volume in
            guard (volume.f_flags & UInt32(MNT_LOCAL)) != 0, (volume.f_flags & UInt32(MNT_DONTBROWSE)) == 0 else { return nil }
            let path = withUnsafeBytes(of: volume.f_mntonname) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            let root = URL(fileURLWithPath: path)
            guard root.deletingLastPathComponent().path == "/Volumes", !root.lastPathComponent.hasPrefix(".") else { return nil }
            let (bytes, overflow) = volume.f_bavail.multipliedReportingOverflow(by: UInt64(volume.f_bsize))
            guard !overflow, let available = Int64(exactly: bytes) else { return nil }
            let (totalBytes, totalOverflow) = volume.f_blocks.multipliedReportingOverflow(by: UInt64(volume.f_bsize))
            guard !totalOverflow, let total = Int64(exactly: totalBytes) else { return nil }
            return Self(id: path, name: root.lastPathComponent, availableBytes: available, totalBytes: total)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
