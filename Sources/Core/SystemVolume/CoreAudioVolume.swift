import CoreAudio
import Foundation

struct VolumeDevice: Equatable, Sendable {
    let uid: String
    let name: String?
}

protocol VolumeControlling: AnyObject {
    func defaultOutputDevice() -> VolumeDevice?
    func readVolume(_ device: VolumeDevice) -> Float?
    func writeVolume(_ device: VolumeDevice, _ value: Float) -> Bool
    func deviceExists(uid: String) -> Bool
}

/// Real output-volume control via CoreAudio (kAudioDevicePropertyVolumeScalar). No osascript,
/// no Automation permission, no process spawn.
final class CoreAudioVolume: VolumeControlling {
    func defaultOutputDevice() -> VolumeDevice? {
        guard let id: AudioDeviceID = CoreAudioProperty.get(
            AudioObjectID(kAudioObjectSystemObject),
            CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice),
            initial: AudioDeviceID(0)
        ), id != 0, let uid = AudioDevices.deviceUID(id) else { return nil }
        return VolumeDevice(uid: uid, name: AudioDevices.deviceName(id))
    }

    private func deviceID(uid: String) -> AudioDeviceID? {
        AudioDevices.allDeviceIDs().first { AudioDevices.deviceUID($0) == uid }
    }

    private func outputAddress(_ selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        CoreAudioProperty.address(selector, scope: kAudioDevicePropertyScopeOutput, element: element)
    }

    private func readScalar(_ id: AudioDeviceID, element: AudioObjectPropertyElement) -> Float? {
        CoreAudioProperty.get(id, outputAddress(kAudioDevicePropertyVolumeScalar, element: element), initial: Float(0))
    }

    private func isSettable(_ id: AudioDeviceID, address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(id, &addr, &settable)
        return status == noErr && settable.boolValue
    }

    private func setScalar(_ id: AudioDeviceID, element: AudioObjectPropertyElement, value: Float) -> Bool {
        var addr = outputAddress(kAudioDevicePropertyVolumeScalar, element: element)
        var v = value
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float>.size), &v)
        return status == noErr
    }

    func readVolume(_ device: VolumeDevice) -> Float? {
        guard let id = deviceID(uid: device.uid) else { return nil }
        // Muted device counts as 0 (ducking is a no-op).
        if let muted: UInt32 = CoreAudioProperty.get(
            id,
            outputAddress(kAudioDevicePropertyMute, element: kAudioObjectPropertyElementMain),
            initial: UInt32(0)
        ), muted != 0 {
            return 0
        }
        if let main = readScalar(id, element: kAudioObjectPropertyElementMain) {
            return main
        }
        let left = readScalar(id, element: 1)
        let right = readScalar(id, element: 2)
        if let left, let right { return (left + right) / 2 }
        return left ?? right
    }

    func writeVolume(_ device: VolumeDevice, _ value: Float) -> Bool {
        guard let id = deviceID(uid: device.uid) else { return false }
        let clamped = max(0, min(1, value))
        let mainAddress = outputAddress(kAudioDevicePropertyVolumeScalar, element: kAudioObjectPropertyElementMain)
        var wrote = false
        if isSettable(id, address: mainAddress) {
            wrote = setScalar(id, element: kAudioObjectPropertyElementMain, value: clamped)
        }
        // Keep per-channel scalars in sync where they exist and are settable.
        for channel: AudioObjectPropertyElement in [1, 2] {
            let addr = outputAddress(kAudioDevicePropertyVolumeScalar, element: channel)
            if isSettable(id, address: addr) {
                let ok = setScalar(id, element: channel, value: clamped)
                wrote = wrote || ok
            }
        }
        return wrote
    }

    func deviceExists(uid: String) -> Bool {
        deviceID(uid: uid) != nil
    }
}
