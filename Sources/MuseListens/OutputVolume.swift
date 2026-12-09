import Foundation
import CoreAudio
import AudioToolbox

/// システムの出力音量（既定の出力デバイスの仮想メイン音量、0〜1）を読み書きする（#10）。
/// この値は macOS が聞こえ方に合わせた目盛りにしているので、値を直線的に動かせば、耳にもなめらかに変わる。
enum OutputVolume {
    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return AudioDevices.validID(status: status, id: id)
    }

    private static var mainVolume: AudioObjectPropertyAddress {
        address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    }

    /// 音量を変えられるデバイスか
    static func isSettable(_ id: AudioObjectID) -> Bool {
        var addr = mainVolume
        guard AudioObjectHasProperty(id, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
    }

    static func get(_ id: AudioObjectID) -> Double? {
        var addr = mainVolume
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr else { return nil }
        return Double(v)
    }

    @discardableResult
    static func set(_ id: AudioObjectID, _ value: Double) -> Bool {
        var addr = mainVolume
        var v = Float32(min(1, max(0, value)))
        return AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    /// フェードの各段の値（直線）。`interval` 秒ごとに1段。最後は必ず `to`。
    static func ramp(from: Double, to: Double, duration: TimeInterval, interval: TimeInterval = 0.03) -> [Double] {
        guard duration > 0, interval > 0 else { return [to] }
        let n = max(1, Int((duration / interval).rounded()))
        return (1...n).map { from + (to - from) * Double($0) / Double(n) }
    }

    /// 本人が音量を変えたか（こちらが最後に書いて読み直した値から、許容幅を超えて違うか）
    static func userAdjusted(current: Double, expected: Double, tolerance: Double = 0.03) -> Bool {
        abs(current - expected) > tolerance
    }
}

/// 下げている最中にアプリが落ちても、次の起動で元の音量に戻せるように残す記録（`ducking-restore.json`）。
struct DuckingRestoreRecord: Codable, Equatable {
    var active: Bool
    var device_uid: String?
    var original_volume: Double
    var ducked_volume: Double
    var at: String

    static var fileURL: URL { Config.baseDirectory.appendingPathComponent("ducking-restore.json") }

    static func load(from url: URL = fileURL) -> DuckingRestoreRecord? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DuckingRestoreRecord.self, from: d)
    }

    func save(to url: URL = fileURL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: url, options: .atomic)
    }

    /// 起動時に戻すべきか: 下げたまま終わっていて、同じデバイスで、今の音量が下げた値のまま（本人が触っていない）
    func shouldRestore(currentUID: String?, currentVolume: Double) -> Bool {
        active && device_uid == currentUID && !OutputVolume.userAdjusted(current: currentVolume, expected: ducked_volume)
    }
}
