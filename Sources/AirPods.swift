import Foundation

/// One connected device in macOS's Bluetooth report. Missing levels stay unknown.
struct AirPods: Equatable {
    let symbol: String
    let left, right, chargingCase, main: Int?

    var needsRefresh: Bool {
        if symbol == "airpodsmax" { return main == nil }
        return left == nil || right == nil || chargingCase == nil
    }

    /// A second sample may contain just the case. Never lose the first earbud
    /// readings during this same connection banner.
    func fillingGaps(from first: AirPods) -> AirPods {
        AirPods(symbol: symbol, left: left ?? first.left, right: right ?? first.right,
                chargingCase: chargingCase ?? first.chargingCase, main: main ?? first.main)
    }

    static func read(_ data: Data, for output: AudioMonitor.Output) -> AirPods? {
        typealias Device = [String: Any]
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: [Device]],
              let reports = root["SPBluetoothDataType"] else { return nil }
        let devices = reports.flatMap { $0["device_connected"] as? [[String: Device]] ?? [] }
            .flatMap { $0 }
        // Prefer the Bluetooth address in Core Audio's UID. An opaque UID can only
        // fall back to a unique name. Never use the first paired or connected set.
        let address = bluetoothAddress(output.uid)
        let matches = devices.filter { name, fields in
            if let address {
                guard let value = fields["device_address"] as? String else { return false }
                return bluetoothAddress(value) == address
            }
            return name.caseInsensitiveCompare(output.name) == .orderedSame
        }
        guard matches.count == 1, let (name, fields) = matches.first else { return nil }
        let vendor = fields["device_vendorID"] as? String
        if let vendor, vendor.lowercased() != "0x004c" { return nil }
        let symbol: String
        // Apple Bluetooth product IDs also identify renamed headsets.
        switch (fields["device_productID"] as? String)?.lowercased() {
        case "0x2002", "0x200f", "0x2013", "0x2019", "0x201b": symbol = "airpods"
        case "0x200e", "0x2014", "0x2024", "0x2027": symbol = "airpodspro"
        case "0x200a", "0x201f", "0x202d": symbol = "airpodsmax"
        default:
            let title = name.lowercased()
            guard title.contains("airpods") || output.symbol.hasPrefix("airpods") else { return nil }
            symbol = title.contains("airpods pro") ? "airpodspro" :
                title.contains("airpods max") ? "airpodsmax" :
                output.symbol.hasPrefix("airpods") ? output.symbol : "airpods"
        }

        func level(_ component: String) -> Int? {
            let raw = fields["device_batteryLevel" + component]
            if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            guard let text = raw as? String ?? (raw as? NSNumber)?.stringValue else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = trimmed.hasSuffix("%") ? String(trimmed.dropLast()) : trimmed
            guard let value = Int(digits.trimmingCharacters(in: .whitespaces)), (0...100).contains(value) else { return nil }
            return value
        }
        return AirPods(symbol: symbol, left: level("Left"), right: level("Right"),
                       chargingCase: level("Case"), main: level("Main"))
    }

    private static func bluetoothAddress(_ uid: String) -> String? {
        guard let range = uid.range(of: #"(?i)(?<![0-9a-f])(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}(?![0-9a-f])"#,
                                    options: .regularExpression) else { return nil }
        return uid[range].filter(\.isHexDigit).lowercased()
    }

    /// Called on a worker queue only, after a Bluetooth audio connection or switch.
    static func lookup(_ output: AudioMonitor.Output) -> AirPods? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-timeout", "2"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return read(data, for: output)
    }
}

/// Core Audio can report the new device and the new default output in either order.
/// One brief lookup, plus one retry for late battery data. No polling while idle.
final class AirPodsMonitor {
    typealias Output = AudioMonitor.Output
    private let queue = DispatchQueue(label: "island.airpods", qos: .utility)
    private let lookup: (Output) -> AirPods?
    private var connected: Set<String> = []
    private var pending: (uid: String, token: UUID, selected: Bool)?
    private var lastShown: (uid: String, at: TimeInterval)?
    var enabled = true { didSet { if !enabled { cancel() } } }
    var currentAlert: () -> IslandAlert.Kind? = { nil }
    var onAlert: ((IslandAlert.Kind) -> Void)?

    init(lookup: @escaping (Output) -> AirPods? = AirPods.lookup) {
        self.lookup = lookup
    }

    func devicesChanged(_ devices: [Output], initial: Bool = false) {
        let added = devices.filter { !connected.contains($0.uid) }
        connected = Set(devices.map(\.uid))
        if let pending, !connected.contains(pending.uid) { self.pending = nil }
        if let lastShown, !connected.contains(lastShown.uid) { self.lastShown = nil }
        guard enabled, !initial, pending?.selected != true,
              let device = added.first(where: { $0.symbol.hasPrefix("airpods") }) ?? added.first else { return }
        request(device, selected: false)
    }

    func selected(_ output: Output) {
        guard enabled else { return }
        guard output.isBluetooth else {
            cancel()
            onAlert?(.device(name: output.name, symbol: output.symbol))
            return
        }
        connected.insert(output.uid)
        if pending?.uid == output.uid {
            pending?.selected = true
            return
        }
        if let lastShown, lastShown.uid == output.uid, ProcessInfo.processInfo.systemUptime - lastShown.at < 3 { return }
        lastShown = nil
        request(output, selected: true)
    }

    private func cancel() {
        pending = nil
        lastShown = nil
    }

    private func request(_ output: Output, selected: Bool) {
        let token = UUID()
        pending = (output.uid, token, selected)
        sample(output, token: token, previous: nil)
    }

    private func sample(_ output: Output, token: UUID, previous: IslandAlert.Kind?) {
        let initialAlert = currentAlert()
        DispatchQueue.main.asyncAfter(deadline: .now() + (previous == nil ? 0.18 : 0.85)) { [weak self] in
            guard let self, self.pending?.token == token else { return }
            self.queue.async { [weak self, lookup = self.lookup] in
                let reading = lookup(output)
                DispatchQueue.main.async { [weak self] in
                    self?.received(reading, for: output, token: token, initialAlert: initialAlert, previous: previous)
                }
            }
        }
    }

    private func received(_ reading: AirPods?, for output: Output, token: UUID,
                          initialAlert: IslandAlert.Kind?, previous: IslandAlert.Kind?) {
        guard let request = pending, request.token == token else { return }
        pending = nil
        // A late result must not revive a dismissed banner or replace a newer one.
        let current = currentAlert()
        guard current == initialAlert || (previous == nil && current == nil) else { return }
        let named = output.symbol.hasPrefix("airpods")
        let alert: IslandAlert.Kind
        if var reading {
            if case .airPods(_, let first) = previous { reading = reading.fillingGaps(from: first) }
            alert = .airPods(name: output.name, data: reading)
        } else {
            guard previous == nil, request.selected || named else { return }
            if named {
                let unknown = AirPods(symbol: output.symbol, left: nil, right: nil, chargingCase: nil, main: nil)
                alert = .airPods(name: output.name, data: unknown)
            } else {
                alert = .device(name: output.name, symbol: output.symbol)
            }
        }
        if alert != previous {
            lastShown = (output.uid, ProcessInfo.processInfo.systemUptime)
            onAlert?(alert)
        }
        if previous == nil && (reading?.needsRefresh ?? named) {
            pending = request
            sample(output, token: token, previous: alert)
        }
    }
}
