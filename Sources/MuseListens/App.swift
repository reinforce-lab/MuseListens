import SwiftUI
import AppKit

@main
struct MuseListensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var monitor: Monitor
    @StateObject private var ducking: DuckingManager

    init() {
        // コマンドライン用途（--analyze / --export / --labels）はここで処理して終了する
        if CLI.handle(CommandLine.arguments) { exit(0) }
        let m = Monitor()
        let d = DuckingManager()
        m.ducking = d
        _monitor = StateObject(wrappedValue: m)
        _ducking = StateObject(wrappedValue: d)
        AppDelegate.ducking = d
        AppDelegate.monitor = m
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(monitor: monitor, ducking: ducking)
        } label: {
            MenuBarLabel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var monitor: Monitor?
    @MainActor static var ducking: DuckingManager?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            Self.ducking?.shutdown()  // 下げていたら元の音量に戻す
            Self.monitor?.shutdown()
        }
    }
}
