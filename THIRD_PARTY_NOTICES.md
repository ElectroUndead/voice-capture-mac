# Сторонний код

## Normal-Switcher

Переключение раскладки по клавише Fn / 🌐 (`FnTap.swift`, `FnListener.swift`,
`LayoutCatalog.swift`, `FnSettingsSnapshot.swift`, `FnSettingsAccess.swift`,
`HIToolboxSettings.swift`, `SystemFnAction.swift`, `IndicatorPreference.swift`,
`GlobalIndicatorSettings.swift`, `SystemLanguageIndicator.swift`,
`FnLayoutSwitcher.swift` и тесты в `scripts/hotkey_tests/fn_layout_tests.swift`)
портировано из проекта
[Normal-Switcher](https://github.com/maaatheeew/Normal-Switcher).

Логика переписана и встроена в VoiceCapture: убраны отдельное окно, конфетти,
иконка в меню и логин-айтем, настройки живут в `AppSettings`, состояние — в меню
и окне настроек VoiceCapture.

```
MIT License

Copyright (c) 2026 Matthew Avgul

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
