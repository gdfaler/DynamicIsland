import Foundation
import CoreAudio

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
    var onVolume: ((IslandAlert.Kind) -> Void)?

    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var attached: Set<AudioObjectID> = []
    private var last: (level: Float32, muted: Bool)?
    /// When the device changes the volume "changes" on its own — don't show that event.
    private var quietUntil = Date.distantPast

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
        guard current != kAudioObjectUnknown, current != device else { return }
        device = current
        // Listeners on previous devices aren't removed — their events are filtered out by comparing to the current device.
        if attached.insert(current).inserted {
            for selector in [Self.mainVolume, kAudioDevicePropertyMute] {
                var address = Self.address(selector, scope: kAudioDevicePropertyScopeOutput)
                guard AudioObjectHasProperty(current, &address) else { continue }
                AudioObjectAddPropertyListenerBlock(current, &address, .main) { [weak self] _, _ in
                    self?.volumeChanged(on: current)
                }
            }
        }
        last = volume()
        guard announce else { return }
        quietUntil = Date().addingTimeInterval(1)
        let title = Self.name(of: current)
        onOutputChange?()
        devices.selected(Output(id: current, uid: Self.string(current, kAudioDevicePropertyDeviceUID) ?? "",
                                name: title, symbol: Self.symbol(for: current, name: title),
                                isBluetooth: Self.isBluetooth(current)))
    }

    private func volumeChanged(on source: AudioObjectID) {
        guard source == device else { return }
        let new = volume()
        guard new.level != last?.level || new.muted != last?.muted else { return }
        last = new
        guard Date() > quietUntil else { return }
        onVolume?(.volume(level: Double(new.level), muted: new.muted || new.level == 0))
    }

    private func volume() -> (level: Float32, muted: Bool) {
        let level = Self.read(device, Self.address(Self.mainVolume, scope: kAudioDevicePropertyScopeOutput), Float32(0))
        let muted = Self.read(device, Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput), UInt32(0))
        return (level, muted != 0)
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
