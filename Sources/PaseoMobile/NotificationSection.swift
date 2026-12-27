import ActivityKit
import PaseoCore
import SwiftUI
import UIKit

/// 设置 › 通知: permission, this build's push token, and its registration with each enabled host.
/// There is no test-push request on the daemon, so there is no "send a test" button.
struct NotificationSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL
    private var push: PushCenter { PushCenter.shared }

    var body: some View {
        Section {
            LabeledContent("通知权限", value: permissionText)
            if push.authorization == .notDetermined {
                Button("允许通知") { Task { await push.requestAuthorization() } }
            } else if push.authorization == .denied {
                Button("在系统设置中打开") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
            LabeledContent("推送通道") {
                Text(tokenText).multilineTextAlignment(.trailing)
            }
            LabeledContent("实时活动", value: ActivityAuthorizationInfo().areActivitiesEnabled ? "已开启" : "系统已关闭")
            ForEach(store.enabledSessions, id: \.id) { session in
                LabeledContent(session.host.name) {
                    Text(statusText(session.pushStatus)).multilineTextAlignment(.trailing)
                }
            }
            NavigationLink("通知按钮记录") { AnswerLogView() }
        } header: {
            Text("通知")
        } footer: {
            Text("发起任务或打开运行中的会话后，可在锁屏和灵动岛查看进度。后台更新需要对应主机支持并已配置 Apple 推送。")
        }
        .task { await push.refreshAuthorization() }
    }

    private var permissionText: String {
        switch push.authorization {
        case .authorized: "已允许"
        case .provisional: "临时允许"
        case .ephemeral: "临时"
        case .denied: "已关闭"
        case .notDetermined: "未询问"
        @unknown default: "未知"
        }
    }

    private var tokenText: String {
        if push.hasDeviceToken { return push.environment == .sandbox ? "已获取（开发环境）" : "已获取（正式环境）" }
        if let error = push.registrationError { return "不可用：\(error)" }
        return "未获取"
    }

    private func statusText(_ status: PushRegistrationStatus) -> String {
        switch status {
        case .noToken: "—"
        case .waiting: "等待连接"
        case .sent(let date): "已发送登记 · \(date.formatted(date: .omitted, time: .shortened))"
        case .failed(let message): "失败：\(message)"
        }
    }
}
