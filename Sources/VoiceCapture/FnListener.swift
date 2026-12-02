// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import AppKit

/// Слушает одиночный tap клавиши Fn / 🌐 и переключает раскладку.
///
/// Используются именно NSEvent-мониторы (наблюдение, не перехват), поэтому они
/// не конфликтуют с CGEventTap хоткея записи: клавиша Fn остаётся доступной
/// системе и активному приложению, а Fn + стрелки / Delete / F-клавиши
/// продолжают работать как обычно.
final class FnListener {
    static let fnKeyCode: UInt16 = 63

    private let catalog: LayoutCatalog
    private var tap = FnTap()
    private var globalMonitor: Any?
    private var localMonitor: Any?

    /// Последняя переключённая раскладка — для меню и логов.
    private(set) var lastSwitchedTo: String?

    var isRunning: Bool { globalMonitor != nil }

    init(catalog: LayoutCatalog) {
        self.catalog = catalog
    }

    /// Возвращает false, если система не дала поставить глобальный монитор
    /// (нет доступа Accessibility) — тогда переключение работать не будет.
    @discardableResult
    func start() -> Bool {
        stop()
        let masks: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .systemDefined]
        guard
            let global = NSEvent.addGlobalMonitorForEvents(matching: masks, handler: {
                [weak self] event in
                self?.consume(event)
            })
        else { return false }
        globalMonitor = global
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: masks) { [weak self] event in
            self?.consume(event)
            return event
        }
        return true
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        tap.cancel()
    }

    // MARK: - Events

    private func consume(_ event: NSEvent) {
        if event.type == .systemDefined {
            // Служебные события Fn (subtype 8) не трогаем: их обрабатывает система.
            return
        }
        if event.type == .flagsChanged, event.keyCode == Self.fnKeyCode {
            if event.modifierFlags.contains(.function) {
                let others = event.modifierFlags.intersection([.shift, .control, .option, .command])
                tap.down(destination: catalog.destination(), withModifiers: !others.isEmpty)
            } else if let destination = tap.up() {
                let before = catalog.selectedID() ?? "?"
                let ok = catalog.choose(destination)
                let after = catalog.selectedID() ?? "?"
                let known = catalog.layouts().map(\.id).joined(separator: ", ")
                let line = "chose=\(destination) ok=\(ok) was=\(before) now=\(after) known=[\(known)]\n"
                if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: "/tmp/vc_fn_debug.log")) {
                    h.seekToEndOfFile()
                    h.write(Data(line.utf8))
                    try? h.close()
                }
                if ok {
                    lastSwitchedTo = catalog.currentShortName
                    VCLog.app.info("Fn tap: switched layout")
                } else {
                    VCLog.app.error("Fn tap: could not switch layout")
                }
            }
            return
        }
        // Любая другая клавиша (или модификатор) во время удержания Fn — это сочетание.
        tap.usedInChord()
    }
}
