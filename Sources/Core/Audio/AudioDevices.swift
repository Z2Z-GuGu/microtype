import CoreAudio
import Foundation

enum CoreAudioProperty {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func get<T>(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress, initial: T) -> T? {
        var addr = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, UnsafeMutableRawPointer(pointer))
        }
        return status == noErr ? value : nil
    }

    static func getString(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var addr = address
        var value: CFString? = nil
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, UnsafeMutableRawPointer(pointer))
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    static func getArray<T>(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress, of type: T.Type) -> [T] {
        var addr = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, raw) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let typed = raw.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: count))
    }
}

struct AudioInputDeviceInfo: Equatable, Sendable {
    let uid: String
    let name: String
}

/// One entry in the settings window's input-device popup (title shown, UID written to config).
struct InputDeviceChoice: Equatable, Sendable {
    let title: String
    let uid: String
}

/// Pure mapping from CoreAudio input devices to dropdown items, including a "system default"
/// choice (empty UID) and a fallback entry when the configured device is currently unplugged.
enum InputDeviceMenu {
    static let defaultTitle = "系统默认（自动选择）"

    static func choices(devices: [AudioInputDeviceInfo], selectedUID: String) -> [InputDeviceChoice] {
        var result: [InputDeviceChoice] = [InputDeviceChoice(title: defaultTitle, uid: "")]
        var titleCounts: [String: Int] = [:]
        for device in devices where !device.uid.isEmpty {
            titleCounts[device.name, default: 0] += 1
        }
        for device in devices where !device.uid.isEmpty {
            var title = device.name
            if (titleCounts[device.name] ?? 0) > 1 {
                title += " (\(device.uid))"
            }
            result.append(InputDeviceChoice(title: title, uid: device.uid))
        }
        let trimmed = selectedUID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !result.contains(where: { $0.uid == trimmed }) {
            result.append(InputDeviceChoice(title: "\(trimmed)（当前不可用）", uid: trimmed))
        }
        return result
    }

    static func selectedIndex(choices: [InputDeviceChoice], uid: String) -> Int {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        return choices.firstIndex(where: { $0.uid == trimmed }) ?? 0
    }
}

enum AudioDevices {
    static func defaultInputDeviceID() -> AudioDeviceID? {
        CoreAudioProperty.get(
            AudioObjectID(kAudioObjectSystemObject),
            CoreAudioProperty.address(kAudioHardwarePropertyDefaultInputDevice),
            initial: AudioDeviceID(0)
        ).flatMap { $0 == 0 ? nil : $0 }
    }

    static func allDeviceIDs() -> [AudioDeviceID] {
        CoreAudioProperty.getArray(
            AudioObjectID(kAudioObjectSystemObject),
            CoreAudioProperty.address(kAudioHardwarePropertyDevices),
            of: AudioDeviceID.self
        )
    }

    static func deviceUID(_ id: AudioDeviceID) -> String? {
        CoreAudioProperty.getString(id, CoreAudioProperty.address(kAudioDevicePropertyDeviceUID))
    }

    static func deviceName(_ id: AudioDeviceID) -> String? {
        CoreAudioProperty.getString(id, CoreAudioProperty.address(kAudioObjectPropertyName))
    }

    static func hasInputStreams(_ id: AudioDeviceID) -> Bool {
        let address = CoreAudioProperty.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var addr = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }

    static func listInputDevices() -> [AudioInputDeviceInfo] {
        var result: [AudioInputDeviceInfo] = []
        for id in allDeviceIDs() where hasInputStreams(id) {
            guard let uid = deviceUID(id) else { continue }
            result.append(AudioInputDeviceInfo(uid: uid, name: deviceName(id) ?? uid))
        }
        return result
    }

    static func inputDeviceID(uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return defaultInputDeviceID() }
        return allDeviceIDs().first { deviceUID($0) == uid }
    }

    static func nominalSampleRate(_ id: AudioDeviceID) -> Double? {
        let rate = CoreAudioProperty.get(
            id,
            CoreAudioProperty.address(kAudioDevicePropertyNominalSampleRate),
            initial: Float64(0)
        )
        guard let rate, rate > 0 else { return nil }
        return rate
    }

    static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var addr = CoreAudioProperty.address(kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// Resolved input format for a HAL capture unit. The HAL input unit reports the real hardware
/// format on `kAudioUnitScope_Input` bus 1; the default format on the client (output) side of that
/// bus is canonical 44.1 kHz stereo, and using that against a Bluetooth device (e.g. 24 kHz mono)
/// makes `AudioUnitRender` fail with `paramErr` so every recording ends up empty.
struct AudioCaptureFormat: Equatable, Sendable {
    let sampleRate: Double
    let channelCount: Int

    static func resolve(
        hardwareRate: Double,
        hardwareChannels: Int,
        fallbackRate: Double?,
        fallbackChannels: Int
    ) -> AudioCaptureFormat? {
        var rate = hardwareRate
        if !(rate > 0) || !rate.isFinite {
            rate = fallbackRate ?? 0
        }
        guard rate > 0, rate.isFinite else { return nil }
        var channels = hardwareChannels
        if channels <= 0 { channels = fallbackChannels }
        guard channels > 0 else { return nil }
        return AudioCaptureFormat(sampleRate: rate, channelCount: min(channels, 16))
    }
}
