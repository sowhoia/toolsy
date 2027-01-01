import AudioToolbox
import CoreAudio
import Foundation

/// All interaction with the HAL is serial, off the main actor. Swift can bridge the same closure to different ObjC
/// blocks on add and remove, so use a stable C function and no unretained pointer to the owner.
actor MacSound: SoundSource {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let changed = Notification.Name("ToolsyAudioPropertiesChanged")
    private static let callback: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async { NotificationCenter.default.post(name: MacSound.changed, object: nil) }
        return noErr
    }
    private var listener: NSObjectProtocol?
    private var watched: Set<AudioObjectID> = []

    func observe(_ changed: (@Sendable () -> Void)?) {
        if let listener {
            NotificationCenter.default.removeObserver(listener)
            for id in watched { listen(id, adding: false) }
            watched.removeAll()
        }
        listener = nil
        if let changed {
            listener = NotificationCenter.default.addObserver(forName: Self.changed, object: nil, queue: .main) { _ in changed() }
        }
    }

    func read() -> SoundState {
        let devices = deviceIDs()
        if listener != nil {
            let wanted = Set(devices).union([Self.system])
            for id in watched.subtracting(wanted) { listen(id, adding: false) }
            for id in wanted.subtracting(watched) { listen(id, adding: true) }
            watched = wanted
        }
        var state = SoundState(output: number(Self.system, SoundDirection.output.selection),
                               input: number(Self.system, SoundDirection.input.selection))
        for id in devices {
            guard let alive = number(id, kAudioDevicePropertyDeviceIsAlive) else {
                state.inputsComplete = false
                continue
            }
            guard alive != 0 else { continue }
            if number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, SoundDirection.output.scope) == 1 {
                state.outputs.append(device(id, .output))
            }
            let selectable = number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, SoundDirection.input.scope) == 1
            if !selectable {
                // Apps can record from non-default inputs. Only a successful zero count rules one out.
                var streams = address(kAudioDevicePropertyStreams, SoundDirection.input.scope)
                var bytes: UInt32 = 0
                guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr else {
                    state.inputsComplete = false
                    continue
                }
                guard bytes > 0 else { continue }
            }
            var input = device(id, .input)
            input.selectable = selectable
            state.inputs.append(input)
        }
        return state
    }

    private func listen(_ id: AudioObjectID, adding: Bool) {
        let addresses: [AudioObjectPropertyAddress]
        if id == Self.system {
            addresses = [address(kAudioHardwarePropertyDevices), address(SoundDirection.output.selection),
                         address(SoundDirection.input.selection)]
        } else {
            addresses = [kAudioDevicePropertyMute, kAudioDevicePropertyVolumeScalar,
                         kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyDataSource,
                         kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyStreams, kAudioObjectPropertyName].map {
                AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeWildcard,
                                           mElement: kAudioObjectPropertyElementWildcard)
            }
        }
        for var property in addresses {
            if adding { AudioObjectAddPropertyListener(id, &property, Self.callback, nil) }
            else { AudioObjectRemovePropertyListener(id, &property, Self.callback, nil) }
        }
    }

    func change(_ change: SoundChange, on direction: SoundDirection) throws {
        switch change {
        case .select(let id):
            try write(Self.system, address(direction.selection), id)
        case .level(let id, let level):
            guard let volume = volumeAddress(id, direction), level.isFinite else { throw ActionError.unavailable }
            try write(id, volume, Float32(min(1, max(0, level))))
        case .mute(let id, let muted):
            try write(id, address(kAudioDevicePropertyMute, direction.scope), UInt32(muted ? 1 : 0))
        }
    }

    private func device(_ id: AudioObjectID, _ direction: SoundDirection) -> SoundDevice {
        let scope = direction.scope
        let name = name(id) ?? direction.title
        let transport = number(id, kAudioDevicePropertyTransportType)
        let volume = volumeAddress(id, direction)
        let mute = address(kAudioDevicePropertyMute, scope)
        let level = volume.flatMap { read(id, $0, as: Float32.self) }.flatMap { $0.isFinite ? Double(min(1, max(0, $0))) : nil }
        let muted = writable(id, mute) ? read(id, mute, as: UInt32.self).map { $0 != 0 } : nil
        return SoundDevice(id: id, name: name, symbol: direction.symbol(name, transport), level: level, muted: muted)
    }

    /// The virtual main volume also covers devices with separate left and right controls, preserving the balance.
    private func volumeAddress(_ id: AudioObjectID, _ direction: SoundDirection) -> AudioObjectPropertyAddress? {
        [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar]
            .map { address($0, direction.scope) }.first { writable(id, $0) }
    }

    private func deviceIDs() -> [AudioObjectID] {
        var property = address(kAudioHardwarePropertyDevices)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(Self.system, &property, 0, nil, &bytes) == noErr,
              bytes > 0, bytes.isMultiple(of: UInt32(MemoryLayout<AudioObjectID>.stride)) else { return [] }
        var ids = Array(repeating: AudioObjectID(), count: Int(bytes) / MemoryLayout<AudioObjectID>.stride)
        let status = ids.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(Self.system, &property, 0, nil, &bytes, buffer.baseAddress!)
        }
        guard status == noErr, bytes.isMultiple(of: UInt32(MemoryLayout<AudioObjectID>.stride)),
              bytes <= ids.count * MemoryLayout<AudioObjectID>.stride else { return [] }
        return Array(ids.prefix(Int(bytes) / MemoryLayout<AudioObjectID>.stride))
    }

    private func name(_ id: AudioObjectID) -> String? {
        var property = address(kAudioObjectPropertyName)
        var bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var result: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    private func address(_ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private func writable(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
        var property = property
        var canWrite: DarwinBoolean = false
        return AudioObjectHasProperty(id, &property)
            && AudioObjectIsPropertySettable(id, &property, &canWrite) == noErr && canWrite.boolValue
    }

    private func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        read(id, address(selector, scope), as: UInt32.self)
    }

    private func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress, as: T.Type) -> T? {
        var property = property
        var bytes = UInt32(MemoryLayout<T>.size)
        return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { result in
            guard AudioObjectGetPropertyData(id, &property, 0, nil, &bytes, result.baseAddress!) == noErr,
                  bytes == MemoryLayout<T>.size else { return nil }
            return result[0]
        }
    }

    private func write<T: BitwiseCopyable>(_ id: AudioObjectID, _ property: AudioObjectPropertyAddress, _ value: T) throws {
        var property = property, value = value
        guard AudioObjectSetPropertyData(id, &property, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr else {
            throw ActionError(String(localized: "Could not adjust sound. Check the device connection."))
        }
    }
}

private extension SoundDirection {
    nonisolated var scope: AudioObjectPropertyScope {
        self == .output ? kAudioDevicePropertyScopeOutput : kAudioDevicePropertyScopeInput
    }

    nonisolated var selection: AudioObjectPropertySelector {
        self == .output ? kAudioHardwarePropertyDefaultOutputDevice : kAudioHardwarePropertyDefaultInputDevice
    }

    nonisolated func symbol(_ name: String, _ transport: UInt32?) -> String {
        if name.localizedCaseInsensitiveContains("AirPods Max") { return "airpodsmax" }
        if name.localizedCaseInsensitiveContains("AirPods Pro") { return "airpodspro" }
        if name.localizedCaseInsensitiveContains("AirPods") { return "airpods" }
        if self == .input { return "mic.fill" }
        if transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort { return "display" }
        if transport == kAudioDeviceTransportTypeAirPlay { return "airplayaudio" }
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
            || ["headphone", "headset", "наушник"].contains(where: name.localizedCaseInsensitiveContains) { return "headphones" }
        return "speaker.wave.2.fill"
    }
}
