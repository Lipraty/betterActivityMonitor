import CoreWLAN
import Foundation
import os

struct WiFiLink: Equatable, Sendable {
    let phyMode: String?
    let transmitRate: Double
    let channel: String?
    let signal: Int
    let noise: Int
    let security: String?
    let transmitPower: Int

    init(phyMode: String?, transmitRate: Double, channel: String?,
         signal: Int, noise: Int, security: String?, transmitPower: Int = 0) {
        self.phyMode = phyMode
        self.transmitRate = transmitRate
        self.channel = channel
        self.signal = signal
        self.noise = noise
        self.security = security
        self.transmitPower = transmitPower
    }

    enum Quality: Int, Equatable, Sendable {
        case excellent, veryGood, good, fair, poor

        static func forSignal(_ rssi: Int) -> Self {
            switch rssi {
            case (-50)...: .excellent
            case (-60)...(-51): .veryGood
            case (-70)...(-61): .good
            case (-80)...(-71): .fair
            default: .poor
            }
        }

        static func forSNR(_ snr: Int) -> Self {
            switch snr {
            case 40...: .excellent
            case 25...39: .veryGood
            case 15...24: .good
            case 10...14: .fair
            default: .poor
            }
        }
    }

    var snr: Int? {
        signal < 0 && noise < 0 ? signal - noise : nil
    }

    var signalQuality: Quality? {
        signal < 0 ? .forSignal(signal) : nil
    }

    var snrQuality: Quality? {
        snr.map(Quality.forSNR)
    }

    static func phyMode(_ mode: CWPHYMode, band: CWChannelBand?) -> String? {
        switch mode {
        case .mode11a: "802.11a"
        case .mode11b: "802.11b"
        case .mode11g: "802.11g"
        case .mode11n: "802.11n (Wi-Fi 4)"
        case .mode11ac: "802.11ac (Wi-Fi 5)"
        case .mode11ax: band == .band6GHz ? "802.11ax (Wi-Fi 6E)" : "802.11ax (Wi-Fi 6)"
        case .mode11be: "802.11be (Wi-Fi 7)"
        case .modeNone: nil
        @unknown default: nil
        }
    }

    static func channel(_ number: Int, band: CWChannelBand, width: CWChannelWidth) -> String {
        let frequency: String? = switch band {
        case .band2GHz: "2.4 GHz"
        case .band5GHz: "5 GHz"
        case .band6GHz: "6 GHz"
        default: nil
        }
        let bandwidth: String? = switch width {
        case .width20MHz: "20 MHz"
        case .width40MHz: "40 MHz"
        case .width80MHz: "80 MHz"
        case .width160MHz: "160 MHz"
        default: nil
        }
        let detail = [frequency, bandwidth].compactMap { $0 }.joined(separator: ", ")
        return detail.isEmpty ? String(number) : "\(number) (\(detail))"
    }

    static func security(_ security: CWSecurity) -> String? {
        switch security {
        case .none: "Open"
        case .WEP, .dynamicWEP: "WEP"
        case .wpaPersonal: "WPA Personal"
        case .wpaPersonalMixed: "WPA/WPA2 Personal"
        case .wpa2Personal, .personal: "WPA2 Personal"
        case .wpaEnterprise: "WPA Enterprise"
        case .wpaEnterpriseMixed: "WPA/WPA2 Enterprise"
        case .wpa2Enterprise, .enterprise: "WPA2 Enterprise"
        case .wpa3Personal: "WPA3 Personal"
        case .wpa3Enterprise: "WPA3 Enterprise"
        case .wpa3Transition: "WPA2/WPA3 Personal"
        case .OWE, .oweTransition: "Enhanced Open"
        default: nil
        }
    }
}

final class WiFiSampler {
    private static let logger = Logger(subsystem: "app.betteractivitymonitor", category: "wifi")
    private static let refreshSeconds = 2.0
    private let client = CWWiFiClient.shared()
    private var links: [String: WiFiLink] = [:]
    private var lastRead: Double?

    func links(refresh: Bool) -> [String: WiFiLink] {
        let now = monotonicSeconds()
        if let lastRead, !refresh || now - lastRead < Self.refreshSeconds { return links }
        lastRead = now
        var next: [String: WiFiLink] = [:]
        for interface in client.interfaces() ?? [] {
            guard let id = interface.interfaceName, let link = read(interface) else { continue }
            next[id] = link
            if links[id]?.phyMode != link.phyMode || links[id]?.channel != link.channel {
                Self.logger.info("wifi_link_changed interface=\(id, privacy: .public) phy=\(link.phyMode ?? "unknown", privacy: .public) channel=\(link.channel ?? "unknown", privacy: .public) tx_mbps=\(link.transmitRate, privacy: .public)")
            }
        }
        for id in links.keys where next[id] == nil {
            Self.logger.info("wifi_link_lost interface=\(id, privacy: .public)")
        }
        links = next
        return links
    }

    private func read(_ interface: CWInterface) -> WiFiLink? {
        let mode = interface.activePHYMode()
        guard mode != .modeNone else { return nil }
        let channel = interface.wlanChannel()
        return WiFiLink(
            phyMode: WiFiLink.phyMode(mode, band: channel?.channelBand),
            transmitRate: interface.transmitRate(),
            channel: channel.map { WiFiLink.channel($0.channelNumber, band: $0.channelBand, width: $0.channelWidth) },
            signal: interface.rssiValue(), noise: interface.noiseMeasurement(),
            security: WiFiLink.security(interface.security()),
            transmitPower: interface.transmitPower()
        )
    }
}
