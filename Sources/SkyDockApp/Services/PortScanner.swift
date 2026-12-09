import Darwin
import Foundation
import SkyDockKit

/// Finds listening TCP ports by asking the kernel directly (libproc), the same data `lsof`
/// reads, without starting a process. A scan takes a few milliseconds instead of launching
/// `lsof` every few seconds, which matters because the dev-server watcher runs all day.
enum PortScanner {
    /// Listening ports of the current user's processes, or nil if libproc gave nothing usable
    /// (the caller then falls back to `lsof`).
    static func listeningPorts() -> [ListeningPort]? {
        let uid = getuid()
        var results: [ListeningPort] = []
        var seen = Set<String>()
        var inspected = 0

        for pid in ProcessList.allPIDs() where pid > 0 {
            // Other users' sockets aren't visible without root, so don't ask.
            var bsd = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize, bsd.pbi_uid == uid else { continue }

            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 8)
            let filled = fds.withUnsafeMutableBytes { buffer in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
            }
            guard filled > 0 else { continue }
            inspected += 1

            var command: String?
            for fd in fds.prefix(Int(filled) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                var info = socket_fdinfo()
                let infoSize = Int32(MemoryLayout<socket_fdinfo>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, infoSize) == infoSize,
                      info.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
                let tcp = info.psi.soi_proto.pri_tcp
                guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
                // The local port is stored in network byte order.
                let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
                guard port > 0, seen.insert("\(pid):\(port)").inserted else { continue }
                if command == nil { command = ProcessList.name(of: pid) }
                results.append(ListeningPort(pid: pid, command: command ?? "pid \(pid)", port: port,
                                             address: address(of: tcp.tcpsi_ini)))
            }
        }
        guard inspected > 0 else { return nil }
        return results.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// Formats the bound address like lsof: `*`, `127.0.0.1`, `[::1]`.
    private static func address(of socket: in_sockinfo) -> String {
        let local = socket.insi_laddr
        if socket.insi_vflag & UInt8(INI_IPV4) != 0 {
            var v4 = local.ina_46.i46a_addr4
            if v4.s_addr == 0 { return "*" }
            return ntop(AF_INET, &v4, brackets: false)
        }
        var v6 = local.ina_6
        let unspecified = withUnsafeBytes(of: &v6) { $0.allSatisfy { $0 == 0 } }
        if unspecified { return "*" }
        return ntop(AF_INET6, &v6, brackets: true)
    }

    private static func ntop(_ family: Int32, _ address: UnsafeRawPointer, brackets: Bool) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(family, address, &buffer, socklen_t(buffer.count)) != nil else { return "*" }
        let text = String(cString: buffer)
        return brackets ? "[\(text)]" : text
    }
}
