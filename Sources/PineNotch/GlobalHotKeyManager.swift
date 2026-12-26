import Carbon.HIToolbox
import Foundation

/// 零后台功耗 macOS 原生 Carbon 全局快捷键管理器：
/// - 基于内核级 RegisterEventHotKey 分发，静默态 0% CPU，无需「输入监控」隐私权限，全屏应用下 100% 稳定触发
/// - 支持运行时热切换组合键预设（⌘⇧Space / ⌥Space / ⌃⇧Space / 关闭）
@MainActor
final class GlobalHotKeyManager {
    enum Preset: String, CaseIterable, Identifiable {
        case cmdShiftSpace = "cmdShiftSpace"
        case optionSpace = "optionSpace"
        case ctrlShiftSpace = "ctrlShiftSpace"
        case off = "off"

        var id: String { rawValue }

        var displayLabel: String {
            switch self {
            case .cmdShiftSpace: return "⌘⇧Space"
            case .optionSpace: return "⌥Space"
            case .ctrlShiftSpace: return "⌃⇧Space"
            case .off: return "关闭"
            }
        }

        var keyCode: UInt32 {
            UInt32(kVK_Space)
        }

        var carbonModifiers: UInt32 {
            switch self {
            case .cmdShiftSpace: return UInt32(cmdKey | shiftKey)
            case .optionSpace: return UInt32(optionKey)
            case .ctrlShiftSpace: return UInt32(controlKey | shiftKey)
            case .off: return 0
            }
        }
    }

    private static var activeCallback: (@MainActor () -> Void)?
    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private let signature: OSType = 0x504E5443 // 'PNTC'
    private let hotKeyID: UInt32 = 1

    var onTrigger: (@MainActor () -> Void)? {
        didSet { Self.activeCallback = onTrigger }
    }

    @discardableResult
    func apply(presetRaw: String) -> Bool {
        let preset = Preset(rawValue: presetRaw) ?? .cmdShiftSpace
        unregisterHotKey()
        guard preset != .off else { return true }

        ensureEventHandlerInstalled()
        let hkID = EventHotKeyID(signature: signature, id: hotKeyID)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            preset.keyCode,
            preset.carbonModifiers,
            hkID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRef = ref
            return true
        }
        return false
    }

    func unregisterAll() {
        unregisterHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        Self.activeCallback = nil
    }

    private func unregisterHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func ensureEventHandlerInstalled() {
        guard eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, eventRef, _ -> OSStatus in
            guard let eventRef else { return noErr }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                eventRef,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard err == noErr, hkID.id == 1 else { return noErr }
            Task { @MainActor in
                GlobalHotKeyManager.activeCallback?()
            }
            return noErr
        }
        var handler: EventHandlerRef?
        if InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec, nil, &handler) == noErr {
            eventHandlerRef = handler
        }
    }
}
