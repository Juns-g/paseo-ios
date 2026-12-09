import PaseoCore
import SwiftTerm
import SwiftUI
import UIKit

// MARK: - Terminal list

/// The workspace's daemon terminals: attach to one, start a new one, or end one.
struct TerminalListView: View {
    let place: WorkspacePlace
    @Environment(AppStore.self) private var store
    /// Kept through drops and reloads (see `RetainedLoad`).
    @State private var terminals = RetainedLoad<[TerminalInfo]>()
    @State private var creating = false
    @State private var path: [TerminalInfo] = []
    @State private var killing: TerminalInfo?
    @State private var actionError: String?

    private var session: HostSession? { store.sessions[place.hostID] }
    private var isConnected: Bool { session?.connection == .connected }
    /// Connected, or only briefly away: loads key off this, so a drop doesn't reload or clear the list.
    private var isOnline: Bool { session?.isOnline ?? false }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .toolsChrome(title: place.title, place: place)
                .toolbar {
                    // An empty list has its own 新建终端 button in the middle; + only joins it once there's a list.
                    if terminals.value?.isEmpty == false {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("新建终端", systemImage: "plus") { Task { await create() } }
                                .disabled(creating || !isConnected)
                                .keyboardShortcut("t", modifiers: .command)
                        }
                    }
                }
                .navigationDestination(for: TerminalInfo.self) { terminal in
                    TerminalScreen(place: place, terminal: terminal) { killing = terminal }
                }
        }
        .task(id: isOnline) { if isOnline { await load() } }
        .confirmationDialog("结束这个终端？", isPresented: .init(get: { killing != nil }, set: { if !$0 { killing = nil } }),
                            titleVisibility: .visible, presenting: killing) { terminal in
            Button("结束终端", role: .destructive) { Task { await kill(terminal) } }
        } message: { terminal in
            Text("“\(terminal.displayTitle)”里正在运行的程序会被终止。")
        }
        .alert("操作失败", isPresented: .init(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch terminals.display(isOffline: session?.isOffline ?? true) {
        case .failed(let failure):
            ContentUnavailableView {
                Label("无法读取终端", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("重试") { Task { await load() } }.buttonStyle(.glass)
            }
        case .loaded(let terminals):
            if terminals.isEmpty {
                ContentUnavailableView {
                    Label("没有终端", systemImage: "apple.terminal")
                } description: {
                    Text(PathDisplay.abbreviated(place.cwd)).font(.footnote.monospaced())
                        .lineLimit(1).truncationMode(.middle)
                } actions: {
                    Button("新建终端") { Task { await create() } }
                        .buttonStyle(.glassProminent)
                        .disabled(creating || !isConnected)
                        .keyboardShortcut("t", modifiers: .command)
                }
            } else {
                List {
                    ForEach(terminals) { terminal in
                        NavigationLink(value: terminal) { row(terminal) }
                            .swipeActions {
                                Button("结束", systemImage: "xmark.circle", role: .destructive) { killing = terminal }
                            }
                            .contextMenu {
                                Button("结束终端", systemImage: "xmark.circle", role: .destructive) { killing = terminal }
                            }
                    }
                }
                .refreshable { await load() }
            }
        case .offline:
            ContentUnavailableView {
                Label("主机未连接", systemImage: "wifi.slash")
            } description: {
                Text("连上主机后会列出这个工作区的终端。")
            } actions: {
                Button("重新连接") { session?.reconnectIfNeeded() }
                    .buttonStyle(.glassProminent)
            }
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ terminal: TerminalInfo) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(terminal.displayTitle).lineLimit(1)
                if let cwd = terminal.cwd, cwd != place.cwd {
                    Text(PathDisplay.abbreviated(cwd)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        } icon: {
            Image(systemName: "apple.terminal")
        }
    }

    private func load() async {
        guard let session else { return }
        do {
            // By directory: the daemon then lists every terminal under it, whichever conversation's
            // workspace it was made in (with a workspace id it lists only that workspace's).
            terminals.succeed(try await session.listTerminals(cwd: place.cwd, workspaceId: nil))
        } catch {
            terminals.fail(error.localizedDescription)
        }
    }

    private func create() async {
        guard let session else { return }
        creating = true
        defer { creating = false }
        do {
            let terminal = try await session.createTerminal(cwd: place.cwd, workspaceId: place.workspaceId, rows: nil, cols: nil)
            if terminals.value == nil { terminals.succeed([terminal]) } else { terminals.modify { $0.append(terminal) } }
            path = [terminal]
        } catch where !BridgeError.isReadOnly(error) {
            actionError = error.localizedDescription
        } catch {}
    }

    private func kill(_ terminal: TerminalInfo) async {
        guard let session else { return }
        do {
            try await session.killTerminal(terminal.id)
            terminals.modify { $0.removeAll { $0.id == terminal.id } }
            if path.last == terminal { path.removeLast() }
        } catch where !BridgeError.isReadOnly(error) {
            actionError = error.localizedDescription
        } catch {}
    }
}

// MARK: - Terminal screen

/// One terminal, full screen: SwiftTerm draws it; keys (software, accessory row, hardware) go back
/// to the daemon. Leaving the screen detaches; the terminal keeps running on the host.
struct TerminalScreen: View {
    let place: WorkspacePlace
    let terminal: TerminalInfo
    let onKill: () -> Void
    @Environment(AppStore.self) private var store
    @State private var connection: TerminalConnection?
    @State private var title: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let connection {
                // A small margin so the prompt isn't flush with the screen edge; SwiftTerm recomputes its
                // columns from the narrower frame (and the daemon gets that size).
                SwiftTermHost(connection: connection, title: $title)
                    .padding(.horizontal, 12)
                    .padding(.top, 2)
                    .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .overlay(alignment: .top) { if let connection { banner(connection.state) } }
        .navigationTitle(title ?? terminal.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        // The whole screen for the terminal and keyboard; back returns to the tab.
        .toolbar(.hidden, for: .tabBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("更多", systemImage: "ellipsis") {
                    if case .failed = connection?.state { Button("重新连接", systemImage: "arrow.clockwise") { connection?.retry() } }
                    Button("结束终端", systemImage: "xmark.circle", role: .destructive, action: onKill)
                }
            }
        }
        .task(id: store.sessions[place.hostID].map(ObjectIdentifier.init)) {
            connection = store.sessions[place.hostID]?.terminalConnection(terminal)
        }
        .onDisappear {
            connection?.detach()
            connection = nil
        }
    }

    @ViewBuilder
    private func banner(_ state: TerminalConnection.State) -> some View {
        let text: String? = switch state {
        case .live: nil
        case .attaching: "正在连接终端…"
        case .reconnecting: "连接已断开，正在恢复…"
        case .ended(let reason): reason.map { "终端已停止：\($0)" } ?? "终端已结束"
        case .failed(let message): "无法连接终端：\(message)"
        }
        if let text {
            Text(text)
                .font(.footnote)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 8)
                .transition(.opacity)
        }
    }
}

/// Hosts SwiftTerm's UIKit `TerminalView` and wires it to a `TerminalConnection`.
private struct SwiftTermHost: UIViewRepresentable {
    let connection: TerminalConnection
    @Binding var title: String?

    func makeCoordinator() -> Coordinator { Coordinator(title: $title) }

    func makeUIView(context: Context) -> TerminalView {
        let view = PaseoTerminalView(frame: .zero, font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        view.onControlByte = { [weak coordinator = context.coordinator] byte in coordinator?.sendControl(byte) }
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = UIColor(white: 0.9, alpha: 1)
        view.optionAsMetaKey = true
        view.terminalDelegate = context.coordinator
        let accessory = TerminalKeyRow(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        accessory.terminalView = view
        accessory.onKey = { [weak coordinator = context.coordinator] key in coordinator?.press(key) }
        view.inputAccessoryView = accessory
        context.coordinator.bind(view: view, accessory: accessory, connection: connection)
        DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: TerminalView, context: Context) {
        context.coordinator.title = $title
        if context.coordinator.connection !== connection {
            context.coordinator.bind(view: view, accessory: view.inputAccessoryView as? TerminalKeyRow, connection: connection)
        }
    }

    static func dismantleUIView(_ view: TerminalView, coordinator: Coordinator) {
        coordinator.connection?.onChunk = nil
        view.terminalDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        var title: Binding<String?>
        private(set) weak var connection: TerminalConnection?
        private weak var view: TerminalView?
        private weak var accessory: TerminalKeyRow?
        private var cursorKeys = CursorKeyModeTracker()
        private var started = false

        init(title: Binding<String?>) { self.title = title }

        func bind(view: TerminalView, accessory: TerminalKeyRow?, connection: TerminalConnection) {
            self.view = view
            self.accessory = accessory
            self.connection = connection
            started = false
            connection.onChunk = { [weak self] chunk in self?.feed(chunk) }
            startIfSized()
            // SwiftTerm reports a size only when it changes; if the first layout matches its default
            // grid nothing arrives, so attach with whatever it has shortly after.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.startIfSized(force: true) }
        }

        private func feed(_ chunk: TerminalChunk) {
            guard let view else { return }
            switch chunk {
            case .output(let data):
                cursorKeys.consume(data)
                view.feed(byteArray: ArraySlice(data))
            case .restore(let data):
                // A restore redraws from scratch: full reset (RIS), then the daemon's screen.
                let reset: [UInt8] = [0x1B, 0x63]
                cursorKeys.reset()
                cursorKeys.consume(data)
                view.feed(byteArray: ArraySlice(reset + data))
            case .exit:
                break
            }
        }

        /// Attaches once the view knows its size, so the daemon's restore is drawn for this grid.
        private func startIfSized(force: Bool = false) {
            guard !started, let view, let connection else { return }
            let size = view.terminalDimensions
            guard size.cols > 1, size.rows > 1, force || view.bounds.width > 0 else { return }
            started = true
            connection.start(rows: size.rows, cols: size.cols)
        }

        /// Ctrl applied to a letter an input method was about to compose (see `PaseoTerminalView`).
        func sendControl(_ byte: UInt8) {
            connection?.send([byte])
            view?.controlModifier = false
            accessory?.controlActive = false
        }

        func press(_ key: TerminalKey) {
            guard let connection else { return }
            connection.send(key.bytes(applicationCursor: cursorKeys.applicationCursor))
            view?.controlModifier = false
            accessory?.controlActive = false
        }

        // MARK: TerminalViewDelegate

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            MainActor.assumeIsolated {
                if started {
                    connection?.resize(rows: newRows, cols: newCols)
                } else {
                    startIfSized()
                }
            }
        }

        nonisolated func setTerminalTitle(source: TerminalView, title: String) {
            MainActor.assumeIsolated {
                let trimmed = title.trimmingCharacters(in: .whitespaces)
                self.title.wrappedValue = trimmed.isEmpty ? nil : trimmed
            }
        }

        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let bytes = Array(data)
            MainActor.assumeIsolated {
                connection?.send(bytes)
                // SwiftTerm clears its Ctrl latch after the key it applied to.
                accessory?.controlActive = view?.controlModifier ?? false
            }
        }

        nonisolated func scrolled(source: TerminalView, position: Double) {}

        nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

        nonisolated func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}

        nonisolated func clipboardCopy(source: TerminalView, content: Data) {
            let text = String(decoding: content, as: UTF8.self)
            MainActor.assumeIsolated { UIPasteboard.general.string = text }
        }
    }
}

// MARK: - Input method

/// SwiftTerm's `TerminalView`, made to type like a terminal under a CJK input method.
///
/// SwiftTerm 1.99.6 already turns off autocorrection, capitalisation, spell checking and smart
/// quotes / dashes / insert, but its `keyboardType` is a get-only `.default`, and neither it nor
/// `setMarkedText` is `open`. With Pinyin as the keyboard, a letter typed after the accessory's Ctrl
/// became composition ("c" → 吃 / 才 / 车) instead of ^C. So this subclass:
/// - asks for an English keyboard when it becomes first responder (`textInputMode`), the globe key
///   still switches;
/// - reports `asciiCapable` and no inline predictions (`keyboardType` / `inlinePredictionType`,
///   added to this subclass at run time because SwiftTerm's getter can't be overridden);
/// - while Ctrl is latched, takes the single letter an input method starts composing, sends its
///   control byte, and tells the keyboard the text changed so it drops the composition.
final class PaseoTerminalView: TerminalView {
    var onControlByte: ((UInt8) -> Void)?

    @objc var inlinePredictionType: UITextInlinePredictionType = .no

    override init(frame: CGRect, font: UIFont?) {
        Self.installInputOverrides
        super.init(frame: frame, font: font)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage?.hasPrefix("en") == true } ?? super.textInputMode
    }

    /// Returns true when it consumed `markedText` as Ctrl + letter.
    fileprivate func takeControlKey(_ markedText: String?) -> Bool {
        guard controlModifier, markedText != nil, markedTextRange == nil,
              let text = markedText, let byte = TerminalKey.control(text) else { return false }
        onControlByte?(byte)
        controlModifier = false
        // The keyboard re-reads the document: no marked text here, so its composition ends.
        inputDelegate?.textWillChange(self)
        inputDelegate?.textDidChange(self)
        return true
    }

    /// Runs once: Objective-C methods on this subclass only (SwiftTerm's own class is untouched).
    private static let installInputOverrides: Void = {
        let cls: AnyClass = PaseoTerminalView.self

        let keyboardType = #selector(getter: UITextInputTraits.keyboardType)
        if let original = class_getInstanceMethod(TerminalView.self, keyboardType) {
            let getter: @convention(block) (AnyObject) -> Int = { _ in UIKeyboardType.asciiCapable.rawValue }
            class_addMethod(cls, keyboardType, imp_implementationWithBlock(getter), method_getTypeEncoding(original))
        }

        let setMarked = #selector(UITextInput.setMarkedText(_:selectedRange:))
        if let original = class_getInstanceMethod(TerminalView.self, setMarked) {
            typealias SetMarked = @convention(c) (AnyObject, Selector, NSString?, NSRange) -> Void
            let inherited = unsafeBitCast(method_getImplementation(original), to: SetMarked.self)
            let replacement: @convention(block) (AnyObject, NSString?, NSRange) -> Void = { object, text, range in
                // UIKit calls text input on the main thread.
                let string = text as String?
                nonisolated(unsafe) let target = object
                let consumed = MainActor.assumeIsolated {
                    (target as? PaseoTerminalView)?.takeControlKey(string) ?? false
                }
                if !consumed { inherited(object, setMarked, text, range) }
            }
            class_addMethod(cls, setMarked, imp_implementationWithBlock(replacement), method_getTypeEncoding(original))
        }
    }()
}

// MARK: - Accessory key row

/// The key row above the software keyboard: Esc, Tab, a Ctrl latch, arrows (repeating while held)
/// and the symbols that are hard to reach on a phone keyboard. Hardware keyboards bypass it.
final class TerminalKeyRow: UIInputView {
    weak var terminalView: TerminalView?
    var onKey: ((TerminalKey) -> Void)?
    var controlActive = false {
        didSet { controlButton?.isSelected = controlActive; styleControl() }
    }

    private var controlButton: UIButton?
    private var repeatTimer: Timer?
    private static let keys: [TerminalKey] = [.escape, .tab, .left, .up, .down, .right, .pipe, .tilde, .slash, .dash]
    private let scroll = UIScrollView()
    /// Fades the row's trailing edge while more keys lie past it, so it reads as scrollable.
    private let fade = CAGradientLayer()

    init(frame: CGRect) {
        super.init(frame: frame, inputViewStyle: .keyboard)
        allowsSelfSizing = true
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 6
        stack.distribution = .fill
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false

        let control = makeButton("Ctrl")
        control.addAction(UIAction { [weak self] _ in self?.toggleControl() }, for: .touchUpInside)
        controlButton = control
        let escape = makeButton(TerminalKey.escape.label)
        bind(escape, to: .escape)
        stack.addArrangedSubview(escape)
        stack.addArrangedSubview(control)
        for key in Self.keys where key != .escape {
            let button = makeButton(key.label)
            bind(button, to: key)
            stack.addArrangedSubview(button)
        }
        let hide = makeButton(nil, symbol: "keyboard.chevron.compact.down")
        hide.addAction(UIAction { [weak self] _ in _ = self?.terminalView?.resignFirstResponder() }, for: .touchUpInside)
        hide.accessibilityLabel = "收起键盘"
        stack.addArrangedSubview(hide)

        scroll.showsHorizontalScrollIndicator = false
        scroll.delegate = self
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -5),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -10),
        ])
        // SwiftTerm resets its own Ctrl latch after applying it to a typed key.
        NotificationCenter.default.addObserver(forName: Notification.Name("SwiftTerm.TerminalView.controlModifierReset"),
                                               object: nil, queue: .main) { [weak self] note in
            let sender = note.object.map { ObjectIdentifier($0 as AnyObject) }
            MainActor.assumeIsolated {
                guard let self, let view = self.terminalView, sender == ObjectIdentifier(view) else { return }
                self.controlActive = false
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateFade()
    }

    /// Opaque up to the last 28 pt, then clear, unless the row already shows its end.
    fileprivate func updateFade() {
        let overflow = scroll.contentSize.width - scroll.bounds.width - scroll.contentOffset.x
        guard overflow > 4, scroll.bounds.width > 0 else {
            scroll.layer.mask = nil
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = scroll.bounds
        let edge = max(0, 1 - 28 / scroll.bounds.width)
        fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: edge), 1]
        scroll.layer.mask = fade
        CATransaction.commit()
    }

    private func makeButton(_ title: String?, symbol: String? = nil) -> UIButton {
        var config = UIButton.Configuration.gray()
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
        if let title {
            var text = AttributedString(title)
            text.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .medium)
            config.attributedTitle = text
        }
        if let symbol { config.image = UIImage(systemName: symbol) }
        config.baseForegroundColor = .label
        // One line, never squeezed: "Esc", "Ctrl" and "Tab" wrapped into vertical letters when the
        // stack compressed the buttons to share the row; the row scrolls instead.
        config.titleLineBreakMode = .byClipping
        let button = UIButton(configuration: config)
        button.titleLabel?.numberOfLines = 1
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: title.map { $0.count > 1 ? 52 : 40 } ?? 44).isActive = true
        return button
    }

    private func bind(_ button: UIButton, to key: TerminalKey) {
        button.accessibilityLabel = key.label
        if key.repeats {
            button.addAction(UIAction { [weak self] _ in self?.startRepeating(key) }, for: .touchDown)
            button.addAction(UIAction { [weak self] _ in self?.stopRepeating() },
                             for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        } else {
            button.addAction(UIAction { [weak self] _ in
                UIDevice.current.playInputClick()
                self?.onKey?(key)
            }, for: .touchUpInside)
        }
    }

    private func toggleControl() {
        UIDevice.current.playInputClick()
        controlActive.toggle()
        terminalView?.controlModifier = controlActive
    }

    private func styleControl() {
        guard let controlButton else { return }
        var config = controlButton.configuration
        config?.baseBackgroundColor = controlActive ? .tintColor : nil
        config?.baseForegroundColor = controlActive ? .white : .label
        controlButton.configuration = config
    }

    private func startRepeating(_ key: TerminalKey) {
        UIDevice.current.playInputClick()
        onKey?(key)
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onKey?(key) }
                }
            }
        }
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}

extension TerminalKeyRow: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFade() }
}

extension TerminalKeyRow: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
