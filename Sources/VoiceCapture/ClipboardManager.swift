import AppKit
import CoreGraphics
import Foundation

/// Работа с буфером обмена и авто-вставка (Cmd+V) во внешнее приложение.
final class ClipboardManager {

    /// Своя очередь для синтетических клавиш.
    ///
    /// Раньше зазоры между Cmd↓ и V↓ шли через `DispatchQueue.main.asyncAfter`.
    /// Главный поток в этот момент занят вставкой текста (layout, анимация
    /// оверлея, запись истории), зазоры растягивались на сотни миллисекунд, и
    /// Command оставался «нажатым» уже тогда, когда пользователь начинал печатать
    /// следующую фразу. Первая же буква уходила в целевое приложение как Cmd+буква
    /// (для русской раскладки «н» — это физическая клавиша Y, то есть Cmd+Y).
    private let keyQueue = DispatchQueue(
        label: "com.ivol.voicecapture.paste-keys", qos: .userInteractive)

    private let commandKeyCode: CGKeyCode = 55  // left Command
    private let vKeyCode: CGKeyCode = 9  // "v"

    /// Скопировать текст в буфер обмена.
    func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Эмулировать Cmd+V для вставки в активное приложение.
    /// Требует разрешения Accessibility.
    func paste() {
        releaseStuckCommand()
        postCmdV()
    }

    /// Снять «залипший» Command, если система считает его нажатым, а железо — нет.
    ///
    /// Такой рассинхрон появляется, когда синтетический Cmd↑ пришёл раньше, чем
    /// пользователь отпустил физический Command: дальнейшие нажатия получают флаг
    /// Command и превращаются в чужие хоткеи (Cmd+Y и подобные).
    func releaseStuckCommand() {
        let session = CGEventSource.flagsState(.combinedSessionState)
        guard session.contains(.maskCommand) else { return }
        let hardware = CGEventSource.flagsState(.hidSystemState)
        guard !hardware.contains(.maskCommand) else { return }

        guard let src = CGEventSource(stateID: .hidSystemState),
            let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: commandKeyCode, keyDown: false)
        else { return }
        cmdUp.flags = []
        cmdUp.post(tap: .cghidEventTap)
        NSLog("[Clipboard] снял залипший Command")
    }

    /// Отправить Cmd+V через CGEvent ПОЛНОЙ последовательностью клавиш:
    /// Cmd↓ → V↓ → V↑ → Cmd↑.
    ///
    /// Почему так: браузеры (Chrome/Safari/Electron) часто игнорируют
    /// «V с выставленным flag .maskCommand», если перед этим не было
    /// реального keyDown самой клавиши Command. Нативные Cocoa-поля
    /// (редакторы) принимают и упрощённый вариант, поэтому раньше «через раз»
    /// падало именно в браузере. Полная последовательность с явными
    /// нажатием/отпусканием Command делает вставку стабильной везде.
    ///
    /// Если Command уже нажат физически (пользователь ещё держит хоткей),
    /// синтетические Cmd↓/Cmd↑ не отправляются: они ломают состояние модификатора.
    private func postCmdV() {
        guard let src = CGEventSource(stateID: .combinedSessionState),
            let vDown = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: true),
            let vUp = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: false)
        else {
            NSLog("[Clipboard] Не удалось создать CGEvent — пробую AppleScript")
            pasteViaAppleScript()
            return
        }

        // Флаг Command держим выставленным на всех событиях, пока Command «нажат».
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        let loc: CGEventTapLocation = .cghidEventTap

        let commandHeld = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
        var cmdUpEvent: CGEvent?
        if !commandHeld, let cmdDown = CGEvent(
            keyboardEventSource: src, virtualKey: commandKeyCode, keyDown: true),
            let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: commandKeyCode, keyDown: false)
        {
            // Cmd↓ сразу, без зазора на занятом главном потоке.
            cmdDown.flags = .maskCommand
            cmdUp.flags = .maskCommand
            cmdDown.post(tap: loc)
            cmdUpEvent = cmdUp
        }

        // V↓ через короткий зазор, чтобы цель успела «увидеть» зажатый Command.
        keyQueue.asyncAfter(deadline: .now() + 0.012) {
            vDown.post(tap: loc)
            // V↑
            self.keyQueue.asyncAfter(deadline: .now() + 0.03) {
                vUp.post(tap: loc)
                // Cmd↑ — отпускаем модификатор в самом конце, но в пределах ~50 мс.
                if let cmdUpEvent {
                    self.keyQueue.asyncAfter(deadline: .now() + 0.012) {
                        cmdUpEvent.post(tap: loc)
                    }
                }
            }
        }
        NSLog(
            "[Clipboard] Cmd+V отправлен (CGEvent: \(commandHeld ? "V↓ V↑ при зажатом Cmd" : "Cmd↓ V↓ V↑ Cmd↑"))"
        )
    }

    /// Запасной механизм вставки через System Events (если CGEvent недоступен).
    private func pasteViaAppleScript() {
        let script = "tell application \"System Events\" to keystroke \"v\" using command down"
        var error: NSDictionary?
        if let apple = NSAppleScript(source: script) {
            apple.executeAndReturnError(&error)
            if let error = error {
                NSLog("[Clipboard] AppleScript-вставка не удалась: \(error)")
            } else {
                NSLog("[Clipboard] Cmd+V отправлен (AppleScript)")
            }
        }
    }
}
