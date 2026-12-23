import AppKit
import Darwin
import Foundation

/// The application that actually opened the MCP connection.
///
/// A pairing name is a label an operator typed ("Claude Code / CC Switch"), not
/// the program that is driving the session: one token can be reused by a
/// different agent, and a client that runs inside a terminal is not the terminal.
/// The preview has to follow the real process, so it is resolved once, at session
/// open, from the peer socket.
public struct HostApplication: Codable, Equatable, Sendable {
    public let bundleID: String?
    /// Path of the owning bundle, used to recognise helper processes that live
    /// inside the main application bundle.
    public let bundlePath: String?
    public let name: String?
    public let pid: Int32

    /// The handshake identifies the logical agent even when its pairing or network
    /// process is shared. Keep bundle metadata only when it describes that agent.
    static func resolve(peer: HostApplication?, clientName: String?) -> HostApplication? {
        guard let clientName, !clientName.isEmpty else { return peer }
        let names = ["antigravity-client": "Antigravity", "antigravity": "Antigravity",
                     "hermes-agent": "Hermes", "hermes": "Hermes",
                     "dsh-mcp-client": "DeepSeek Harness", "claude-code": "Claude"]
        guard let name = names[clientName.lowercased()] else {
            return peer ?? HostApplication(bundleID: nil, bundlePath: nil, name: clientName, pid: 0)
        }
        // CLI agents can own a real terminal window. Follow that GUI ancestor,
        // never a guessed terminal from a pairing label or current focus.
        let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2",
            "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "org.alacritty", "net.kovidgoyal.kitty",
            "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"]
        if let peer, peer.name?.caseInsensitiveCompare(name) == .orderedSame ||
            (["hermes-agent", "hermes", "claude-code"].contains(clientName.lowercased()) &&
             terminals.contains(peer.bundleID ?? "")) { return peer }
        return HostApplication(bundleID: nil, bundlePath: nil, name: name, pid: 0)
    }

    public init(bundleID: String?, bundlePath: String?, name: String?, pid: Int32) {
        self.bundleID = bundleID
        self.bundlePath = bundlePath
        self.name = name
        self.pid = pid
    }
}

public enum PeerProcess {
    /// PID of the process whose socket has `port` as its local port.
    ///
    /// There is no `SO_PEERPID` for TCP on macOS, so the fd table is scanned.
    /// This is only done when a session opens, not per request.
    public static func ownerPID(ofLocalPort port: UInt16) -> pid_t? {
        let bufferSize = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard bufferSize > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: Int(bufferSize) / MemoryLayout<pid_t>.size)
        let used = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, bufferSize)
        guard used > 0 else { return nil }
        let count = Int(used) / MemoryLayout<pid_t>.size
        for index in 0..<count where pids[index] > 0 {
            if owns(pids[index], localPort: port) { return pids[index] }
        }
        return nil
    }

    private static func owns(_ pid: pid_t, localPort port: UInt16) -> Bool {
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return false }
        let fdCount = Int(bytes) / MemoryLayout<proc_fdinfo>.size
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCount)
        let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, bytes)
        guard read > 0 else { return false }
        for fd in fds.prefix(Int(read) / MemoryLayout<proc_fdinfo>.size)
        where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let local = info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport
            if UInt16(bigEndian: UInt16(truncatingIfNeeded: local)) == port { return true }
        }
        return false
    }

    @MainActor
    public static func hostApplication(pid: pid_t) -> HostApplication? {
        var candidate = pid
        for _ in 0..<12 {
            if let path = executablePath(of: candidate),
               let bundle = enclosingAppBundle(path), !isInterpreter(path),
               let owner = NSWorkspace.shared.runningApplications.first(where: {
                   $0.bundleURL?.path == bundle && $0.activationPolicy == .regular
               }) {
                return HostApplication(bundleID: owner.bundleIdentifier, bundlePath: bundle,
                                       name: owner.localizedName, pid: owner.processIdentifier)
            }
            guard let parent = parentPID(of: candidate), parent > 1, parent != candidate else { break }
            candidate = parent
        }
        return nil
    }

    static func isInterpreter(_ path: String) -> Bool {
        let executable = URL(fileURLWithPath: path).lastPathComponent.lowercased()
        return executable.hasPrefix("python") || ["node", "ruby", "bash", "zsh", "sh", "bun", "uv"].contains(executable)
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(bytes: buffer.prefix(Int(length)), encoding: .utf8)
    }

    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Outermost application bundle containing `path`.
    private static func enclosingAppBundle(_ path: String) -> String? {
        guard let range = path.range(of: ".app") else { return nil }
        return String(path[..<range.upperBound])
    }

    /// Resolve the app that owns a client connection, following helper processes
    /// up to the application bundle that contains them.
    public static func hostApplication(forLocalPort port: UInt16) async -> HostApplication? {
        guard let pid = ownerPID(ofLocalPort: port) else { return nil }
        return await hostApplication(pid: pid)
    }
}
