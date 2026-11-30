import Foundation
import CoreAudio

/// CoreAudio のデバイス一覧を引く薄いラッパー。
enum AudioDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// 既定の入力デバイス。無ければ nil（kAudioObjectUnknown は「無い」として扱う）。
    static func defaultInputDevice() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
        return validID(status: status, id: id)
    }

    /// 取得結果の正当性チェック。エラーでなくても kAudioObjectUnknown が返ることがある
    /// （消えたデバイスの UID を引いた時など）。それを「引けた」と誤認すると、無音の死んだストリームを開いてしまう。
    static func validID(status: OSStatus, id: AudioObjectID) -> AudioObjectID? {
        status == noErr && id != AudioObjectID(kAudioObjectUnknown) ? id : nil
    }

    /// UID からデバイスを引く。`translate` はテスト用の差し替え口。
    static func device(forUID uid: String,
                       translate: (String) -> (OSStatus, AudioObjectID) = translateUID) -> AudioObjectID? {
        let (status, id) = translate(uid)
        return validID(status: status, id: id)
    }

    static func translateUID(_ uid: String) -> (OSStatus, AudioObjectID) {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) { p in
            AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<CFString>.size), p, &size, &id)
        }
        return (status, id)
    }

    static func allDevices() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { $0 != AudioObjectID(kAudioObjectUnknown) }
    }

    static func uid(of id: AudioObjectID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }
    static func name(of id: AudioObjectID) -> String? { string(id, kAudioObjectPropertyName) }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }

    static func isAlive(_ id: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyDeviceIsAlive)
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &alive) == noErr && alive != 0
    }

    static func inputChannelCount(_ id: AudioObjectID) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// 今の見え方。`lastUsedUID` は最後に使えていたデバイス（一覧にまだあるかを記録するため）。
    static func snapshot(lastUsedUID: String?) -> DeviceSnapshot {
        let listed: Bool? = lastUsedUID.map { uid in
            guard let id = device(forUID: uid) else { return false }
            return allDevices().contains(id)
        }
        guard let id = defaultInputDevice() else {
            return DeviceSnapshot(uid: nil, name: nil, usable: false, lastUsedListed: listed)
        }
        let usable = allDevices().contains(id) && isAlive(id) && inputChannelCount(id) > 0
        return DeviceSnapshot(uid: uid(of: id), name: name(of: id), usable: usable, lastUsedListed: listed)
    }

    /// デバイス一覧と既定の入力の変更を受ける。戻り値は解除用。
    static func observeChanges(queue: DispatchQueue, _ handler: @escaping () -> Void) -> () -> Void {
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]
        let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
        for s in selectors {
            var addr = address(s)
            AudioObjectAddPropertyListenerBlock(system, &addr, queue, block)
        }
        return {
            for s in selectors {
                var addr = address(s)
                AudioObjectRemovePropertyListenerBlock(system, &addr, queue, block)
            }
        }
    }
}
