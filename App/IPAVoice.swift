import AVFoundation
import SwiftUI
import WebKit

// Observe the preference once at the root, even for thousands of result rows.
enum IPAPlayback: EnvironmentKey {
    static let preferenceKey = "ipaPlaybackEnabled"
    static let defaultValue = true

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? defaultValue
    }
}

extension EnvironmentValues {
    var ipaPlaybackEnabled: Bool {
        get { self[IPAPlayback.self] }
        set { self[IPAPlayback.self] = newValue }
    }
}

struct IPARequest: Hashable, Codable {
    var ipa: String
    var table = ""
    var tones = ""
    var preferred = ""
    // One button targets one selected reconstruction, even if several
    // authors give the same form. Unselected composite records stay intact.
    var oncePerReading: Bool { !preferred.isEmpty }

    // Analytical tools have already converted source spellings into IPA,
    // but may still use the original point's tone numbers.
    static func analyzed(_ ipa: String, table: TablePackage?) -> Self {
        var value = Self(ipa)
        value.tones = table?.metadata?["聲調"] ?? ""
        return value
    }

    init(_ raw: String, table: TablePackage? = nil, preferred: String = "") {
        ipa = raw
        self.table = table?.name ?? ""
        tones = table?.metadata?["聲調"] ?? ""
        self.preferred = preferred
    }
}

/// The bundled worker runs the upstream table reader, IPA2Tract and Tract2Vox.
/// Keep a single in-flight synthesis and replace queued taps with the latest.
@MainActor
final class IPAVoice: NSObject, WKScriptMessageHandler, WKNavigationDelegate, AVAudioPlayerDelegate {
    static let shared = IPAVoice()
    private var web: WKWebView?
    private var ready = false
    private var current: IPARequest?
    private var pending: IPARequest?
    private var completion: ((Data?) -> Void)?
    private var cache = [IPARequest: Data]()
    private var serial = 0
    private var playback = 0
    private(set) var diagnostic = ""
    private var timer: Task<Void, Never>?
    private var audio: AVAudioPlayer?
    #if DEBUG
    var hasMediaPlayer: Bool { audio != nil }
    #endif
    private var hint: UILabel?
    private var hintTimer: Task<Void, Never>?

    override init() {
        super.init()
        for event in [UIApplication.didEnterBackgroundNotification, UIApplication.didReceiveMemoryWarningNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(stop), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(interruption(_:)),
                                               name: AVAudioSession.interruptionNotification, object: nil)
    }

    @objc private func interruption(_ notification: Notification) {
        guard let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              type == AVAudioSession.InterruptionType.began.rawValue else { return }
        cancelPlayback()
    }

    func play(_ request: IPARequest) {
        cancelPlayback()
        guard IPAPlayback.isEnabled() else { return }
        let token = playback
        synthesize(request) { [weak self] data in
            guard let self, token == self.playback, IPAPlayback.isEnabled() else { return }
            self.hint?.removeFromSuperview()
            if let data, self.playMedia(data) { return }
            self.status("暫時無法模擬此讀音")
        }
        if pending != nil { status("正在合成模擬發音…", untilFinished: true) }
    }

    // Claim the media session only after synthesis. Never activate it while
    // the offline model is warming up or after the user has left the tab.
    private func playMedia(_ data: Data) -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            try session.setActive(true)
            audio = player
            if player.play() { return true }
        } catch {
            diagnostic = "Media playback: " + error.localizedDescription
        }
        endMedia()
        return false
    }

    private func endMedia() {
        guard let player = audio else { return }
        audio = nil
        player.delegate = nil
        player.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private nonisolated func finished(_ player: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor in
            guard self.audio === player else { return }
            self.endMedia()
            if !successfully { self.status("暫時無法模擬此讀音") }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finished(player, successfully: flag)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finished(player, successfully: false)
    }

    func synthesize(_ request: IPARequest, completion: @escaping (Data?) -> Void) {
        diagnostic = "loading"
        let superseded = self.completion
        self.completion = nil
        pending = nil
        superseded?(nil)
        guard !request.ipa.isEmpty, request.ipa.utf8.count <= 8192 else { completion(nil); return }
        if let hit = cache[request] { completion(hit); return }
        self.completion = completion
        pending = request
        if web == nil {
            guard let url = Bundle.main.url(forResource: "ipa-voice", withExtension: "html", subdirectory: "BundledTables") else {
                reset(); return
            }
            let configuration = WKWebViewConfiguration()
            // This view is an offline computation host, never a visible page.
            // Do not suspend the engine after the local document finishes loading.
            // stop() tears it down on backgrounding or memory pressure.
            configuration.preferences.inactiveSchedulingPolicy = .none
            configuration.websiteDataStore = .nonPersistent()
            configuration.userContentController.add(self, name: "voice")
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: configuration)
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.isScrollEnabled = false
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive }?.keyWindow?.insertSubview(view, at: 0)
            web = view
            view.navigationDelegate = self
            #if targetEnvironment(simulator)
            timeout(120)
            #else
            timeout(45)
            #endif
            view.loadFileURL(url, allowingReadAccessTo: url)
        }
        drain()
    }

    private func drain() {
        guard ready, let web, current == nil, let pending else { return }
        diagnostic = "synthesizing"
        current = pending
        serial += 1
        timeout(25)
        let request: [String: Any] = ["id": serial, "ipa": pending.ipa, "table": pending.table,
                                      "tones": pending.tones, "preferred": pending.preferred,
                                      "oncePerReading": pending.oncePerReading, "sandhi": false]
        web.callAsyncJavaScript("window.speakIPA(request); return true", arguments: ["request": request], in: nil, in: .page) { [weak self, weak web] result in
            if case .failure = result, self?.web === web { self?.reset() }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, let body = message.body as? [String: Any] else { return }
        #if DEBUG
        if let stage = body["stage"] as? String {
            diagnostic = stage
            print("IPA engine: " + stage)
            return
        }
        if let error = body["error"] as? String { diagnostic = String(error.prefix(400)) }
        #endif
        if body["fatal"] as? Bool == true { reset(); return }
        if body["ready"] as? Bool == true { ready = true; drain(); return }
        guard body["id"] as? Int == serial, let finished = current else { return }
        current = nil
        var data: Data?
        if body["silent"] as? Bool != true, let base64 = body["wav"] as? String,
           let bytes = Data(base64Encoded: base64), bytes.count > 44, bytes.starts(with: "RIFF".utf8) {
            data = bytes
            if cache.count >= 16, let first = cache.keys.first { cache.removeValue(forKey: first) }
            cache[finished] = bytes
        }
        timeout(90)
        if pending == finished {
            let callback = completion
            completion = nil; pending = nil
            callback?(data)
        } else { drain() }
    }

    private func timeout(_ seconds: Int) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.reset()
        }
    }

    func cancelPlayback() {
        playback += 1
        endMedia()
        hintTimer?.cancel()
        hint?.removeFromSuperview()
        hint = nil
    }

    @objc func stop() {
        cancelPlayback()
        reset()
        cache.removeAll()
    }

    private func reset() {
        timer?.cancel()
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
        web?.stopLoading(); web?.removeFromSuperview(); web = nil
        ready = false; current = nil; pending = nil
        let callback = completion
        completion = nil
        callback?(nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { if webView === web { reset() } }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if webView === web { reset() } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if webView === web { reset() } }

    private func status(_ key: String, untilFinished: Bool = false) {
        hintTimer?.cancel()
        hint?.removeFromSuperview()
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else { return }
        let label = UILabel()
        label.text = "  " + ui(key) + "  "
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .label; label.backgroundColor = .secondarySystemBackground
        label.textAlignment = .center; label.adjustsFontSizeToFitWidth = true
        label.layer.cornerRadius = 12; label.clipsToBounds = true
        label.sizeToFit()
        label.frame.size = CGSize(width: min(window.bounds.width - 28, label.bounds.width + 12), height: label.bounds.height + 16)
        label.center = CGPoint(x: window.bounds.midX, y: window.safeAreaInsets.top + 32)
        window.addSubview(label); hint = label
        UIAccessibility.post(notification: .announcement, argument: label.text)
        guard !untilFinished else { return }
        hintTimer = Task { [weak label] in
            try? await Task.sleep(for: .seconds(3))
            label?.removeFromSuperview()
        }
    }
}

struct IPAPlayButton: View {
    @Environment(\.ipaPlaybackEnabled) private var enabled
    let request: IPARequest
    var compact = false

    var body: some View {
        if enabled {
            Button { IPAVoice.shared.play(request) } label: {
                Image(systemName: "speaker.wave.2.fill")
                    .font(compact ? .caption2 : .subheadline)
                    .foregroundStyle(AppAccent.color)
                    .frame(minWidth: compact ? 20 : 28, minHeight: compact ? 22 : 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("ipaPlay")
            .accessibilityLabel(ui("播放模擬發音"))
            .accessibilityValue(request.preferred.isEmpty ? request.ipa : request.preferred)
        }
    }
}

struct SpokenText: View {
    let text: String
    let voice: IPARequest?

    init(_ text: String, voice: IPARequest?) {
        self.text = text
        self.voice = voice
    }

    var body: some View {
        HStack(spacing: 3) {
            SystemText(text)
            if let voice, !voice.ipa.isEmpty { IPAPlayButton(request: voice) }
        }
    }
}
