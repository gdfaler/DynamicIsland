import Foundation
import CoreAudio

/// Hardware mute and a zero output level describe the same visual state.
struct OutputVolume: Equatable {
    let level: Float32
    let muted: Bool
    var silent: Bool { muted || level <= 0 }
}

/// Watches the volume and output-device changes (headphones or a speaker plugged in).
/// CoreAudio reports the changes itself; no permission is needed for this.
final class AudioMonitor {
    struct Output: Equatable {
        let id: AudioDeviceID
        let uid: String
        let name: String
        let symbol: String
        var isBluetooth: Bool = false
    }

    static var currentOutput: AudioDeviceID {
        read(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultOutputDevice),
             AudioDeviceID(kAudioObjectUnknown))
    }

    /// The connection watcher only needs Bluetooth outputs, not microphones or taps.
    static func outputs(bluetoothOnly: Bool = false) -> [Output] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let stride = MemoryLayout<AudioDeviceID>.stride
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr,
              size >= stride else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes { bytes -> OSStatus in
            size = UInt32(bytes.count)
            return AudioObjectGetPropertyData(system, &list, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.prefix(Int(size) / stride).compactMap { id in
            let bluetooth = isBluetooth(id)
            if bluetoothOnly && !bluetooth { return nil }
            let output = kAudioDevicePropertyScopeOutput
            var streams = address(kAudioDevicePropertyStreams, scope: output)
            var bytes: UInt32 = 0
            guard read(id, address(kAudioDevicePropertyDeviceIsAlive), UInt32(0)) != 0,
                  read(id, address(kAudioDevicePropertyIsHidden), UInt32(0)) == 0,
                  read(id, address(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: output), UInt32(0)) != 0,
                  AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
            let title = name(of: id)
            return Output(id: id, uid: uid, name: title, symbol: symbol(for: id, name: title),
                          isBluetooth: bluetooth)
        }
    }

    static func select(_ output: Output, available: [Output] = outputs(), current: AudioDeviceID = currentOutput,
                       set: (AudioDeviceID) -> Bool = setDefaultOutput) -> Bool {
        // Hot-plugging can recycle the numeric ID while the menu is open.
        guard available.contains(where: { $0.id == output.id && $0.uid == output.uid }) else { return false }
        return output.id == current || set(output.id)
    }

    private static func setDefaultOutput(_ id: AudioDeviceID) -> Bool {
        var device = id
        var property = address(kAudioHardwarePropertyDefaultOutputDevice)
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil,
                                          UInt32(MemoryLayout.size(ofValue: device)), &device) == noErr
    }

    /// 'vmvc' — the device's main volume, the one the keys change.
    private static let mainVolume: AudioObjectPropertySelector = 0x766D_7663

    let devices = AirPodsMonitor()
    var onOutputChange: (() -> Void)?
    var onSilenceChange: ((Bool) -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var attached: Set<AudioObjectID> = []
    private(set) var silent = false

    private func setSilent(_ value: Bool) {
        guard value != silent else { return }
        silent = value
        onSilenceChange?(value)
    }

    func start() {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(system, &address, .main) { [weak self] _, _ in self?.attach(announce: true) }
        var list = Self.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(system, &list, .main) { [weak self] _, _ in
            self?.devices.devicesChanged(Self.outputs(bluetoothOnly: true))
        }
        devices.devicesChanged(Self.outputs(bluetoothOnly: true), initial: true)
        attach(announce: false)
    }

    private func attach(announce: Bool) {
        let current = Self.currentOutput
        guard current != device else { return }
        if current == kAudioObjectUnknown {
            device = current
            setSilent(false)
            return
        }
        device = current
        // Listeners on previous devices aren't removed — their events are filtered out by comparing to the current device.
        if attached.insert(current).inserted {
            for selector in [Self.mainVolume, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
                var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
                guard AudioObjectHasProperty(current, &address) else { continue }
                AudioObjectAddPropertyListenerBlock(current, &address, .main) { [weak self] _, _ in
                    self?.volumeChanged(on: current)
                }
            }
        }
        setSilent(volume().silent)
        guard announce else { return }
        let title = Self.name(of: current)
        onOutputChange?()
        devices.selected(Output(id: current, uid: Self.string(current, kAudioDevicePropertyDeviceUID) ?? "",
                                name: title, symbol: Self.symbol(for: current, name: title),
                                isBluetooth: Self.isBluetooth(current)))
    }

    private func volumeChanged(on source: AudioObjectID) {
        guard source == device else { return }
        setSilent(volume().silent)
    }

    private func volume() -> OutputVolume {
        let scope = kAudioDevicePropertyScopeOutput
        // Fixed-level outputs (for example HDMI) may have no volume property.
        // An unavailable reading must never be interpreted as silence.
        let main = Self.read(device, Self.address(Self.mainVolume, scope: scope), Float32.nan)
        let level = main.isFinite ? main : Self.read(device, Self.address(kAudioDevicePropertyVolumeScalar, scope: scope), Float32(1))
        let muted = Self.read(device, Self.address(kAudioDevicePropertyMute, scope: scope), UInt32(0))
        return OutputVolume(level: level, muted: muted != 0)
    }

    private static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        let value = read(device, address(selector), Unmanaged<CFString>?.none)
        return value?.takeRetainedValue() as String?
    }

    private static func name(of device: AudioObjectID) -> String {
        string(device, kAudioObjectPropertyName) ?? L("Audio device")
    }

    private static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let type = read(device, address(kAudioDevicePropertyTransportType), UInt32(0))
        return type == kAudioDeviceTransportTypeBluetooth || type == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func symbol(for device: AudioObjectID, name title: String) -> String {
        let name = title.lowercased()
        switch read(device, Self.address(kAudioDevicePropertyTransportType), UInt32(0)) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            if name.contains("airpods max") { return "airpodsmax" }
            if name.contains("airpods pro") { return "airpodspro" }
            if name.contains("airpods") { return "airpods" }
            return "headphones"
        case kAudioDeviceTransportTypeBuiltIn:
            return name.contains("headphone") ? "headphones" : "laptopcomputer"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt:
            return "display"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        default:
            return "hifispeaker.fill"
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<Value>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ fallback: Value) -> Value {
        var address = address
        var size = UInt32(MemoryLayout<Value>.size)
        var value = fallback
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : fallback
    }
}
