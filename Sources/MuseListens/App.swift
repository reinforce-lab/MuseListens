import SwiftUI
import AppKit

@main
struct MuseListensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var monitor: Monitor
    @StateObject private var bgm: BGMController

    init() {
        // コマンドライン用途（--analyze / --export / --labels）はここで処理して終了する
        if CLI.handle(CommandLine.arguments) { exit(0) }
        let m = Monitor()
        let b = BGMController()
        m.bgm = b
        _monitor = StateObject(wrappedValue: m)
        _bgm = StateObject(wrappedValue: b)
        AppDelegate.monitor = m
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(monitor: monitor, bgm: bgm)
        } label: {
            MenuBarLabel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var monitor: Monitor?

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.monitor?.shutdown() }
    }
}
