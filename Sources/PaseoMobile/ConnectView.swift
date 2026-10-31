import PaseoCore
import SwiftUI

/// Adds a host by address or pasted pairing link; used for onboarding and the "添加主机" sheet.
struct ConnectView: View {
    let isOnboarding: Bool
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var name = ""
    @State private var failure: String?
    @State private var isAdding = false
    /// "已为“mini”添加中继线路": the address reached a host already here.
    @State private var confirmation: String?

    private var canConnect: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isAdding && confirmation == nil
    }

    var body: some View {
        Form {
            if isOnboarding {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("连接到正在运行 Paseo 的电脑")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                }
                .listRowBackground(Color.clear)
            }
            Section {
                TextField("192.168.1.20:6767 或配对链接", text: $input, axis: .vertical)
                    .lineLimit(1...4)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .submitLabel(.go)
                    .onSubmit(connect)
                PasteButton(payloadType: String.self) { strings in
                    if let first = strings.first { input = first }
                }
            } header: {
                Text("连接地址")
            } footer: {
                Text("可以填局域网地址（host:port），或粘贴 `paseo daemon pair` 生成的 relay:// / https://app.paseo.sh/# 配对链接。配对链接只保存在钥匙串中。同一台电脑的局域网地址和配对链接会合并成一台主机的两条线路。")
            }
            Section("名称（可选）") {
                TextField(HostConfig.kind(of: input) == .pairing ? "配对主机" : "我的电脑", text: $name)
                    .submitLabel(.go)
                    .onSubmit(connect)
            }
            Section {
                Button(action: connect) {
                    HStack {
                        Text("连接")
                        if isAdding {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(!canConnect)
            } footer: {
                if let confirmation {
                    Label(confirmation, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if let failure {
                    Text(failure).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(isOnboarding ? "连接 Paseo" : "添加主机")
        .navigationBarTitleDisplayMode(isOnboarding ? .large : .inline)
        .onChange(of: input) { failure = nil }
        .toolbar {
            if !isOnboarding {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func connect() {
        guard canConnect else { return }
        isAdding = true
        failure = nil
        Task {
            defer { isAdding = false }
            do {
                let result = try await store.addHost(input: input, name: name)
                if let message = result.message {
                    // Say where it went before closing.
                    confirmation = message
                    Haptics.play(.success)
                    try? await Task.sleep(for: .seconds(1.4))
                }
                if !isOnboarding { dismiss() }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}
