import KumoneIOSFeature
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        CrashDiagnostics.install()
        adoptStaleWindowScenes()
        // Siri / Shortcuts: keep the "播放歌单 <name>" phrases in step with the
        // account's playlists. The provider is compiled into this target from
        // Sources/KumoneLauncher/KumoneAppShortcuts.swift (see project.yml).
        // App Intents is iOS 16+; on iOS 15 the app just has no Siri phrases.
        if #available(iOS 16.0, *) {
            AppShortcutsRegistration.install(KumoneAppShortcuts.self)
        }
        return true
    }

    /// Scene sessions persist across launches with the configuration they
    /// were created with. A window restored from the earlier SwiftUI app
    /// reconnects to SwiftUI's own scene delegate, which — with no SwiftUI
    /// `App` left — shows a black window. Hand such scenes to our delegate.
    private func adoptStaleWindowScenes() {
        NotificationCenter.default.addObserver(forName: UIScene.willConnectNotification, object: nil,
                                               queue: nil) { notification in
            MainActor.assumeIsolated {
                guard let scene = notification.object as? UIWindowScene,
                      scene.session.role == .windowApplication,
                      !(scene.delegate is SceneDelegate) else { return }
                let delegate = SceneDelegate()
                scene.delegate = delegate
                delegate.connect(scene)
            }
        }
    }

    /// New sessions: the app window gets `SceneDelegate`; CarPlay (when the
    /// CarPlay build declares it) resolves from the manifest by name.
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if connectingSceneSession.role == .windowApplication {
            let configuration = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
            configuration.delegateClass = SceneDelegate.self
            return configuration
        }
        return UISceneConfiguration(name: "CarPlay", sessionRole: connectingSceneSession.role)
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        OfflineDownloadEvents.handleBackgroundSession(identifier: identifier, completion: completionHandler)
    }
}

/// The app window. Declared in Info.plist's `UIApplicationSceneManifest`
/// (`UIWindowSceneSessionRoleApplication`); all UI lives in KumoneCore.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var root: KumoneRootViewController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        connect(windowScene)
        // Launched by opening a kumone:// link (#160).
        for context in connectionOptions.urlContexts { root?.open(url: context.url) }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        for context in URLContexts { root?.open(url: context.url) }
    }

    func connect(_ windowScene: UIWindowScene) {
        guard window == nil else { return }
        let window = UIWindow(windowScene: windowScene)
        let root = KumoneRootViewController()
        window.rootViewController = root
        self.window = window
        self.root = root
        window.makeKeyAndVisible()
    }

    private var didCheckCrashReport = false

    func sceneDidBecomeActive(_ scene: UIScene) {
        root?.sceneDidBecomeActive()
        if !didCheckCrashReport, let root {
            didCheckCrashReport = true
            CrashDiagnostics.checkOnLaunch(presenter: root)
        }
        if let root {
            // Keep watching during this session in case a guarded nil config is hit later.
            NilConfigGuard.startWatching(presenter: root)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        root?.sceneWillResignActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        root?.sceneDidEnterBackground()
    }
}

// MARK: - CarPlay

import CarPlay

/// CarPlay template scene delegate — instantiated automatically by UIApplicationSceneManifest in Info.plist.
/// It just forwards the connect/disconnect callbacks into `CarPlayConnector` inside KumoneCore;
/// the app target itself stays as a thin bridge and owns no CarPlay logic of its own.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {}

extension CarPlaySceneDelegate {
    func templateApplicationScene(
        _ scene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        CarPlayConnector.shared.didConnect(
            interfaceController: interfaceController,
            window: scene.carWindow
        )
    }

    func templateApplicationScene(
        _ scene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController
    ) {
        CarPlayConnector.shared.didDisconnect()
    }
}

import UIKit

// File-scope globals so the @convention(c) signal handler needs no context.
nonisolated(unsafe) private var crashReportPath: UnsafeMutablePointer<CChar>?

private func crashSignalHandler(_ sig: Int32) {
    if let path = crashReportPath {
        // Append so we do not clobber the NSException reason written moments earlier.
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        if fd >= 0 {
            digitsSignalWrite: do {
                var digits = [CChar](repeating: 0, count: 32)
                var value = Int(sig)
                var pos = 15
                digits[pos] = 10
                while value > 0 {
                    digits[pos - 1] = CChar(48 + value % 10)
                    pos -= 1
                    value /= 10
                }
                let prefix = "[Signal] "
                prefix.withCString { p in _ = Darwin.write(fd, p, Int(strlen(p))) }
                digits.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress {
                        _ = Darwin.write(fd, base + pos, 16 - pos)
                    }
                }
            }
            var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
            let count = backtrace(&frames, 64)
            backtrace_symbols_fd(&frames, Int32(count), fd)
            _ = Darwin.write(fd, ")\n", 2)
            close(fd)
        }
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

private func writeCrashTextSync(_ text: String) {
    guard let path = crashReportPath else { return }
    let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    guard fd >= 0 else { return }
    text.withCString { ptr in
        let len = Int(strlen(ptr))
        var written = 0
        while written < len {
            let n = Darwin.write(fd, ptr + written, len - written)
            if n <= 0 { break }
            written += n
        }
    }
    close(fd)
}

/// Lightweight on-device crash reporter for iOS 15 debugging. Writes uncaught
/// exceptions and fatal signals to Documents/last-crash.txt and shows a
/// copy-to-pasteboard prompt on next launch.
enum CrashDiagnostics {
    static func install() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let url = (docs ?? URL(fileURLWithPath: NSTemporaryDirectory())).appendingPathComponent("last-crash.txt")
        crashReportPath = strdup(url.path)
        NilConfigGuard.install()

        NSSetUncaughtExceptionHandler { exception in
            let trace = exception.callStackSymbols.isEmpty
                ? Thread.callStackSymbols.joined(separator: "\n")
                : exception.callStackSymbols.joined(separator: "\n")
            let userInfo = exception.userInfo ?? [:]
            let text = "[NSException]\nname: \(exception.name.rawValue)\nreason: \(exception.reason ?? "(none)")\n\ncallStackSymbols:\n\(trace)\nuserInfo: \(userInfo)\n"
            writeCrashTextSync(text)
        }
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGTRAP, SIGILL, SIGFPE] {
            signal(sig, crashSignalHandler)
        }
    }

    static func checkOnLaunch(presenter: UIViewController) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let dir = docs ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = dir.appendingPathComponent("last-crash.txt")
        guard let data = try? Data(contentsOf: url), data.count > 0,
              let text = String(data: data, encoding: .utf8) else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            var top = presenter
            while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
            let preview = String(text.prefix(1600))
            let alert = UIAlertController(title: "上次崩溃日志", message: preview, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "复制完整日志", style: .default) { _ in
                UIPasteboard.general.string = text
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    let done = UIAlertController(title: "已复制", message: "崩溃日志已复制到剪贴板，请粘贴发给我。", preferredStyle: .alert)
                    done.addAction(UIAlertAction(title: "好", style: .default))
                    var host = presenter
                    while let next = host.presentedViewController, !next.isBeingDismissed { host = next }
                    host.present(done, animated: true)
                }
            })
            alert.addAction(UIAlertAction(title: "关闭并删除", style: .cancel) { _ in
                try? FileManager.default.removeItem(at: url)
            })
            top.present(alert, animated: true)
        }
    }
}

// MARK: - Nil background configuration guard (iOS 15 diagnostic)

/// Hooks void-returning configuration setters on UIKit's private
/// `_UISystemBackgroundView` so a nil configuration never asserts; instead we
/// substitute a clear configuration and record the exact caller stack.
enum NilConfigGuard {
    private typealias OrigFn = @convention(c) (AnyObject, Selector, UnsafeRawPointer?) -> Void

    nonisolated(unsafe) private static var originalIMPs: [String: IMP] = [:]
    nonisolated(unsafe) private static var locked = false

    private static var hitsURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let dir = docs ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return dir.appendingPathComponent("nil-config-hits.txt")
    }

    static func install() {
        guard !locked else { return }
        locked = true
        guard let cls = NSClassFromString("_UISystemBackgroundView") as? AnyClass else { return }
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(cls, &count) else { return }
        defer { free(methods) }

        let targetSel = NSSelectorFromString("setConfiguration:")
        let targetName = NSStringFromSelector(targetSel)
        for i in 0..<Int(count) {
            let m = methods[i]
            let sel = method_getName(m)
            guard sel == targetSel, method_getNumberOfArguments(m) == 3 else { continue }

            let origIMP = method_getImplementation(m)
            originalIMPs[targetName] = origIMP

            let block: @convention(block) (AnyObject, UnsafeRawPointer?) -> Void = { selfObj, argPtr in
                var finalPtr = argPtr
                let clearHolder: UIBackgroundConfiguration?
                if argPtr == nil {
                    clearHolder = UIBackgroundConfiguration.clear()
                    finalPtr = clearHolder.map { UnsafeRawPointer(Unmanaged.passUnretained($0 as AnyObject).toOpaque()) }
                    var chain: [String] = []
                    if let view = selfObj as? UIView {
                        var cur: UIView? = view
                        while let v = cur {
                            chain.append(String(describing: type(of: v)))
                            cur = v.superview
                        }
                    } else {
                        chain.append(String(describing: type(of: selfObj)))
                    }
                    let stack = Thread.callStackSymbols.joined(separator: "\n")
                    let chainText = chain.joined(separator: " < ")
                    let entry = "[NilConfigGuard] \(targetName) called with nil configuration\nsuperviewChain: \(chainText)\n\(stack)\n\n"
                    NilConfigGuard.appendHit(entry)
                } else {
                    clearHolder = nil
                }
                withExtendedLifetime(clearHolder) {
                    if let imp = NilConfigGuard.originalIMPs[targetName] {
                        let fn = unsafeBitCast(imp, to: OrigFn.self)
                        fn(selfObj, sel, finalPtr)
                    }
                }
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }

    nonisolated static func appendHit(_ text: String) {
        let url = hitsURL
        let data = text.data(using: .utf8) ?? Data()
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static var watchingTimer: Timer?
    private static var lastShownCount = 0
    private static weak var watchPresenter: UIViewController?

    static func startWatching(presenter: UIViewController) {
        watchPresenter = presenter
        guard watchingTimer == nil else { return }
        watchingTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            checkGuardHits()
        }
    }

    static func checkGuardHits() {
        let url = hitsURL
        guard let data = try? Data(contentsOf: url), data.count > 0,
              let text = String(data: data, encoding: .utf8) else { return }
        let count = text.components(separatedBy: "[NilConfigGuard]").count - 1
        guard count > lastShownCount else { return }
        lastShownCount = count

        guard let presenter = watchPresenter else { return }
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let preview = String(text.suffix(4000))
        let alert = UIAlertController(
            title: "已拦截背景异常（未闪退）",
            message: "App 检测到 \(count) 次空背景配置，已自动兜底继续运行。请把日志发给我定位根源：\n\n\(preview)",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "复制日志", style: .default) { _ in
            UIPasteboard.general.string = text
            try? FileManager.default.removeItem(at: url)
        })
        alert.addAction(UIAlertAction(title: "暂不", style: .cancel) { _ in
            try? FileManager.default.removeItem(at: url)
        })
        top.present(alert, animated: true)
    }
}
