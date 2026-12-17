import AppKit
import Sparkle

/// Sparkle 负责从 appcast 获取版本信息、验证 EdDSA 签名并安装更新。
/// 标准控制器会保留更新窗口和下载任务，类似 Java 中由单例服务管理整次升级流程。
final class UpdateChecker: NSObject {
    static let shared = UpdateChecker()

    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    /// 测试构建使用不同 bundle ID 且没有更新配置，不启动正式版更新器。
    var isAvailable: Bool {
        Bundle.main.bundleIdentifier == AppIdentity.bundleIdentifier
            && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String != nil
    }

    func startIfAvailable() {
        guard isAvailable else { return }
        _ = controller
    }

    @objc func checkForUpdates(_ sender: Any?) {
        guard isAvailable else { return }
        controller.checkForUpdates(sender)
    }
}
