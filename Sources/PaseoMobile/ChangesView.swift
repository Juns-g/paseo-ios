// Adapted from monocode-native/mobile/src/features/changes/ChangesView.tsx (MIT, Copyright (c) 2026 Nick and contributors);
// data semantics follow paseo/packages/app checkout and diff screens (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra).
import PaseoCore
import SwiftUI

/// A conversation's working-tree changes, read only: uncommitted, or against the base branch.
struct ChangesView: View {
    let ref: AgentRef
    let cwd: String
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var status: CheckoutStatus?
    @State private var diff: CheckoutDiff?
    @State private var mode = DiffMode.uncommitted
    @State private var failure: String?
    @State private var loading = true

    var body: some View {
        content
            .navigationTitle("改动")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(role: .close) { dismiss() } }
            }
            .task(id: mode) {
                diff = nil  // never show the other mode's files under this one
                await load()
            }
    }

    @ViewBuilder
    private var content: some View {
        if let failure {
            ContentUnavailableView {
                Label("无法读取改动", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("重试") { Task { await load() } }.buttonStyle(.glass)
            }
        } else if status?.isGit == false {
            ContentUnavailableView("不是 Git 仓库", systemImage: "externaldrive.badge.xmark",
                                   description: Text("这个会话的目录没有 Git 记录，无法比较改动。"))
        } else if loading && diff == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            list
        }
    }

    private var list: some View {
        let files = diff?.files ?? []
        return List {
            Section {
                header
                if status?.baseRef != nil {
                    Picker("对比", selection: $mode) {
                        Text("未提交").tag(DiffMode.uncommitted)
                        Text("相对基线").tag(DiffMode.base)
                    }
                    .pickerStyle(.segmented)
                }
            }
            if files.isEmpty {
                Section { Text("没有改动").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center) }
            } else {
                Section {
                    ForEach(files) { file in
                        NavigationLink { DiffView(file: file) } label: { row(file) }
                    }
                } header: {
                    HStack {
                        Text("\(files.count) 个文件")
                        Spacer()
                        Text("+\(formatCount(files.reduce(0) { $0 + $1.additions }))").foregroundStyle(DiffPalette.addText)
                        Text("−\(formatCount(files.reduce(0) { $0 + $1.deletions }))").foregroundStyle(DiffPalette.removeText)
                    }
                }
            }
        }
        .refreshable { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                Text(status?.currentBranch ?? "（游离 HEAD）").font(.headline)
            }
            if let detail = headerDetail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var headerDetail: String? {
        var detail: [String] = []
        if let base = status?.baseRef { detail.append("基线 \(base)") }
        if let ahead = status?.ahead, ahead > 0 { detail.append("领先 \(ahead)") }
        if let behind = status?.behind, behind > 0 { detail.append("落后 \(behind)") }
        return detail.isEmpty ? nil : detail.joined(separator: " · ")
    }

    private func row(_ file: DiffFile) -> some View {
        let split = file.splitPath
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(split.name).fontWeight(.semibold).lineLimit(1)
                if !split.dir.isEmpty {
                    Text(split.dir).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            if file.isNew { badge("新增", DiffPalette.addText) }
            else if file.isDeleted { badge("删除", DiffPalette.removeText) }
            else if file.isRenamed { badge("重命名", DiffPalette.renamed) }
            if file.additions > 0 { Text("+\(formatCount(file.additions))").foregroundStyle(DiffPalette.addText) }
            if file.deletions > 0 { Text("−\(formatCount(file.deletions))").foregroundStyle(DiffPalette.removeText) }
        }
        .font(.callout.monospacedDigit())
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let status = try await store.checkoutStatus(of: ref, cwd: cwd)
            self.status = status
            if let error = status.error, status.isGit, !error.isEmpty { throw ChangesError(message: error) }
            guard status.isGit else { failure = nil; return }
            // Without a base there is nothing to compare against.
            if status.baseRef == nil && mode == .base { mode = .uncommitted; return }
            diff = try await store.checkoutDiff(of: ref, cwd: cwd, mode: mode)
            failure = nil
        } catch is CancellationError {
        } catch {
            failure = (error as? ChangesError)?.message ?? error.localizedDescription
        }
    }

    private struct ChangesError: Error { var message: String }
}
