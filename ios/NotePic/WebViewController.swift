import UIKit
import UniformTypeIdentifiers
import WebKit

/// https://n.withpic.app 을 띄우는 WKWebView 셸.
/// - 마이크·카메라(목소리로 노트 만들기·사진 찍기·문서 스캔): 웹의 getUserMedia 요청 → requestMediaCapturePermissionFor 에서 노트픽 도메인만 허용한다
///   (NSMicrophoneUsageDescription, NSCameraUsageDescription). 받아쓴 글만 서버로 가고 소리·사진은 기기 밖으로 나가지 않는다.
/// - 같은 망의 다른 기기로 원음 보내기(WebRTC, STUN·TURN 없음) → iOS 의 같은 망 접근 허용 대화상자(NSLocalNetworkUsageDescription).
/// - 파일 고르기: 웹의 <input type="file"> → 파일 앱 선택 창(runOpenPanelWith).
/// - 내려받기·공유·화면 켜 둠: 웹과의 다리(ShellBridge + shell.js).
/// - 서버 첨부 파일(/f/…)은 WKDownload 로 받아 공유·‘파일에 저장’ 창으로 넘긴다.
/// - 안전 영역: 웹뷰를 상태바·홈 인디케이터 안쪽에 고정하고 남는 영역은 웹 배경색(#F4F4F4)으로 채운다.
/// - 오프라인: 연결 실패 시 다시 시도 화면 표시.
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, UIDocumentPickerDelegate {

    private var webView: WKWebView!
    /// 웹과 주고받는 다리(파일 저장·공유, 화면 켜 둠)
    let shell = ShellBridge()
    private let baseURL = AppDelegate.baseURL
    private var ownHost: String { (baseURL.host ?? "n.withpic.app").lowercased() }

    // <input type="file"> 이 고른 파일을 기다리는 동안
    private var pendingPanel: (([URL]?) -> Void)?
    // 내려받는 파일(서버 첨부)의 저장 자리
    private var downloadDest: [ObjectIdentifier: URL] = [:]

    private static let paper = UIColor(red: 244.0 / 255.0, green: 244.0 / 255.0, blue: 244.0 / 255.0, alpha: 1)

    override var preferredStatusBarStyle: UIStatusBarStyle { .darkContent }

    // MARK: - View

    override func loadView() {
        overrideUserInterfaceStyle = .light   // 노트픽은 밝은 화면 하나만 쓴다

        let container = UIView()
        container.backgroundColor = WebViewController.paper

        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        // 녹음은 누른 뒤 시작하지만, 웹이 녹음을 마치고 소리를 들려줄 때도 바로 재생되게 막지 않는다
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.applicationNameForUserAgent = "NotePicIOS/\(AppDelegate.appVersion)"
        shell.install(in: cfg)

        webView = WKWebView(frame: .zero, configuration: cfg)
        shell.connect(webView: webView, controller: self, host: ownHost)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.contentInset = .zero
        webView.scrollView.keyboardDismissMode = .interactive
        webView.underPageBackgroundColor = WebViewController.paper

        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.safeAreaLayoutGuide.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        webView.load(URLRequest(url: baseURL))
    }

    // MARK: - 주소 규칙

    private func isOwnHost(_ host: String) -> Bool {
        host == ownHost || host.hasSuffix("." + ownHost)
    }

    // 카카오 로그인은 웹뷰 안에서 쿠키를 유지한 채 진행한다
    private func isKakaoHost(_ host: String) -> Bool {
        host == "kakao.com" || host.hasSuffix(".kakao.com") || host.hasSuffix(".kakaocdn.net") || host.hasSuffix(".kakaocorp.com")
    }

    // Google 로그인 화면도 웹뷰 안에서 진행한다
    private func isGoogleHost(_ host: String) -> Bool {
        host == "accounts.google.com" || host.hasSuffix(".accounts.google.com")
            || host == "accounts.youtube.com" || host.hasSuffix(".gstatic.com") || host.hasSuffix(".google.com")
    }

    // 노트에 담은 YouTube 영상(iframe, youtube-nocookie.com)은 앱 안에서 보여 준다
    private func isYoutubeEmbedHost(_ host: String) -> Bool {
        host == "www.youtube-nocookie.com" || host == "youtube-nocookie.com"
    }

    private func canStay(_ host: String) -> Bool {
        isOwnHost(host) || isKakaoHost(host) || isGoogleHost(host)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        // 서버가 내려보내는 첨부 파일(Content-Disposition: attachment)은 받아서 공유 창으로
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        let scheme = (url.scheme ?? "").lowercased()
        if scheme == "http" || scheme == "https" {
            let host = (url.host ?? "").lowercased()
            if canStay(host) {
                decisionHandler(.allow)
                return
            }
            if isYoutubeEmbedHost(host), let frame = navigationAction.targetFrame, !frame.isMainFrame {
                decisionHandler(.allow)
                return
            }
            // 바깥 사이트는 사파리로
            if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.cancel)
            return
        }
        if scheme == "about" {
            decisionHandler(.allow)
            return
        }
        if scheme == "blob" || scheme == "data" || scheme == "javascript" {
            decisionHandler(.cancel)
            return
        }
        // tel: · sms: · mailto: 등 시스템 앱
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        decisionHandler(.cancel)
    }

    // 화면에 못 보여 주는 파일(application/octet-stream 첨부)은 내려받는다
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    // 메모리가 모자라 웹 화면이 꺼지면 빈 화면으로 남지 않게 다시 연다
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView.url == nil {
            webView.load(URLRequest(url: baseURL))
        } else {
            webView.reload()
        }
    }

    // target=_blank / window.open
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            let host = (url.host ?? "").lowercased()
            if canStay(host) {
                webView.load(URLRequest(url: url))
            } else {
                UIApplication.shared.open(url)
            }
        }
        return nil
    }

    // MARK: - 마이크·카메라 권한 (목소리로 노트 만들기, 사진 찍기·문서 스캔)

    @available(iOS 15.0, *)
    func webView(_ webView: WKWebView,
                 requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let host = origin.host.lowercased()
        let media: Bool = type == .microphone || type == .camera || type == .cameraAndMicrophone
        if isOwnHost(host) && media {
            decisionHandler(.grant)
        } else {
            decisionHandler(.deny)
        }
    }

    // MARK: - 파일 고르기 (<input type="file">)

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView,
                 runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping ([URL]?) -> Void) {
        guard presentedViewController == nil else {
            completionHandler(nil)
            return
        }
        pendingPanel = completionHandler
        // WKOpenPanelParameters에는 accept 목록이 없어 모든 파일을 고를 수 있게 연다
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [UTType.item], asCopy: true)
        picker.allowsMultipleSelection = parameters.allowsMultipleSelection
        picker.delegate = self
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let cb = pendingPanel
        pendingPanel = nil
        cb?(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let cb = pendingPanel
        pendingPanel = nil
        cb?(nil)
    }

    /// 웹의 accept 목록(오디오·영상·확장자)을 파일 앱이 알아듣는 형식으로 바꾼다. 못 바꾸면 모든 파일(.item).
    private static func contentTypes(_ accepts: [String]) -> [UTType] {
        var out: [UTType] = []
        var all = accepts.isEmpty
        for raw in accepts {
            let a = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if a.isEmpty { continue }
            if a == "*/*" { all = true; break }
            if a.hasPrefix(".") {
                if let t = UTType(filenameExtension: String(a.dropFirst())) {
                    out.append(t)
                } else if a == ".md" || a == ".markdown" {
                    out.append(.plainText)
                }
            } else if a.hasSuffix("/*") {
                switch String(a.dropLast(2)) {
                case "audio": out.append(.audio)
                case "video": out.append(.movie)
                case "image": out.append(.image)
                case "text": out.append(.text)
                default: break
                }
            } else if let t = UTType(mimeType: a) {
                out.append(t)
            }
        }
        if all || out.isEmpty { return [.item] }
        var seen = Set<String>()
        var uniq: [UTType] = []
        for t in out where seen.insert(t.identifier).inserted { uniq.append(t) }
        return uniq
    }

    // MARK: - 내려받기 (서버 첨부 파일)

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotePicDownload", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(WebViewController.safeName(suggestedFilename))
            downloadDest[ObjectIdentifier(download)] = url
            completionHandler(url)
        } catch {
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadDest.removeValue(forKey: ObjectIdentifier(download)) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.presentDownload(url)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadDest.removeValue(forKey: ObjectIdentifier(download))
        showAlert(title: "노트픽", message: "내려받지 못했어요")
    }

    private func presentDownload(_ url: URL) {
        guard presentedViewController == nil else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        let dir = url.deletingLastPathComponent()
        sheet.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: dir)
        }
        present(sheet, animated: true)
    }

    private static func safeName(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        var s = raw.components(separatedBy: bad).joined(separator: " ")
        s = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        while s.first == "." { s.removeFirst() }
        if s.count > 120 { s = String(s.suffix(120)) }
        return s.isEmpty ? "notepic" : s
    }

    // MARK: - WKUIDelegate (JS 대화상자)

    func webView(_ webView: WKWebView,
                 runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler(true) })
        present(a, animated: true)
    }

    func webView(_ webView: WKWebView,
                 runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { $0.text = defaultText }
        a.addAction(UIAlertAction(title: "취소", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "확인", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        present(a, animated: true)
    }

    // MARK: - 실패 / 오프라인

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if ignoreNavigationError(error) { return }
        showOffline()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if ignoreNavigationError(error) { return }
        showOffline()
    }

    private func ignoreNavigationError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        if ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 204) { return true }
        return false
    }

    private func showOffline() {
        let html = """
        <!doctype html><html lang="ko"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
          html,body{height:100%;margin:0}
          body{display:flex;align-items:center;justify-content:center;text-align:center;background:#f4f4f4;color:#161616;
            font-family:-apple-system,BlinkMacSystemFont,"Pretendard","Apple SD Gothic Neo",sans-serif}
          .box{padding:24px;max-width:340px}
          .ico{font-size:46px;line-height:1}
          h1{font-size:20px;margin:14px 0 6px;letter-spacing:-.02em}
          p{color:#737373;font-size:14px;margin:0 0 20px}
          a{display:inline-block;padding:13px 26px;border-radius:14px;background:#161616;color:#fff;
            text-decoration:none;font-weight:700;font-size:15px}
        </style></head>
        <body><div class="box"><div class="ico">📡</div>
        <h1>연결할 수 없어요</h1>
        <p>네트워크 상태를 확인한 뒤 다시 시도해 주세요.</p>
        <a href="\(baseURL.absoluteString)">다시 시도</a>
        </div></body></html>
        """
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    private func showAlert(title: String, message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.presentedViewController == nil else { return }
            let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "확인", style: .default))
            self.present(a, animated: true)
        }
    }
}
