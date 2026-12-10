import Foundation
import SystemConfiguration

/// The physical interface macOS considers primary, read from the dynamic store.
///
/// `route get` cannot answer this while a tunnel is up: the TUN owns both default
/// halves, so every lookup reports the tunnel. Xray's TUN is not a configured
/// network service, so the dynamic store keeps naming the real uplink — which is
/// what a health probe needs, since a probe measures the server rather than the
/// tunnel that happens to be running.
nonisolated enum SystemUplinkInventory {
    /// The uplink a session was built on. The router is part of its identity, not
    /// decoration: a tunnel pins its proxy-server routes to that specific gateway,
    /// so the same interface coming back with a new lease is as broken as a
    /// different interface entirely.
    struct Uplink: Equatable, Sendable {
        let interfaceName: String
        let routerAddress: String?

        var summary: String {
            "\(interfaceName) via \(routerAddress ?? "<no router>")"
        }
    }

    static let primaryKey = "State:/Network/Global/IPv4"
    static let captivePattern = "State:/Network/Interface/[^/]+/CaptiveNetwork"

    enum Portal: Sendable, Equatable {
        case clear, checking, needsLogin

        // CaptiveNetwork is a best-effort system observation, not a reason
        // to require every uplink to publish a successful Apple probe.
        init(_ record: [String: Any]?) {
            let api = record?["APIState"] as? [String: Any]
            if api?["captive"] as? Bool == true || record?["WaitingOnUI"] as? Bool == true {
                self = .needsLogin
            } else {
                switch record?["Stage"] as? String {
                case "Evaluate": self = .checking
                case "Websheet", "UIRequired", "ThirdPartyApp", "CredentialQuery": self = .needsLogin
                default: self = .clear
                }
            }
        }
    }

    struct Observation: Sendable, Equatable {
        let uplink: Uplink?
        let portal: Portal
    }

    static func observation() -> Observation {
        guard let store = SCDynamicStoreCreate(nil, "dev.x.teleport" as CFString, nil, nil),
              let records = SCDynamicStoreCopyMultiple(store, [primaryKey] as CFArray, [captivePattern] as CFArray)
                as? [String: [String: Any]] else { return Observation(uplink: nil, portal: .clear) }
        return observation(from: records)
    }

    static func observation(from records: [String: [String: Any]]) -> Observation {
        if let uplink = uplink(from: records[primaryKey]) {
            let record = records["State:/Network/Interface/\(uplink.interfaceName)/CaptiveNetwork"]
            return Observation(uplink: uplink, portal: Portal(record))
        }
        // Wi-Fi may not have been promoted to primary yet during sign-in.
        let portals = records.filter { $0.key.hasSuffix("/CaptiveNetwork") }.values.map { Portal($0) }
        return Observation(uplink: nil, portal: portals.contains(.needsLogin) ? .needsLogin :
            (portals.contains(.checking) ? .checking : .clear))
    }

    static func current() -> Uplink? {
        guard let store = SCDynamicStoreCreate(nil, "dev.x.teleport" as CFString, nil, nil) else { return nil }
        return uplink(from: SCDynamicStoreCopyValue(store, primaryKey as CFString) as? [String: Any])
    }

    private static func uplink(from value: [String: Any]?) -> Uplink? {
        guard let interfaceName = value?["PrimaryInterface"] as? String, !interfaceName.isEmpty else { return nil }
        let routerAddress = (value?["Router"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Uplink(interfaceName: interfaceName, routerAddress: routerAddress)
    }

    static func primaryInterfaceName() -> String? {
        current()?.interfaceName
    }
}
