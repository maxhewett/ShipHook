import Foundation
import Network

enum ShipHookServerAddress {
    static func url(_ address: String) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = address.contains("://")
        guard var components = URLComponents(string: hasScheme ? address : "https://\(address)"),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        let local = isLocal(host)
        let scheme = hasScheme ? components.scheme?.lowercased() : (local ? "http" : "https")
        guard scheme == "https" || (scheme == "http" && local) else { return nil }
        components.scheme = scheme
        return components.url
    }

    static func isPrivateIPv4(_ host: String) -> Bool {
        guard let bytes = IPv4Address(host)?.rawValue else { return false }
        return bytes[0] == 10
            || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
            || (bytes[0] == 169 && bytes[1] == 254)
    }

    private static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || isPrivateIPv4(host) { return true }
        if let address = IPv4Address(host) { return address.rawValue[0] == 127 }
        guard let address = IPv6Address(host) else { return false }
        let bytes = address.rawValue
        return address == .loopback || bytes[0] & 0xfe == 0xfc
            || (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
    }
}
