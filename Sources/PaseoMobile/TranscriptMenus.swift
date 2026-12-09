import Photos
import PaseoCore
import UIKit

/// What 选择文本 shows: the kind of message, when it was sent, and its text.
struct TranscriptSelection {
    var title: String
    var date: Date?
    var text: String
}

/// The long-press menu of a transcript row, built from its timeline row (`MessageMenu` decides the items).
@MainActor
enum TranscriptMenus {
    struct Context {
        let ref: AgentRef
        let timeline: TimelineModel
        let store: AppStore
        let images: TranscriptImageLoader?
        weak var view: NativeTranscriptView?
    }

    static func menu(for row: TranscriptRowModel, in context: Context) -> UIMenu? {
        let source = row.source.flatMap { id in context.timeline.buffer.rows.last { $0.id == id } }
        guard let subject = MessageMenu.subject(rowKind: row.kind, timelineKind: source?.kind, messageId: source?.messageId) else {
            return nil
        }
        if subject == .image {
            guard let picture = row.image, case .ready = picture.state else { return nil }
            return imageMenu(picture.source, row: row, in: context)
        }
        guard let source else { return nil }
        let raw = subject == .work ? TranscriptHost.text(for: source.id, in: context.timeline) : source.text
        let agent = context.store.agent(context.ref)
        var canEdit = context.store.allowsMutations && agent != nil
        #if DEBUG
        // Screenshots run read-only; this shows the write items (their actions stay refused).
        if UserDefaults.standard.bool(forKey: "PaseoMenuEditable") { canEdit = true }
        #endif
        let items = MessageMenu.items(for: subject, text: raw, rewindModes: agent?.rewindModes ?? [], canEdit: canEdit)
        guard !items.isEmpty else { return nil }
        // Replies copy and select as rendered text; everything else as written.
        let shown = subject == .assistant ? MessageText.plain(raw) : raw
        let selection = TranscriptSelection(title: title(subject, source), date: date(source.time), text: shown)
        let view = context.view
        var copying: [UIMenuElement] = []
        var acting: [UIMenuElement] = []
        var destructive: [UIMenuElement] = []
        for item in items {
            switch item {
            case .copy:
                copying.append(UIAction(title: "复制", image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = shown
                    view?.confirmCopied("已复制")
                })
            case .copyMarkdown:
                copying.append(UIAction(title: "复制为 Markdown", image: UIImage(systemName: "text.document")) { _ in
                    UIPasteboard.general.string = raw
                    view?.confirmCopied("已复制 Markdown")
                })
            case .copyCode(let blocks):
                let actions = blocks.map { block in
                    UIAction(title: block.title, image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
                        UIPasteboard.general.string = block.code
                        view?.confirmCopied("已复制代码")
                    }
                }
                copying.append(blocks.count == 1
                    ? UIAction(title: "复制代码", subtitle: blocks[0].title,
                               image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
                        UIPasteboard.general.string = blocks[0].code
                        view?.confirmCopied("已复制代码")
                    }
                    : UIMenu(title: "复制代码", image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"), children: actions))
            case .selectText:
                acting.append(UIAction(title: "选择文本", image: UIImage(systemName: "character.cursor.ibeam")) { _ in
                    view?.presentSelection(selection)
                })
            case .editResend:
                acting.append(UIAction(title: "编辑后重发", image: UIImage(systemName: "pencil")) { [store = context.store, ref = context.ref] _ in
                    store.fillComposer(ref, text: raw, reason: .edit)
                })
            case .share:
                acting.append(UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                    view?.presentShare([shown], from: row)
                })
            case .rewind(let modes):
                let children = modes.map { mode in
                    UIAction(title: mode.title, attributes: .destructive) { _ in
                        confirmRewind(mode, to: source, row: row, in: context)
                    }
                }
                destructive.append(UIMenu(title: "回退到此处", image: UIImage(systemName: "arrow.uturn.backward"),
                                          options: .destructive, children: children))
            case .copyImage, .saveImage, .shareImage:
                break
            }
        }
        return UIMenu(children: [copying, acting, destructive].filter { !$0.isEmpty }.map {
            UIMenu(options: .displayInline, children: $0)
        })
    }

    private static func confirmRewind(_ mode: RewindMode, to source: TimelineRow, row: TranscriptRowModel, in context: Context) {
        guard let messageId = source.messageId else { return }
        let restore = mode.restoresComposer ? "\n消息原文会放回输入框。" : ""
        context.view?.confirm(title: "回退到此处？", message: mode.consequence + restore + "\n此操作无法撤销。",
                              action: mode.title, from: row) { [store = context.store, ref = context.ref, weak view = context.view] in
            Task {
                do {
                    try await store.rewind(ref, to: messageId, mode: mode)
                    if mode.restoresComposer { store.fillComposer(ref, text: source.text, reason: .rewind) }
                    view?.confirmCopied("已回退")
                } catch {
                    view?.presentFailure("回退失败", error.localizedDescription)
                }
            }
        }
    }

    private static func imageMenu(_ source: String, row: TranscriptRowModel, in context: Context) -> UIMenu {
        let images = context.images
        let view = context.view
        func image() async -> UIImage? {
            guard let data = try? await images?.data(for: source) else { return nil }
            return UIImage(data: data)
        }
        return UIMenu(children: [
            UIAction(title: "复制图片", image: UIImage(systemName: "doc.on.doc")) { _ in
                Task {
                    guard let picture = await image() else { return view?.presentFailure("无法复制图片", "图片还没有读到") ?? () }
                    UIPasteboard.general.image = picture
                    view?.confirmCopied("已复制图片")
                }
            },
            UIAction(title: "存储到相册", image: UIImage(systemName: "square.and.arrow.down")) { _ in
                Task {
                    guard let picture = await image() else { return view?.presentFailure("无法存储图片", "图片还没有读到") ?? () }
                    guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
                        view?.presentFailure("无法存储图片", "请在“设置”里允许 Paseo 添加照片")
                        return
                    }
                    do {
                        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAsset(from: picture) }
                        view?.confirmCopied("已存储到相册")
                    } catch {
                        view?.presentFailure("无法存储图片", error.localizedDescription)
                    }
                }
            },
            UIAction(title: "分享", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                Task {
                    guard let picture = await image() else { return }
                    view?.presentShare([picture], from: row)
                }
            },
        ])
    }

    private static func title(_ subject: MessageMenu.Subject, _ row: TimelineRow) -> String {
        switch subject {
        case .user: "我的消息"
        case .assistant: "回复"
        case .image: "图片"
        case .line: row.kind == .error ? "错误" : "提示"
        case .work:
            switch row.kind {
            case .reasoning: "思考"
            case .todo: "任务列表"
            default: row.tool.map { "工具：\($0.name)" } ?? "工具调用"
            }
        }
    }

    private static func date(_ time: Double) -> Date? {
        time > 0 ? Date(timeIntervalSince1970: time / 1000) : nil
    }
}

/// 选择文本: the whole message, selectable, with 全选 and 复制 at the bottom and 完成 at the top.
final class TranscriptSelectionController: UIViewController {
    private let content: TranscriptSelection
    private let fontSize: CGFloat
    private let textView = UITextView()
    private var copyItem: UIBarButtonItem?

    init(content: TranscriptSelection, fontSize: CGFloat) {
        self.content = content
        self.fontSize = fontSize
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        textView.text = content.text
        textView.font = .systemFont(ofSize: fontSize)
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = .label
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        view = textView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = content.title
        if let date = content.date {
            navigationItem.subtitle = date.formatted(.dateTime.month().day().hour().minute())
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done, target: self, action: #selector(done))
        let copy = UIBarButtonItem(title: "复制", style: .plain, target: self, action: #selector(copyText))
        copyItem = copy
        toolbarItems = [
            UIBarButtonItem(title: "全选", style: .plain, target: self, action: #selector(selectAll)),
            .flexibleSpace(),
            copy,
        ]
        navigationController?.isToolbarHidden = false
    }

    @objc private func done() { dismiss(animated: true) }

    @objc override func selectAll(_ sender: Any?) {
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: 0, length: (textView.text as NSString).length)
    }

    /// The selection, or everything when nothing is selected.
    @objc private func copyText() {
        let range = textView.selectedRange
        let text = textView.text as NSString
        UIPasteboard.general.string = range.length > 0 ? text.substring(with: range) : content.text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        copyItem?.title = "已复制"
        UIAccessibility.post(notification: .announcement, argument: "已复制")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyItem?.title = "复制"
        }
    }
}

/// The copy note's capsule.
final class PaddedLabel: UILabel {
    private let padding = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: padding)) }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = super.sizeThatFits(size)
        return CGSize(width: fitted.width + padding.left + padding.right, height: fitted.height + padding.top + padding.bottom)
    }
}
