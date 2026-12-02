// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Carbon
import Foundation

/// Раскладка ввода (источник ввода) в системном списке.
struct KeyboardLayout: Identifiable, Equatable {
    let id: String
    let name: String
    /// Короткая подпись для меню: EN, RU, DE…
    let shortName: String
}

/// Список включённых раскладок и переключение между ними через Text Input Sources API.
final class LayoutCatalog {
    /// Вызывается, когда система сообщает о смене выбранной раскладки.
    var onChange: (() -> Void)?

    private var observers: [NSObjectProtocol] = []

    init() {
        let center = DistributedNotificationCenter.default()
        for name in [
            "AppleSelectedInputSourcesChangedNotification",
            "AppleEnabledInputSourcesChangedNotification",
        ] {
            let observer = center.addObserver(
                forName: Notification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in
                self?.onChange?()
            }
            observers.append(observer)
        }
    }

    deinit {
        let center = DistributedNotificationCenter.default()
        for observer in observers { center.removeObserver(observer) }
    }

    /// Включённые раскладки, в порядке системного списка.
    func layouts() -> [KeyboardLayout] {
        let inputs = (TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource]) ?? []
        var seen = Set<String>()
        var result: [KeyboardLayout] = []
        for input in inputs {
            guard Self.isKeyboardLayout(input), Self.canSelect(input) else { continue }
            guard let id = Self.text(input, kTISPropertyInputSourceID) else { continue }
            if !seen.insert(id).inserted { continue }
            let name = Self.text(input, kTISPropertyLocalizedName) ?? id
            result.append(
                KeyboardLayout(id: id, name: name, shortName: Self.shortName(input: input, name: name)))
        }
        return result
    }

    func selectedID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return nil
        }
        return Self.text(source, kTISPropertyInputSourceID)
    }

    /// Раскладка, на которую переключит одиночный tap Fn: следующая по кругу.
    /// `nil`, если раскладка всего одна или ни одной.
    func destination() -> String? {
        let all = layouts()
        guard all.count > 1 else { return nil }
        let current = selectedID()
        guard let index = all.firstIndex(where: { $0.id == current }) else {
            return all.first?.id
        }
        return all[(index + 1) % all.count].id
    }

    @discardableResult
    func choose(_ id: String) -> Bool {
        guard
            let source = layouts().first(where: { $0.id == id }),
            let input = inputSource(id: source.id)
        else { return false }
        return TISSelectInputSource(input) == noErr
    }

    var currentShortName: String? {
        guard let current = selectedID() else { return nil }
        return layouts().first(where: { $0.id == current })?.shortName
    }

    // MARK: - Carbon helpers

    private func inputSource(id: String) -> TISInputSource? {
        let inputs = (TISCreateInputSourceList(nil, false)?.takeRetainedValue() as? [TISInputSource]) ?? []
        for input in inputs where Self.text(input, kTISPropertyInputSourceID) == id {
            return input
        }
        return nil
    }

    private static func isKeyboardLayout(_ input: TISInputSource) -> Bool {
        guard let category = object(input, kTISPropertyInputSourceCategory) as? String else {
            return false
        }
        return category == (kTISCategoryKeyboardInputSource as String)
    }

    private static func canSelect(_ input: TISInputSource) -> Bool {
        (object(input, kTISPropertyInputSourceIsSelectCapable) as? Bool) ?? false
    }

    private static func object(_ input: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let raw = TISGetInputSourceProperty(input, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
    }

    private static func text(_ input: TISInputSource, _ key: CFString) -> String? {
        object(input, key) as? String
    }

    /// «ru» / «en-US» → «RU» / «EN».
    private static func shortName(input: TISInputSource, name: String) -> String {
        if let languages = object(input, kTISPropertyInputSourceLanguages) as? [String],
            let first = languages.first
        {
            return String(first.prefix(2)).uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }
}
