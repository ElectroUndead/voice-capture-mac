// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import AppKit
import ApplicationServices

/// Включает/выключает переключение раскладки по одиночному tap Fn / 🌐.
///
/// Порядок важен и сохраняется как в Normal-Switcher:
/// 1. проверить Accessibility;
/// 2. поставить мониторы Fn (если не удалось — ничего не трогаем);
/// 3. занять системное действие Fn («Ничего не делать»);
/// 4. по желанию спрятать системный индикатор языка;
/// 5. следить, что Accessibility не отозвали, иначе всё вернуть и выключиться.
///
/// Всё, что меняется в системе, восстанавливается при выключении, выходе
/// и после падения (recover по сохранённой записи).
final class FnLayoutSwitcher {
    enum State: Equatable {
        case off
        case on
        case failed(String)
    }

    private let catalog = LayoutCatalog()
    private let listener: FnListener
    private let fnAction = SystemFnAction(access: HIToolboxSettings())
    private let indicator = SystemLanguageIndicator(access: GlobalIndicatorSettings())
    private var trustTimer: Timer?
    private var hidesIndicator = false

    private(set) var state: State = .off
    /// Вызывается при любом изменении состояния или раскладки — меню перерисуется.
    var onStateChange: (() -> Void)?

    init() {
        listener = FnListener(catalog: catalog)
        catalog.onChange = { [weak self] in self?.onStateChange?() }
    }

    var isActive: Bool { state == .on }
    var currentLayout: String? { catalog.currentShortName }
    var failureMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }

    /// Запуск приложения: сначала закрыть возможные хвосты прошлого падения.
    func restoreLeftovers() {
        do {
            try fnAction.recover()
        } catch {
            VCLog.app.error("Fn layout: could not restore Fn action — \(fnLayoutErrorMessage(error))")
        }
        do {
            try indicator.recover()
        } catch {
            VCLog.app.error("Fn layout: could not restore language indicator — \(fnLayoutErrorMessage(error))")
        }
    }

    @discardableResult
    func enable(hideIndicator: Bool) -> Bool {
        if isActive {
            if hideIndicator != hidesIndicator { applyIndicator(hideIndicator) }
            return true
        }
        guard AXIsProcessTrusted() else {
            state = .failed("нет доступа Accessibility")
            onStateChange?()
            return false
        }
        guard listener.start() else {
            state = .failed("не удалось слушать клавишу Fn")
            onStateChange?()
            return false
        }
        do {
            try fnAction.takeOver()
        } catch {
            listener.stop()
            state = .failed("Fn: \(fnLayoutErrorMessage(error))")
            onStateChange?()
            return false
        }
        hidesIndicator = hideIndicator
        applyIndicator(hideIndicator)

        state = .on
        startTrustWatch()
        VCLog.app.info("Fn layout switching enabled")
        onStateChange?()
        return true
    }

    func disable() {
        stopTrustWatch()
        listener.stop()
        do {
            try fnAction.restore()
        } catch {
            VCLog.app.error("Fn layout: could not restore Fn action — \(fnLayoutErrorMessage(error))")
        }
        do {
            if hidesIndicator || indicator.hasPendingRecovery { try indicator.restore() }
        } catch {
            VCLog.app.error("Fn layout: could not restore language indicator — \(fnLayoutErrorMessage(error))")
        }
        hidesIndicator = false
        if state != .off {
            state = .off
            onStateChange?()
        }
    }

    /// Выход из приложения: те же действия, без лишних уведомлений меню.
    func shutdown() {
        disable()
    }

    // MARK: - Внутреннее

    private func applyIndicator(_ hide: Bool) {
        guard hide else {
            if indicator.hasPendingRecovery {
                do {
                    try indicator.restore()
                } catch {
                    VCLog.app.error(
                        "Fn layout: could not restore language indicator — \(fnLayoutErrorMessage(error))")
                }
            }
            return
        }
        do {
            try indicator.start()
        } catch {
            // Индикатор — необязательная часть: переключение раскладки важнее.
            VCLog.app.error("Fn layout: could not hide language indicator — \(fnLayoutErrorMessage(error))")
        }
    }

    private func startTrustWatch() {
        stopTrustWatch()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !AXIsProcessTrusted() {
                VCLog.app.error("Fn layout: accessibility revoked, switching off")
                self.disable()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        trustTimer = timer
    }

    private func stopTrustWatch() {
        trustTimer?.invalidate()
        trustTimer = nil
    }
}

/// Человекочитаемая причина ошибки Fn/индикатора.
private func fnLayoutErrorMessage(_ error: Error) -> String {
    if let fn = error as? FnControlError { return fn.message }
    switch error as? IndicatorControlError {
    case .unavailable: return "система не отдаёт настройку индикатора"
    case .readFailed: return "не удалось прочитать настройку индикатора"
    case .writeFailed: return "не удалось изменить настройку индикатора"
    case .recoveryFailed: return "не удалось вернуть индикатор языка"
    case nil: return "\(error)"
    }
}

