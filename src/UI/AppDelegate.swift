// AppDelegate：管理 eq_daemon 子进程的生命周期。
// app 启动时拉起 daemon，退出时终止，保证用户只需开关一个 app。
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var daemonProcess: Process?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 菜单栏 app：不在 Dock 显示。
        NSApp.setActivationPolicy(.accessory)
        startDaemon()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopDaemon()
    }

    // 定位 eq_daemon 可执行文件：优先 app bundle 内，其次开发树的 build/ 目录。
    private func daemonPath() -> String? {
        if let bundled = Bundle.main.url(forResource: "eq_daemon", withExtension: nil)?.path,
           FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        // 开发期回退：<app>/../../eq_daemon 或项目 build/eq_daemon
        let candidates = [
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("eq_daemon").path,
            FileManager.default.currentDirectoryPath + "/build/eq_daemon",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func startDaemon() {
        guard let path = daemonPath() else {
            NSLog("HuaweiEQ: eq_daemon not found; EQ will not process audio.")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        // 不传参：daemon 自动选一个非 HuaweiEQ 的真实输出设备。
        p.arguments = []
        do {
            try p.run()
            daemonProcess = p
            NSLog("HuaweiEQ: started daemon at \(path) pid=\(p.processIdentifier)")
        } catch {
            NSLog("HuaweiEQ: failed to start daemon: \(error)")
        }
    }

    private func stopDaemon() {
        guard let p = daemonProcess, p.isRunning else { return }
        p.terminate()   // SIGTERM
        p.waitUntilExit()
        daemonProcess = nil
    }
}
