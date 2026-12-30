import Foundation

// What the Mac app and the agent inside it share. Both targets compile this file.

// The app sends one as a line of JSON when it starts the agent, and again after each change
nonisolated struct Setup: Codable, Sendable { let key: String, projects: [String] }

// This machine's own Tailscale address. Other networks use the same range, so only a tunnel counts.
nonisolated func tailscaleAddress() -> String? {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return nil }
    defer { freeifaddrs(first) }
    for item in sequence(first: first, next: { $0?.pointee.ifa_next }) {
        guard let item = item?.pointee, let address = item.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
        let name = String(cString: item.ifa_name)
        guard name.hasPrefix("utun") || name.hasPrefix("tailscale") else { continue }
        let bytes = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
        if bytes[0] == 100, (64...127).contains(bytes[1]) { return bytes.map(String.init).joined(separator: ".") }
    }
    return nil
}
