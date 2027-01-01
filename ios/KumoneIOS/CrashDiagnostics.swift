import UIKit

// File-scope globals so the @convention(c) signal handler needs no context.
nonisolated(unsafe) private var crashReportPath: UnsafeMutablePointer<CChar>?

private func crashSignalHandler(_ sig: Int32) {
    if let path = crashReportPath {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            var header = [CChar](repeating: 0, count: 96)
            let n = snprintf(&header, 96, "[Signal] fatal signal %d (backtrace:\n", sig)
            if n > 0 { _ = Darwin.write(fd, &header, Int(n)) }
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

        NSSetUncaughtExceptionHandler { exception in
            let trace = exception.callStackSymbols.joined(separator: "\n")
            let text = "[NSException]\nname: \(exception.name.rawValue)\nreason: \(exception.reason ?? "(none)")\n\ncallStackSymbols:\n\(trace)\n"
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
