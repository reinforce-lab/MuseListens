import Foundation
import CoreGraphics
import OSLog

/// システム全体のキーイベントを、読み取り専用で監視する（CGEventTap, listenOnly）。
/// 「入力監視」の許可が要る。キーの内容は保存も送信もせず、設定したキーの押下・解放だけを見る。
@MainActor
final class KeyMonitor {
    enum Permission: String { case granted, notGranted = "not_granted" }

    private let logger = Logger(subsystem: Config.subsystem, category: "Ducking")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var key: TriggerKey
    private var isDown = false
    var onChange: ((Bool) -> Void)?

    init(key: TriggerKey) { self.key = key }

    static var permission: Permission { CGPreflightListenEventAccess() ? .granted : .notGranted }

    /// 許可を求める（初回だけシステムの確認が出る）。
    @discardableResult
    static func requestPermission() -> Bool { CGRequestListenEventAccess() }

    func setKey(_ k: TriggerKey) {
        key = k
        isDown = false
    }

    var isRunning: Bool { tap != nil }

    /// 許可があれば監視を始める。許可が無ければ false。
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard Self.permission == .granted else { return false }
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: CGEventMask(mask), callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<KeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags.rawValue
            let rep = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            MainActor.assumeIsolated { me.handle(type, code: code, flags: flags, isRepeat: rep) }
            return Unmanaged.passUnretained(event)
        }, userInfo: refcon) else {
            logger.error("event tap could not be created")
            return false
        }
        self.tap = tap
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        source = src
        CGEvent.tapEnable(tap: tap, enable: true)
        logger.info("key monitor started: \(self.key.name, privacy: .public)")
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tap = nil; source = nil; isDown = false
    }

    private func handle(_ type: CGEventType, code: Int64, flags: UInt64, isRepeat: Bool) {
        let kind: TriggerKey.EventKind
        switch type {
        case .flagsChanged: kind = .flagsChanged
        case .keyDown: kind = .keyDown
        case .keyUp: kind = .keyUp
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // システムに止められたら付け直す
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        default: return
        }
        guard let down = key.interpret(kind, keyCode: code, flags: flags, isRepeat: isRepeat), down != isDown else { return }
        isDown = down
        onChange?(down)
    }
}
