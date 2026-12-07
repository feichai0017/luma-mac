import Foundation

/// Keep both API endpoints on loopback. OpenSSH authenticates the remote Mac and encrypts the connection.
struct GatewayPeerTunnel {
    let arguments: [String]

    init?(host: String, user: String, apiPort: UInt16?, sshPort: UInt16?) {
        guard let apiPort, apiPort >= 1024, let sshPort, sshPort > 0,
              host.utf8.count <= 253, !host.isEmpty,
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" &&
                  label.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
              }),
              user.utf8.count <= 64, !user.isEmpty,
              user.range(of: #"^[a-zA-Z_][a-zA-Z0-9._-]*$"#, options: .regularExpression) == user.startIndex..<user.endIndex else { return nil }
        arguments = ["-F", "/dev/null", "-N", "-T", "-o", "StrictHostKeyChecking=yes", "-o", "ExitOnForwardFailure=yes",
                     "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "ServerAliveInterval=30", "-o", "ConnectTimeout=12",
                     "-p", String(sshPort), "-L", "127.0.0.1:\(apiPort):127.0.0.1:\(apiPort)", "-l", user, "--", host]
    }

    var command: String { (["/usr/bin/ssh"] + arguments).map(SessionTerminal.shellQuoted).joined(separator: " ") }
}
