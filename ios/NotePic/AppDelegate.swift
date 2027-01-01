import UIKit

/// 노트픽(NotePic) iOS 셸 — https://n.withpic.app 을 WKWebView 로 띄운다.
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private let web = WebViewController()

    static var baseURL: URL {
        let s = (Bundle.main.object(forInfoDictionaryKey: "NotePicBaseURL") as? String) ?? "https://n.withpic.app"
        return URL(string: s) ?? URL(string: "https://n.withpic.app")!
    }

    static var appVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.overrideUserInterfaceStyle = .light   // 노트픽은 밝은 화면 하나만 쓴다
        window?.rootViewController = web
        window?.makeKeyAndVisible()
        return true
    }
}
