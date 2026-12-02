// Портировано из Normal-Switcher — https://github.com/maaatheeew/Normal-Switcher
// MIT License, Copyright (c) 2026 Matthew Avgul (см. THIRD_PARTY_NOTICES.md).
import Foundation

/// Одно нажатие Fn / 🌐: короткий tap переключает раскладку, а Fn в составе
/// сочетания (Fn + стрелки, Fn + Delete и т.п.) не переключает ничего.
///
/// Куда переключать, решается в момент нажатия: если за время удержания
/// пользователь нажал другую клавишу или уже держал модификатор, нажатие
/// считается сочетанием.
struct FnTap {
    private var held = false
    private var chord = false
    private var destination: String?

    /// Fn нажат. `destination` — id раскладки, на которую переключимся, если это окажется tap.
    mutating func down(destination: String?, withModifiers: Bool) {
        guard !held else { return }
        held = true
        chord = withModifiers
        self.destination = destination
    }

    /// Во время удержания Fn нажата другая клавиша — это сочетание, не tap.
    mutating func usedInChord() {
        if held { chord = true }
    }

    /// Fn отпущен. Возвращает id раскладки, если это был одиночный tap.
    mutating func up() -> String? {
        let result = held && !chord ? destination : nil
        self = FnTap()
        return result
    }

    mutating func cancel() {
        self = FnTap()
    }
}
