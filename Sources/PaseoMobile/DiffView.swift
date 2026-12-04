// Adapted from monocode-native/mobile/src/features/changes/DiffScreen.tsx and diffTheme.ts (MIT, Copyright (c) 2026 Nick and contributors).
import PaseoCore
import SwiftUI
import UIKit

/// Diff colours (the desktop's diff-add / diff-del tokens), darker text in light mode.
enum DiffPalette {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static let addText = dynamic(light: rgb(0x047857), dark: rgb(0x6EE7B7))
    static let removeText = dynamic(light: rgb(0xBE123C), dark: rgb(0xFDA4AF))
    static let modified = dynamic(light: rgb(0xB45309), dark: rgb(0xFBBF24))
    static let addRow = Color(UIColor(red: 16 / 255, green: 185 / 255, blue: 129 / 255, alpha: 0.15))
    static let removeRow = Color(UIColor(red: 244 / 255, green: 63 / 255, blue: 94 / 255, alpha: 0.15))
    static let addGutter = Color(UIColor(red: 16 / 255, green: 185 / 255, blue: 129 / 255, alpha: 0.25))
    static let removeGutter = Color(UIColor(red: 244 / 255, green: 63 / 255, blue: 94 / 255, alpha: 0.25))
    static let renamed = dynamic(light: rgb(0x0284C7), dark: rgb(0x38BDF8))
}

extension DiffFile {
    /// Folder and file name of the path.
    var splitPath: (dir: String, name: String) {
        guard let slash = path.lastIndex(of: "/") else { return ("", path) }
        return (String(path[..<slash]), String(path[path.index(after: slash)...]))
    }

    var isRenamed: Bool { oldPath != nil && oldPath != path && !isNew && !isDeleted }
}

func formatCount(_ n: Int) -> String { n.formatted(.number.grouping(.automatic)) }

/// One file's unified diff: line-number gutter, +/- sign, long lines pan sideways.
struct DiffView: View {
    let file: DiffFile

    private struct Row: Identifiable {
        enum Kind { case hunk, context, add, remove }
        let id: Int
        let kind: Kind
        let old: Int?
        let new: Int?
        let text: String
    }

    private var rows: [Row] {
        var rows: [Row] = []
        for hunk in file.hunks {
            rows.append(Row(id: rows.count, kind: .hunk, old: nil, new: nil,
                            text: "@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@"))
            var old = hunk.oldStart, new = hunk.newStart
            for line in hunk.lines {
                switch line.type {
                case "add":
                    rows.append(Row(id: rows.count, kind: .add, old: nil, new: new, text: line.content)); new += 1
                case "remove":
                    rows.append(Row(id: rows.count, kind: .remove, old: old, new: nil, text: line.content)); old += 1
                case "context":
                    rows.append(Row(id: rows.count, kind: .context, old: old, new: new, text: line.content)); old += 1; new += 1
                default: break
                }
            }
        }
        return rows
    }

    var body: some View {
        let split = file.splitPath
        Group {
            if file.status == "binary" {
                note("二进制文件")
            } else if file.status == "too_large" {
                note("文件太大，无法显示")
            } else if file.hunks.isEmpty {
                note("没有可显示的内容")
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { line($0) }
                    }
                    .frame(minWidth: 0, alignment: .leading)
                }
            }
        }
        .navigationTitle(split.name)
        .navigationSubtitle(split.dir.isEmpty ? "/" : split.dir)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func note(_ text: String) -> some View {
        ContentUnavailableView(text, systemImage: "doc")
    }

    @ViewBuilder
    private func line(_ row: Row) -> some View {
        let font = Font.system(size: 12.5, design: .monospaced)
        if row.kind == .hunk {
            Text(row.text).font(font).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.1))
        } else {
            let sign = row.kind == .add ? "+" : row.kind == .remove ? "−" : " "
            let tint: Color? = row.kind == .add ? DiffPalette.addRow : row.kind == .remove ? DiffPalette.removeRow : nil
            let gutter: Color? = row.kind == .add ? DiffPalette.addGutter : row.kind == .remove ? DiffPalette.removeGutter : nil
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text(row.old.map(String.init) ?? "").frame(width: 38, alignment: .trailing)
                    Text(row.new.map(String.init) ?? "").frame(width: 38, alignment: .trailing)
                }
                .font(font).foregroundStyle(.secondary)
                .padding(.trailing, 4)
                .background(gutter ?? Color.clear)
                Text(sign)
                    .font(font)
                    .foregroundStyle(row.kind == .add ? DiffPalette.addText : row.kind == .remove ? DiffPalette.removeText : .secondary)
                    .frame(width: 18)
                Text(row.text.isEmpty ? " " : row.text)
                    .font(font)
                    .foregroundStyle(row.kind == .context ? Color.secondary : Color.primary)
                    .fixedSize()
                    .padding(.trailing, 12)
            }
            .frame(minWidth: 0, alignment: .leading)
            .background(tint ?? Color.clear)
            .textSelection(.enabled)
        }
    }
}
