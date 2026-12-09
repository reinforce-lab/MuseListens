import Foundation
import AppKit
import WebKit
import OSLog

/// NHK 聞き逃しのページを WKWebView で開き、ページ内のメディア要素を JS で操作する（Issue #8）。
///
/// このファイルだけが外部のページを読む。読むのは本人が設定した NHK のページだけで（`BGMSettings.isAllowedHost`）、
/// 記録したデータをページへ渡すことはしない。
@MainActor
final class BGMPlayer: NSObject, WKNavigationDelegate, WKUIDelegate {
    struct MediaState: Equatable {
        var found = false
        var paused = true
        var position: Double = 0
        var duration: Double = 0
        var volume: Double = 1
        var source = ""
        var via = ""      // 要素をどう見つけたか: frames / hook
        var episode = ""  // 番組名（プレイヤー iframe の data-aa から）
    }

    private let logger = Logger(subsystem: Config.subsystem, category: "BGM")
    let webView: WKWebView
    private(set) var state = MediaState()
    var onState: ((MediaState) -> Void)?

    /// 全フレームの最初に入れる: どこで作られたメディア要素も拾えるよう play() を包む（見つからない時の予備）。
    static let hookScript = """
    (function(){
      if (window.__museBGMHook) return;
      const media = [];
      window.__museBGMHook = { media };
      const orig = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function(){ if (!media.includes(this)) media.push(this); return orig.apply(this, arguments); };
    })();
    """

    /// メインフレームに入れる操作用の関数群。
    static let controlScript = """
    (function(){
      if (window.__museBGM) return;
      function frames(w, out) {
        out.push(w);
        for (const f of w.document.querySelectorAll('iframe')) {
          try { if (f.contentWindow && f.contentWindow.document) frames(f.contentWindow, out); } catch (e) {}
        }
        return out;
      }
      function find() {
        // 基本: 2段の iframe（#playerifr → 再生用 iframe）をたどる。構成が違っても辿れるよう、同一オリジンの iframe を全部見る
        const all = frames(window, []);
        const pick = (list) => list.find(m => !m.paused) || list.find(m => m.currentSrc) || list[0];
        let els = [];
        for (const w of all) els.push(...w.document.querySelectorAll('video,audio'));
        let m = pick(els);
        if (m) return { m, via: 'frames' };
        // 予備: play() のフックで拾った要素
        els = [];
        for (const w of all) if (w.__museBGMHook) els.push(...w.__museBGMHook.media);
        m = pick(els);
        return m ? { m, via: 'hook' } : null;
      }
      function episode() {
        const f = document.querySelector('#playerifr');
        const aa = f && f.getAttribute('data-aa') || '';
        return aa.split(';')[1] || '';
      }
      let fadeTimer = null;
      function fade(m, to, ms) {
        return new Promise(res => {
          if (fadeTimer) clearInterval(fadeTimer);
          const from = m.volume, steps = Math.max(1, Math.round(ms / 50)); let i = 0;
          fadeTimer = setInterval(() => {
            i++; m.volume = Math.max(0, Math.min(1, from + (to - from) * i / steps));
            if (i >= steps) { clearInterval(fadeTimer); fadeTimer = null; res(); }
          }, 50);
        });
      }
      window.__museBGM = {
        state() {
          const r = find();
          if (!r) return { found: false, episode: episode() };
          const m = r.m;
          return { found: true, paused: m.paused, position: m.currentTime || 0, duration: m.duration || 0,
                   volume: m.volume, source: (m.currentSrc || '').slice(0, 120), via: r.via, episode: episode() };
        },
        async duck(ms) {
          const r = find(); if (!r) return { ok: false, reason: 'no_media' };
          const m = r.m;
          if (m.paused) return { ok: false, reason: 'already_paused' };
          window.__museBGM.baseVolume = m.volume;
          await fade(m, 0, ms);
          m.pause();
          m.volume = window.__museBGM.baseVolume;
          return { ok: true, position: m.currentTime };
        },
        async resume(ms) {
          const r = find(); if (!r) return { ok: false, reason: 'no_media' };
          const m = r.m;
          const target = window.__museBGM.baseVolume ?? m.volume;
          m.volume = 0;
          try { await m.play(); } catch (e) { m.volume = target; return { ok: false, reason: String(e) }; }
          await fade(m, target, ms);
          return { ok: true, position: m.currentTime };
        },
        seek(t) { const r = find(); if (r) r.m.currentTime = t; return !!r; },
        async play() { const r = find(); if (!r) return false; await r.m.play(); return true; },
        pause() { const r = find(); if (r) r.m.pause(); return !!r; },
        // 番組ページの「このページで再生」を押す（n 番目の回）
        startEpisode(n) {
          const links = [...document.querySelectorAll('a')].filter(a => a.innerText.trim() === 'このページで再生');
          if (!links[n]) return false;
          links[n].click(); return true;
        }
      };
    })();
    """

    override init() {
        let cfg = WKWebViewConfiguration()
        // 再生の開始にユーザー操作を要求しない（ホストからの再開のため。スパイクで既定値もこれだったが明示する）
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.websiteDataStore = .default()
        let ucc = cfg.userContentController
        ucc.addUserScript(WKUserScript(source: Self.hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(source: Self.controlScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 720), configuration: cfg)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func open(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString), BGMSettings.isAllowedHost(url), url.scheme == "https" else { return false }
        logger.info("open page")
        webView.load(URLRequest(url: url))
        state = MediaState()
        return true
    }

    var pageURL: String? { webView.url?.absoluteString }

    // MARK: JS

    private func call(_ js: String, _ args: [String: Any] = [:]) async -> Any? {
        do { return try await webView.callAsyncJavaScript(js, arguments: args, contentWorld: .page) }
        catch {
            logger.error("js failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// ページ内のメディアの状態を読み直す。
    @discardableResult
    func refresh() async -> MediaState {
        guard let d = await call("return window.__museBGM ? window.__museBGM.state() : {found:false}") as? [String: Any] else {
            state = MediaState(); onState?(state); return state
        }
        var s = MediaState()
        s.found = d["found"] as? Bool ?? false
        s.paused = d["paused"] as? Bool ?? true
        s.position = (d["position"] as? NSNumber)?.doubleValue ?? 0
        s.duration = (d["duration"] as? NSNumber)?.doubleValue ?? 0
        s.volume = (d["volume"] as? NSNumber)?.doubleValue ?? 1
        s.source = d["source"] as? String ?? ""
        s.via = d["via"] as? String ?? ""
        s.episode = d["episode"] as? String ?? ""
        if s != state { state = s; onState?(s) }
        return s
    }

    /// フェードアウトして一時停止。止めた位置を返す（止められなければ nil）。
    func duck(fadeSeconds: Double) async -> Double? {
        let r = await call("return await window.__museBGM.duck(ms)", ["ms": fadeSeconds * 1000]) as? [String: Any]
        guard r?["ok"] as? Bool == true else {
            logger.info("duck skipped: \(String(describing: r?["reason"]), privacy: .public)")
            return nil
        }
        return (r?["position"] as? NSNumber)?.doubleValue
    }

    /// 再開してフェードイン。
    func resume(fadeSeconds: Double) async -> Bool {
        let r = await call("return await window.__museBGM.resume(ms)", ["ms": fadeSeconds * 1000]) as? [String: Any]
        if r?["ok"] as? Bool != true {
            logger.error("resume failed: \(String(describing: r?["reason"]), privacy: .public)")
        }
        return r?["ok"] as? Bool == true
    }

    func play() async { _ = await call("return await window.__museBGM.play()") }
    func pause() async { _ = await call("return window.__museBGM.pause()") }
    func seek(_ t: Double) async -> Bool { await call("return window.__museBGM.seek(t)", ["t": t]) as? Bool == true }
    func startEpisode(_ n: Int = 0) async -> Bool {
        await call("return window.__museBGM ? window.__museBGM.startEpisode(n) : false", ["n": n]) as? Bool == true
    }

    /// 再開できたかを、再生位置が進むことで確かめる。
    func positionAdvances(from p: Double, within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let s = await refresh()
            if s.found && !s.paused && s.position > p + 0.3 { return true }
        }
        return false
    }

    // MARK: ナビゲーション: NHK のページ以外へは行かない

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        if BGMSettings.isAllowedHost(a.request.url) { return .allow }
        if a.navigationType == .linkActivated, let url = a.request.url {
            NSWorkspace.shared.open(url)  // 外部リンクは普段のブラウザで開く
        }
        logger.info("blocked navigation to non-NHK host")
        return .cancel
    }

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction,
                 windowFeatures f: WKWindowFeatures) -> WKWebView? {
        // 「別ウィンドウで再生」などのポップアップは同じビューで開く
        if BGMSettings.isAllowedHost(a.request.url) { w.load(a.request) }
        return nil
    }
}
