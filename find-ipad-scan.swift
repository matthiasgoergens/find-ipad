// find-ipad-scan — BLE proximity scanner for finding a lost Apple device.
//
// Scans Bluetooth LE advertisements, lists nearby Apple devices sorted by
// signal strength, and (with --track) beeps Geiger-counter style: faster and
// louder as you walk towards the tracked device.
//
// Build:  swiftc -O find-ipad-scan.swift -o find-ipad-scan
// Run:    ./find-ipad-scan                 (list mode)
//         ./find-ipad-scan --track 1A2B3C  (beep for device whose ID starts 1A2B3C)

import AppKit
import CoreBluetooth
import Foundation

let appleTypeNames: [UInt8: String] = [
    0x02: "iBeacon",
    0x05: "AirDrop",
    0x06: "HomeKit",
    0x07: "ProxPair",   // AirPods / pairing
    0x08: "HeySiri",
    0x09: "AirPlay",
    0x0C: "Handoff",
    0x0D: "MagicSw",
    0x0F: "NearbyAct",
    0x10: "NearbyInfo", // awake, active Apple device
    0x12: "FindMy",     // offline-finding beacon (lost/asleep device, AirTag)
]

func usage() -> Never {
    print("""
    usage: find-ipad-scan [options]
      --track <id-or-name>  Geiger mode: beep faster/louder the closer you get.
                            Matches an ID prefix or a name substring (case-
                            insensitive), e.g. --track 1A2B3C or --track mini.
                            Names are stable across days; IDs rotate with the
                            device's BLE address (~15 min), so prefer names.
      --all                 show non-Apple advertisements too
      --min-rssi <n>        hide devices weaker than n dBm (default -95)
      --timeout <s>         exit after s seconds (for testing)
    """)
    exit(2)
}

var trackPrefix: String? = nil
var showAll = false
var minRSSI = -95.0

var argIt = CommandLine.arguments.dropFirst().makeIterator()
while let a = argIt.next() {
    switch a {
    case "--track":
        guard let v = argIt.next() else { usage() }
        trackPrefix = v.uppercased()
    case "--all":
        showAll = true
    case "--min-rssi":
        guard let v = argIt.next(), let n = Double(v) else { usage() }
        minRSSI = n
    case "--timeout":
        guard let v = argIt.next(), let n = Double(v) else { usage() }
        DispatchQueue.main.asyncAfter(deadline: .now() + n) { exit(0) }
    default:
        usage()
    }
}

struct Seen {
    var name: String?
    var types: Set<UInt8> = []
    var isApple = false
    var rssi: Double        // exponentially smoothed
    var last: Date
    var packets = 0
}

final class App: NSObject, CBCentralManagerDelegate {
    var central: CBCentralManager!
    var seen: [UUID: Seen] = [:]
    var nextBeep = Date.distantPast
    var lastRender = Date.distantPast
    let sound = NSSound(named: "Tink")
    var started = Date()
    var history: [(Date, Double)] = []  // tracked-target RSSI trail
    var stateDesc = "starting"
    let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            stateDesc = "scanning"
            central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        case .unauthorized:
            print("""
            Bluetooth permission denied for this terminal.
            Grant it in: System Settings → Privacy & Security → Bluetooth,
            then run again.
            """)
            exit(1)
        case .poweredOff:
            stateDesc = "bluetooth OFF — enable it in Control Centre"
        case .unsupported:
            stateDesc = "bluetooth unsupported/blocked in this environment"
        default:
            stateDesc = "waiting for bluetooth (state \(central.state.rawValue))"
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let r = RSSI.doubleValue
        guard r < 0 else { return }  // 127 == invalid reading

        var appleType: UInt8? = nil
        var isApple = false
        if let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            let bytes = [UInt8](mfg)
            if bytes.count >= 3, bytes[0] == 0x4C, bytes[1] == 0x00 {
                isApple = true
                appleType = bytes[2]
            }
        }
        if !isApple && !showAll { return }

        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name

        let id = peripheral.identifier
        var entry = seen[id] ?? Seen(name: nil, rssi: r, last: Date())
        entry.rssi = entry.packets == 0 ? r : 0.75 * entry.rssi + 0.25 * r
        entry.last = Date()
        entry.packets += 1
        entry.isApple = entry.isApple || isApple
        if let t = appleType { entry.types.insert(t) }
        if let n = name { entry.name = n }
        seen[id] = entry
    }

    // MARK: - Geiger beeping

    func currentTarget() -> (UUID, Seen)? {
        guard let pattern = trackPrefix else { return nil }
        let matches = seen.filter {
            $0.key.uuidString.uppercased().hasPrefix(pattern)
                || ($0.value.name?.uppercased().contains(pattern) ?? false)
        }
        return matches.max(by: { $0.value.rssi < $1.value.rssi })
    }

    func beepInterval(forRSSI r: Double) -> TimeInterval {
        // -35 dBm ≈ touching it → beep every 0.1 s
        // -95 dBm ≈ far away    → beep every 2.0 s
        let clamped = min(max(r, -95), -35)
        let nearness = (clamped + 95) / 60  // 0 = far … 1 = near
        return 2.0 - nearness * 1.9
    }

    func tick() {
        if let (_, target) = currentTarget(), Date().timeIntervalSince(target.last) < 4 {
            if Date() >= nextBeep {
                let nearness = (min(max(target.rssi, -95), -35) + 95) / 60
                if let s = sound {
                    s.stop()
                    s.volume = Float(0.3 + 0.7 * nearness)
                    s.play()
                } else {
                    NSSound.beep()
                }
                nextBeep = Date().addingTimeInterval(beepInterval(forRSSI: target.rssi))
            }
        }
        let renderEvery: TimeInterval = trackPrefix == nil ? 0.5 : 1.0
        if Date().timeIntervalSince(lastRender) >= renderEvery {
            lastRender = Date()
            if trackPrefix == nil {
                render()
            } else {
                renderTrackLine()
            }
        }
    }

    // MARK: - Display

    func bar(_ r: Double) -> String {
        let clamped = min(max(r, -95), -35)
        let n = Int(((clamped + 95) / 60) * 24)
        return String(repeating: "█", count: n) + String(repeating: "░", count: 24 - n)
    }

    func render() {
        seen = seen.filter { Date().timeIntervalSince($0.value.last) < 60 }

        var out = "\u{1B}[2J\u{1B}[H"  // clear screen, cursor home
        out += "find-ipad — BLE proximity scanner   [\(stateDesc)]   devices: \(seen.count)   Ctrl-C to quit\n"
        out += "Walk around; watch which row climbs. FindMy rows are prime candidates.\n"
        out += "Then re-run with:  ./find-ipad-scan --track <name-substring or ID>\n"

        func pad(_ s: String, _ n: Int) -> String {
            s.count >= n ? s + " " : s + String(repeating: " ", count: n - s.count)
        }

        out += "\n RSSI  SIGNAL                    ID        TYPES              NAME\n"
        let rows = seen.sorted { $0.value.rssi > $1.value.rssi }
        for (id, d) in rows.prefix(25) where d.rssi >= minRSSI {
            let typeStr = d.types.sorted()
                .map { appleTypeNames[$0] ?? String(format: "0x%02X", $0) }
                .joined(separator: ",")
            let mark = d.types.contains(0x12) ? "  ◀ FindMy beacon" : ""
            let name = d.name ?? "—"
            out += String(format: " %4.0f  ", d.rssi)
                + bar(d.rssi) + "  "
                + pad(String(id.uuidString.prefix(8)), 10)
                + pad(typeStr.isEmpty ? "?" : typeStr, 19)
                + name + mark + "\n"
        }
        print(out, terminator: "")
        fflush(stdout)
    }

    // Track mode: scrolling, timestamped log — one line per second, so the
    // terminal history keeps a trail you can read back if the beeps mislead.
    func renderTrackLine() {
        let now = Date()
        let ts = timeFmt.string(from: now)
        guard let (id, t) = currentTarget() else {
            print("\(ts)  [\(trackPrefix!)]  not seen yet — still scanning")
            fflush(stdout)
            return
        }
        if now.timeIntervalSince(t.last) > 4 {
            print("\(ts)  [\(id.uuidString.prefix(8))]  SIGNAL LOST — cold (no packets for \(Int(now.timeIntervalSince(t.last))) s)")
            fflush(stdout)
            return
        }

        history.append((now, t.rssi))
        history.removeAll { now.timeIntervalSince($0.0) > 30 }

        // Trend vs ~4 s ago: are we getting warmer or colder?
        var trend = "  steady"
        if let past = history.first(where: { now.timeIntervalSince($0.0) >= 3.5 })
            ?? history.first, now.timeIntervalSince(past.0) >= 2 {
            let delta = t.rssi - past.1
            if delta >= 2 { trend = String(format: "▲ WARMER (%+.0f dB)", delta) }
            else if delta <= -2 { trend = String(format: "▼ colder (%+.0f dB)", delta) }
        }

        let name = t.name.map { "  \($0)" } ?? ""
        print(String(format: "%@  [%@]  %4.0f dBm  %@  %@%@",
                     ts, String(id.uuidString.prefix(8)), t.rssi, bar(t.rssi), trend, name))
        fflush(stdout)
    }
}

let app = App()
RunLoop.main.run()
