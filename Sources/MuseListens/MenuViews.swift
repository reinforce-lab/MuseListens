import SwiftUI
import AppKit

struct MenuBarLabel: View {
    @ObservedObject var monitor: Monitor

    var body: some View {
        let r = monitor.current
        let cls = r.flatMap { SoundClass(rawValue: $0.dominantClass) }
        let alert = monitor.recentEvents.first.map { Date().timeIntervalSince($0.end) < 60 } ?? false
        HStack(spacing: 2) {
            Image(systemName: alert ? "exclamationmark.triangle.fill" : (cls?.symbol ?? "ear"))
            Text(r.map { String(format: "%.0f", $0.overallDB) } ?? "--")
                .monospacedDigit()
        }
    }
}

struct MenuContentView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var bgm: BGMController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            levels
            Divider()
            events
            Divider()
            actions
        }
        .padding(12)
        .frame(width: 320)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("MuseListens").font(.headline)
                Spacer()
                if let r = monitor.current {
                    Text(label(for: r.dominantClass)).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text(monitor.statusMessage).font(.caption).foregroundStyle(.secondary)
            Text(monitor.classMapStatus).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var levels: some View {
        let r = monitor.current
        return VStack(alignment: .leading, spacing: 4) {
            row("全体", r?.overallDB, bold: true)
            row("ピーク", r?.peakDB)
            ForEach(SoundClass.allCases, id: \.self) { c in
                row(c.displayName, r?.classDB[c], symbol: c.symbol)
            }
            if let r, !r.topLabel.isEmpty {
                Text("分類器: \(r.topLabel) (\(String(format: "%.2f", r.topLabelConfidence)))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ name: String, _ v: Double?, bold: Bool = false, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol ?? "speaker.wave.2").frame(width: 16).foregroundStyle(.secondary)
            Text(name).frame(width: 70, alignment: .leading)
            ProgressView(value: min(1, max(0, ((v ?? 20) - 30) / 60)))
                .tint(color(for: v))
            Text(v.map { String(format: "%.0f", $0) } ?? "—")
                .monospacedDigit().frame(width: 28, alignment: .trailing)
                .fontWeight(bold ? .semibold : .regular)
        }
        .font(.callout)
    }

    private var events: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("直近のイベント").font(.subheadline).bold()
            if monitor.recentEvents.isEmpty {
                Text("なし").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(monitor.recentEvents.prefix(8)) { e in
                    HStack(spacing: 6) {
                        Image(systemName: e.soundClass.symbol).frame(width: 16)
                        Text(TimeFormat.clock.string(from: e.start)).monospacedDigit()
                        Text(e.soundClass.displayName)
                        Spacer()
                        Text(String(format: "最大%.0f / %.0fs", e.maxDB, e.duration)).monospacedDigit()
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("ログイン時に起動", isOn: $monitor.launchAtLogin).font(.callout)
            HStack {
                Button("BGM プレイヤー") { bgm.showPlayer() }
                Text(bgmText).font(.caption).foregroundStyle(.secondary)
            }
            .font(.callout)
            HStack {
                Button("今日のCSVを書き出す") {
                    if let url = monitor.exportToday() {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                Button("対応表") {
                    ClassMap.shared.loadOrInstall()
                    NSWorkspace.shared.activateFileViewerSelecting([ClassMap.fileURL])
                }
                Button("データフォルダ") {
                    try? FileManager.default.createDirectory(at: Config.exportDirectory, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(Config.baseDirectory)
                }
                Spacer()
                Button("終了") { NSApp.terminate(nil) }
            }
            .font(.callout)
        }
    }

    private var bgmText: String {
        switch bgm.playerState {
        case .notLoaded: return ""
        case .noMedia: return "番組を選んでください"
        case .playing: return "再生中"
        case .paused: return "一時停止中"
        case .ducked: return "ダッキング中"
        }
    }

    private func label(for dominant: String) -> String {
        SoundClass(rawValue: dominant)?.displayName ?? (dominant == "silence" ? "静か" : dominant)
    }

    private func color(for v: Double?) -> Color {
        guard let v else { return .gray }
        if v >= 70 { return .red }
        if v >= 55 { return .orange }
        return .green
    }
}
