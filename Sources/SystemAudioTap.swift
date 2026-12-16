import AppKit
import Combine
import CoreAudio
import Foundation

/// Core Audio owns the callback buffers. Keep only the most recent FFT window
/// and never wait on the analysis thread or post UI work from that callback.
final class TapSamples {
    static let count = 1024
    private let lock = NSLock()
    private var storage = [Float](repeating: 0, count: count)
    private var next = 0
    private var filled = 0
    private var changed = false

    func receive(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let bytes = first.mData else { return }
        let stride = Int(first.mNumberChannels)
        guard stride == 1 || stride == 2 else { return }
        let left = bytes.assumingMemoryBound(to: Float.self)
        var right = stride == 2 ? left.advanced(by: 1) : left
        var frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / stride
        if stride == 1, list.count > 1 {
            let second = list[1]
            guard second.mNumberChannels == 1, let other = second.mData else { return }
            right = other.assumingMemoryBound(to: Float.self)
            frames = min(frames, Int(second.mDataByteSize) / MemoryLayout<Float>.size)
        }
        guard frames > 0, lock.try() else { return }
        defer { lock.unlock() }
        let length = min(frames, Self.count)
        for i in (frames - length)..<frames {
            let sample = (left[i * stride] + right[i * stride]) * 0.5
            storage[next] = sample.isFinite ? sample : 0
            next = (next + 1) % Self.count
        }
        filled = min(Self.count, filled + length)
        changed = true
    }

    /// Called on the analysis queue. The callback never shares mutable storage
    /// with the FFT, even when an input block straddles the end of the ring.
    func copyWindow(into frame: inout [Float]) -> Bool {
        guard frame.count == Self.count else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard changed, filled == Self.count else { return false }
        for i in 0..<Self.count { frame[i] = storage[(next + i) % Self.count] }
        changed = false
        return true
    }
}

struct TapFailure: Error {
    let status: OSStatus
}

protocol AudioTapInput: AnyObject {
    func start(into samples: TapSamples, isCurrent: () -> Bool) throws -> Float
    func stop()
}

/// Resolve only the selected player's audio objects. The list can change when a
/// browser restarts its audio service, even while the same track keeps playing.
@available(macOS 14.2, *)
enum PlayerAudioProcesses {
    private static let queue = DispatchQueue(label: "island.audio.processes", qos: .userInitiated)
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func watch(_ player: String) -> AnyPublisher<[AudioObjectID], Never> {
        Deferred {
            let changes = PassthroughSubject<Void, Never>()
            let listener: AudioObjectPropertyListenerBlock = { _, _ in changes.send(()) }
            var property = address(kAudioHardwarePropertyProcessObjectList)
            let registered = AudioObjectAddPropertyListenerBlock(system, &property, queue, listener) == noErr
            var retry: DispatchWorkItem?
            var misses = 0
            return changes.prepend(())
                .map { [weak changes] _ -> [AudioObjectID] in
                    retry?.cancel()
                    let ids = resolve(player)
                    // HAL may announce an object before its helper's identity is
                    // available. In normal operation only listen for changes.
                    if registered && ids?.isEmpty == false { misses = 0 }
                    if !registered || ids == nil || (ids == [] && misses < 3) {
                        let item = DispatchWorkItem { changes?.send(()) }
                        let delay = [0.25, 1, 3, 5][min(misses, 3)]
                        misses += 1
                        retry = item
                        queue.asyncAfter(deadline: .now() + delay, execute: item)
                    }
                    return ids ?? []
                }
                .handleEvents(receiveCancel: {
                    retry?.cancel()
                    if registered { AudioObjectRemovePropertyListenerBlock(system, &property, queue, listener) }
                })
        }
        .subscribe(on: queue)
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher()
    }

    static func resolve(_ player: String) -> [AudioObjectID]? {
        var property = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        guard size >= stride else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        let result = ids.withUnsafeMutableBytes { bytes -> OSStatus in
            size = UInt32(bytes.count)
            return AudioObjectGetPropertyData(system, &property, 0, nil, &size, bytes.baseAddress!)
        }
        guard result == noErr else { return nil }
        return ids.prefix(Int(size) / stride).filter { id in
            guard id != kAudioObjectUnknown else { return false }
            var bundleProperty = address(kAudioProcessPropertyBundleID)
            var bundle: Unmanaged<CFString>?
            var length = UInt32(MemoryLayout.size(ofValue: bundle))
            guard AudioObjectGetPropertyData(id, &bundleProperty, 0, nil, &length, &bundle) == noErr,
                  let identifier = bundle?.takeRetainedValue() as String? else { return false }
            if identifier == player { return true }
            guard identifier == "com.apple.WebKit.GPU" || identifier.hasPrefix(player + ".helper") else {
                return false
            }
            var pidProperty = address(kAudioProcessPropertyPID)
            var pid = pid_t(0)
            length = UInt32(MemoryLayout.size(ofValue: pid))
            guard AudioObjectGetPropertyData(id, &pidProperty, 0, nil, &length, &pid) == noErr,
                  pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return false }
            let owners = NSRunningApplication.runningApplications(withBundleIdentifier: player)
            return owners.contains { owner in
                ownsHelper(player: player, bundle: identifier, name: app.localizedName,
                           executable: app.executableURL, playerURL: owner.bundleURL)
            }
        }.sorted()
    }

    static func ownsHelper(player: String, bundle: String, name: String?,
                           executable: URL?, playerURL: URL?) -> Bool {
        // WebKit GPU services are shared by many apps and are launched by launchd.
        // Match the full system-provided Safari service name, never WebKit alone.
        if bundle == "com.apple.WebKit.GPU" {
            return player == "com.apple.Safari" &&
                (name == "Safari Graphics and Media" || name == "Графика и медиафайлы (Safari)")
        }
        guard bundle.hasPrefix(player + ".helper"), let executable, let playerURL else { return false }
        return executable.resolvingSymlinksInPath().path.hasPrefix(playerURL.resolvingSymlinksInPath().path + "/Contents/")
    }
}

/// An input-only private aggregate containing a player-specific tap. No physical
/// subdevice, microphone, speaker routing or volume changes are needed.
@available(macOS 14.2, *)
final class SystemAudioTap: AudioTapInput {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioDeviceIOProcID?
    private var started = false
    private let processes: [AudioObjectID]

    init(processes: [AudioObjectID]) {
        self.processes = processes
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw TapFailure(status: status) }
    }

    static func description(including processes: [AudioObjectID]) -> CATapDescription? {
        guard !processes.isEmpty, !processes.contains(kAudioObjectUnknown) else { return nil }
        let tap = CATapDescription(stereoMixdownOfProcesses: processes)
        tap.name = "DynamicIsland Visualizer"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted
        return tap
    }

    static func composition(for tap: CATapDescription) -> [String: Any] {
        let source: [String: Any] = [kAudioSubTapUIDKey: tap.uuid.uuidString,
                                     kAudioSubTapDriftCompensationKey: true]
        return [
            kAudioAggregateDeviceNameKey: tap.name,
            kAudioAggregateDeviceUIDKey: "DynamicIsland." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [source]
        ]
    }

    func start(into samples: TapSamples, isCurrent: () -> Bool) throws -> Float {
        // Stop also cleans up a partially constructed graph, in reverse order.
        defer { if !started { stop() } }
        guard let description = Self.description(including: processes) else {
            throw TapFailure(status: kAudioHardwareBadObjectError)
        }
        guard isCurrent() else { throw CancellationError() }
        try Self.check(AudioHardwareCreateProcessTap(description, &tap))
        let config = Self.composition(for: description)
        try Self.check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device))

        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamFormat,
                                                mScope: kAudioDevicePropertyScopeInput,
                                                mElement: kAudioObjectPropertyElementMain)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        try Self.check(AudioObjectGetPropertyData(device, &address, 0, nil, &size, &format))
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate.isFinite, format.mSampleRate > 0 else {
            throw TapFailure(status: kAudioDeviceUnsupportedFormatError)
        }

        try Self.check(AudioDeviceCreateIOProcIDWithBlock(&io, device, nil) { _, input, _, _, _ in
            samples.receive(input)
        })
        guard let io else { throw TapFailure(status: kAudioHardwareUnspecifiedError) }
        // Device creation can outlast a pause or a player switch.
        guard isCurrent() else { throw CancellationError() }
        try Self.check(AudioDeviceStart(device, io))
        started = true
        return Float(format.mSampleRate)
    }

    func stop() {
        if let io {
            if started { AudioDeviceStop(device, io) }
            started = false
            AudioDeviceDestroyIOProcID(device, io)
            self.io = nil
        }
        if device != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(device)
            device = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }
}
