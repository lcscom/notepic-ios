import UIKit
import WebKit

/// 웹(NotePic/shell.js)과 주고받는 다리. 웹에서는 window.webkit.messageHandlers.NotePicShell 로 보인다.
/// 받은 부탁마다 같은 번호(id)로 window.__notePicNativeReply(id, ok, why) 를 한 번 돌려돌려준다. 실패하면 ok 가 false 다.
/// 우리 주소의 본 화면에서 온 부탁만 받는다.
///
/// - begin · chunk · end: 웹이 만든 파일(원음, 워드, 백업 zip, 공유할 파일)을 384KB 조각으로 이어 받는다.
///     받은 파일은 앱 임시 폴더에 두고, 다 받으면 휴대폰 공유 창을 띄운다(‘파일에 저장’, 에어드롭, 카톡 등).
/// - share: 글·주소를 공유 창으로
/// - awake: 녹음하는 동안 화면이 꺼지지 않게(isIdleTimerDisabled)
final class ShellBridge: NSObject, WKScriptMessageHandler {

    private weak var webView: WKWebView?
    private weak var controller: UIViewController?
    private var host = ""

    // 지금 받고 있는 파일
    private var mode = ""              // "save" | "share"
    private var name = ""
    private var mime = ""
    private var fileURL: URL?
    private var handle: FileHandle?
    private var failed = false

    /// 웹 코드보다 먼저 심어야 <a download> 와 navigator.share 를 처음부터 가로챈다.
    func install(in configuration: WKWebViewConfiguration) {
        if let js = ShellBridge.shellJS() {
            let script = WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            configuration.userContentController.addUserScript(script)
        }
        configuration.userContentController.add(WeakHandler(self), name: "NotePicShell")
    }

    func connect(webView: WKWebView, controller: UIViewController, host: String) {
        self.webView = webView
        self.controller = controller
        self.host = host
    }

    private static func shellJS() -> String? {
        guard let url = Bundle.main.url(forResource: "shell", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let from = message.frameInfo
        guard from.isMainFrame, from.securityOrigin.protocol == "https",
              from.securityOrigin.host.lowercased() == host,
              let text = message.body as? String, text.utf8.count <= 900_000,
              let m = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let id = m["id"] as? Int else { return }
        switch m["op"] as? String {
        case "awake": wake(id, m)
        case "share": shareText(id, m)
        case "begin": begin(id, m)
        case "chunk": chunk(id, m)
        case "end": end(id)
        default: reply(id, false, why: "unknown")
        }
    }

    private func reply(_ id: Int, _ ok: Bool, why: String? = nil) {
        let arg = why.flatMap { ShellBridge.quote($0) } ?? "null"
        let js = "window.__notePicNativeReply&&window.__notePicNativeReply(\(id),\(ok ? "true" : "false"),\(arg))"
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private static func quote(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]), let arr = String(data: data, encoding: .utf8) else { return "null" }
        // "[...]" → "..."
        return String(arr.dropFirst().dropLast())
    }

    // MARK: - 화면 켜 두기

    private func wake(_ id: Int, _ m: [String: Any]) {
        let on = (m["on"] as? Bool) ?? false
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = on
        }
        reply(id, true, why: nil)
    }

    // MARK: - 공유(글·주소)

    private func shareText(_ id: Int, _ m: [String: Any]) {
        var items: [Any] = []
        let title = String((m["title"] as? String ?? "").prefix(300))
        if let t = m["text"] as? String, !t.isEmpty { items.append(String(t.prefix(2000))) }
        if let s = m["url"] as? String, let u = URL(string: s) { items.append(u) }
        guard !items.isEmpty else { return reply(id, false, why: "empty") }
        DispatchQueue.main.async { [weak self] in
            let ok = self?.present(items, subject: title) ?? false
            self?.reply(id, ok, why: ok ? nil : "busy")
        }
    }

    private func present(_ items: [Any], subject: String = "") -> Bool {
        guard let controller = controller, controller.presentedViewController == nil else { return false }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if !subject.isEmpty { sheet.setValue(subject, forKey: "subject") }
        sheet.popoverPresentationController?.sourceView = controller.view
        let dir = items.compactMap { ($0 as? URL)?.deletingLastPathComponent() }.first
        sheet.completionWithItemsHandler = { _, _, _, _ in
            // 보내거나 저장이 끝나면 임시 폴더를 지운다
            if let dir = dir { try? FileManager.default.removeItem(at: dir) }
        }
        controller.present(sheet, animated: true)
        return true
    }

    // MARK: - 파일 받기

    private func begin(_ id: Int, _ m: [String: Any]) {
        let md = (m["mode"] as? String) == "share" ? "share" : "save"
        let size = (m["size"] as? NSNumber)?.int64Value ?? 0
        guard size >= 0, size <= 2_000_000_000 else { return reply(id, false, why: "size") }
        closeSink(delete: true)
        mode = md
        name = ShellBridge.sanitize(m["name"] as? String)
        mime = String((m["mime"] as? String ?? "application/octet-stream").prefix(120))
        failed = false
        do {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("NotePicShare", isDirectory: true)
            if let old = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) {
                let now = Date()
                for d in old {
                    let t = (try? d.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    if now.timeIntervalSince(t) > 3600 { try? FileManager.default.removeItem(at: d) }
                }
            }
            let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = dir.appendingPathComponent(name)
            guard FileManager.default.createFile(atPath: f.path, contents: nil) else { return reply(id, false, why: "fail") }
            fileURL = f
            handle = try FileHandle(forWritingTo: f)
            reply(id, true, why: nil)
        } catch {
            closeSink(delete: true)
            reply(id, false, why: "fail")
        }
    }

    private func chunk(_ id: Int, _ m: [String: Any]) {
        guard let h = handle, let b64 = m["b64"] as? String, let data = Data(base64Encoded: b64) else {
            failed = true
            return reply(id, false, why: "state")
        }
        do {
            try h.write(contentsOf: data)
            reply(id, true, why: nil)
        } catch {
            failed = true
            reply(id, false, why: "write")
        }
    }

    private func end(_ id: Int) {
        let md = mode
        let ok = !failed && handle != nil && fileURL != nil
        let f = fileURL
        let label = name
        try? handle?.close()
        handle = nil
        fileURL = nil
        mode = ""
        failed = false

        guard ok, let f = f, FileManager.default.fileExists(atPath: f.path) else {
            if let f = f { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
            return reply(id, false, why: "fail")
        }
        DispatchQueue.main.async { [weak self] in
            // 저장(save)이든 보내기(share)든 공유 창을 띄운다 — ‘파일에 저장’을 고르면 파일 앱에 남는다
            let done = self?.present([f], subject: md == "share" ? label : "") ?? false
            self?.reply(id, done, why: done ? nil : "busy")
            if !done { self?.reportBlocked() }
        }
    }

    private func reportBlocked() {
        let msg = "공유 창을 열지 못했어요. 잠시 뒤 다시 해 주세요."
        guard let c = controller, c.presentedViewController == nil else { return }
        let a = UIAlertController(title: "노트픽", message: msg, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "확인", style: .default))
        c.present(a, animated: true)
    }

    private func closeSink(delete: Bool) {
        try? handle?.close()
        handle = nil
        if delete, let f = fileURL { try? FileManager.default.removeItem(at: f.deletingLastPathComponent()) }
        fileURL = nil
        mode = ""
        failed = false
    }

    private static func sanitize(_ raw: String?) -> String {
        let bad = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        var s = (raw ?? "").components(separatedBy: bad).joined(separator: " ")
        s = s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        while s.first == "." { s.removeFirst() }
        if s.count > 180 { s = String(s.suffix(180)) }
        return s.isEmpty ? "notepic" : s
    }
}

/// WKUserContentController 가 처리기를 붙들고 놓지 않아 생기는 순환을 막는다.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    private weak var target: ShellBridge?

    init(_ target: ShellBridge) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
