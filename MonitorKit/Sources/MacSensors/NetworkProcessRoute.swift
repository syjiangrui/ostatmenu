import Foundation
import MonitorCore
import SystemConfiguration

// Only the process ranking looks inside a tunnel. Bandwidth and session totals
// always use the interface counters selected by the user.
struct NetworkProcessRoute: Equatable {
    let indices: Set<UInt32>
    let proxyPorts: Set<UInt16>
    let usesTunnel: Bool
    var appTraffic: Bool { usesTunnel || !proxyPorts.isEmpty }

    private static let networks = [kSCEntNetIPv4, kSCEntNetIPv6].map {
        SCDynamicStoreKeyCreateNetworkGlobalEntity(nil, kSCDynamicStoreDomainState, $0) as String
    }
    private static let proxies =
        SCDynamicStoreKeyCreateNetworkGlobalEntity(
            nil, kSCDynamicStoreDomainState, kSCEntNetProxies) as String
    static let loopback = if_nametoindex("lo0")

    static func current(_ scope: InterfaceScope, interfaces: [String: Traffic]) -> Self {
        guard scope == .automatic else { return Self(scope: scope, interfaces: interfaces) }
        let keys = (networks + [proxies]) as CFArray
        let state = SCDynamicStoreCopyMultiple(nil, keys, nil) as? [String: [String: Any]] ?? [:]
        let primary = networks.compactMap {
            state[$0]?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
        }
        return Self(scope: scope, interfaces: interfaces, primary: primary, proxies: state[proxies] ?? [:])
    }

    init(
        scope: InterfaceScope, interfaces: [String: Traffic], primary: [String] = [],
        proxies: [String: Any] = [:]
    ) {
        let tunnels = Set(
            primary.compactMap { name -> UInt32? in
                guard scope == .automatic, name.hasPrefix("utun") || name.hasPrefix("ppp") else { return nil }
                return interfaces[name]?.index
            })
        usesTunnel = !tunnels.isEmpty
        indices =
            usesTunnel ? tunnels : Set(interfaces.compactMap { scope.includes($0.key) ? $0.value.index : nil })
        proxyPorts = scope == .automatic ? Self.localPorts(proxies) : []
    }

    private static func localPorts(_ settings: [String: Any]) -> Set<UInt16> {
        Set(
            ["HTTP", "HTTPS", "SOCKS"].compactMap { scheme in
                guard settings[scheme + "Enable"] as? Int == 1,
                    let host = settings[scheme + "Proxy"] as? String,
                    ["127.0.0.1", "::1", "[::1]", "localhost"].contains(host.lowercased()),
                    let number = settings[scheme + "Port"] as? Int, let port = UInt16(exactly: number),
                    port != 0
                else { return nil }
                return port
            })
    }

    // Called only for loopback endpoints. Darwin sockaddr_in and sockaddr_in6
    // both store the port in network byte order after the length and family.
    func matchesProxy(_ address: Any?) -> Bool {
        guard let data = address as? Data, data.count >= 4,
            data[1] == AF_INET || data[1] == AF_INET6
        else { return false }
        return proxyPorts.contains(UInt16(data[2]) << 8 | UInt16(data[3]))
    }
}
