import PaseoCore
import SwiftUI

extension Pref {
    /// Settings that follow the user to their other devices through iCloud. Not synced: the list's
    /// host and project filters (this device's view), the default host, and the device identity.
    static let synced = [
        theme, conversationFontSize, expandWorkByDefault, compactList, listGrouping, listSort,
        sendBehavior, autoReconnect, haptics,
        "paseo.launchPreferences", // LaunchPreferences: new-chat defaults and starred models
    ]
}

/// 设置 › iCloud 同步: the switch and when this device last synced.
struct CloudSyncSection: View {
    @Environment(CloudSync.self) private var sync

    var body: some View {
        @Bindable var sync = sync
        Section {
            Toggle("iCloud 同步", isOn: $sync.isEnabled)
            if sync.isEnabled {
                LabeledContent("上次同步") {
                    if let date = sync.lastSyncedAt {
                        Text(date, format: .relative(presentation: .named))
                    } else {
                        Text("—")
                    }
                }
            }
        } header: {
            Text("iCloud 同步")
        } footer: {
            Text("在登录同一 Apple ID 的 iPhone 和 iPad 之间同步主机（连接凭据经 iCloud 钥匙串加密同步）和外观、列表、行为设置。每台设备保留自己的身份和默认主机。关闭后不再上传或下载，本机数据保留。")
        }
    }
}
