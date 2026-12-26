import AppKit
import SwiftUI

/// 原生 AppKit 多行自适应回复输入框：
/// - `Enter` 直接提交（中文输入法候选组词期间自动避让，绝不误发）
/// - `Shift + Enter` / `Option + Enter` 插入换行并平滑增高（1~4 行自适应，超出自动滚动）
/// - `⌘V` 剪贴板为纯图片时触发附带截图回调，否则纯文本粘贴（去除富文本样式污染）
/// - 原生 `NSTextView` 首击即活，彻底杜绝非激活面板首击丢焦点问题
struct MultilineReplyInput: View {
    let placeholder: String
    @Binding var text: String
    var accentColor: Color = Color(red: 0.36, green: 0.94, blue: 0.58)
    var backgroundOpacity: Double = 0.52
    var minHeight: CGFloat = 24
    var maxHeight: CGFloat = 84
    var autoFocusTrigger: UUID? = nil
    var onFocusChanged: (Bool) -> Void = { _ in }
    var onPasteImage: (() -> Bool)? = nil
    var onSubmit: () -> Void

    @State private var contentHeight: CGFloat = 24
    @State private var isFocused: Bool = false

    var body: some View {
        let clampedH = max(minHeight, min(maxHeight, ceil(contentHeight)))
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .allowsHitTesting(false)
            }

            ReplyTextViewRepresentable(
                text: $text,
                measuredHeight: $contentHeight,
                isFocused: $isFocused,
                minHeight: minHeight,
                autoFocusTrigger: autoFocusTrigger,
                onFocusChanged: onFocusChanged,
                onPasteImage: onPasteImage,
                onSubmit: onSubmit
            )
            .frame(height: clampedH)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(backgroundOpacity), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isFocused ? accentColor.opacity(0.72) : Color.white.opacity(0.11),
                    lineWidth: isFocused ? 0.95 : 0.6
                )
        )
    }
}

private final class ReplyNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onPasteImage: (() -> Bool)?
    var onFocusStateChanged: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if !NSApp.isActive {
            if #available(macOS 14.0, *) {
                NSApp.activate()
            }
            NSApp.activate(ignoringOtherApps: true)
        }
        if let win = window, !win.isKeyWindow {
            win.makeKeyAndOrderFront(nil)
        }
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        inputContext?.activate()
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            inputContext?.activate()
            onFocusStateChanged?(true)
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusStateChanged?(false) }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // ⌘V：纯图片优先走草稿贴图，普通文字强制纯文本粘贴防止带入网页字体/背景色
        if event.keyCode == 9 && mods == .command {
            if onPasteImage?() == true {
                return
            }
            pasteAsPlainText(nil)
            return
        }

        // Return / Keypad Enter
        if event.keyCode == 36 || event.keyCode == 76 {
            // 中文/日文输入法正在组合候选词时，交由系统输入法确认上屏，绝不提前触发发送
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            // Shift+Enter 或 Option+Enter：插入换行
            if mods.contains(.shift) || mods.contains(.option) {
                insertNewline(nil)
                return
            }
            // 纯 Enter（无修饰键）：直接提交
            if mods.isEmpty {
                onSubmit?()
                return
            }
        }

        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        if onPasteImage?() == true {
            return
        }
        pasteAsPlainText(sender)
    }
}

private struct ReplyTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var isFocused: Bool
    let minHeight: CGFloat
    let autoFocusTrigger: UUID?
    let onFocusChanged: (Bool) -> Void
    let onPasteImage: (() -> Bool)?
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let textView = ReplyNSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: minHeight))
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.font = NSFont.systemFont(ofSize: 10.5)
        textView.textColor = .white
        textView.insertionPointColor = .white
        textView.textContainerInset = NSSize(width: 4, height: 5)
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.string = text

        let coord = context.coordinator
        textView.onSubmit = { coord.parent.onSubmit() }
        textView.onPasteImage = { coord.parent.onPasteImage?() ?? false }
        textView.onFocusStateChanged = { focused in
            DispatchQueue.main.async {
                coord.parent.isFocused = focused
                // 只上报真实输入焦点状态：草稿箱有留字但已失焦/收起时绝不谎报“正在打字”，防止永久锁死后台轮询与完成弹窗
                coord.parent.onFocusChanged(focused)
            }
        }

        scroll.documentView = textView
        context.coordinator.textView = textView
        DispatchQueue.main.async {
            coord.recalcHeight()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.textView else { return }
        tv.onSubmit = { context.coordinator.parent.onSubmit() }
        tv.onPasteImage = { context.coordinator.parent.onPasteImage?() ?? false }

        // 输入法组词期间绝不强行覆写 string，避免打断拼音/五笔候选框
        if !tv.hasMarkedText(), tv.string != text {
            tv.string = text
            DispatchQueue.main.async {
                context.coordinator.recalcHeight()
            }
        }

        // 全局快捷键盲操呼出 / 拖拽图片直喂 AI 时自动聚焦输入框并激活中英文输入法
        if let trigger = autoFocusTrigger, context.coordinator.lastAutoFocusTrigger != trigger {
            context.coordinator.lastAutoFocusTrigger = trigger
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak tv] in
                guard let tv, let win = tv.window else { return }
                if !NSApp.isActive {
                    if #available(macOS 14.0, *) {
                        NSApp.activate()
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
                if !win.isKeyWindow {
                    win.makeKeyAndOrderFront(nil)
                }
                win.makeFirstResponder(tv)
                tv.inputContext?.activate()
                tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ReplyTextViewRepresentable
        weak var textView: ReplyNSTextView?
        var lastAutoFocusTrigger: UUID? = nil

        init(parent: ReplyTextViewRepresentable) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            let current = tv.string
            if parent.text != current {
                parent.text = current
            }
            if !current.isEmpty {
                parent.onFocusChanged(true)
            }
            recalcHeight()
        }

        func recalcHeight() {
            guard let tv = textView,
                  let layoutManager = tv.layoutManager,
                  let container = tv.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            let target = max(parent.minHeight, used.height + tv.textContainerInset.height * 2)
            if abs(parent.measuredHeight - target) >= 1 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = target
                }
            }
        }
    }
}
