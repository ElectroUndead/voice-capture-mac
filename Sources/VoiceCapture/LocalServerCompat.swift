import Foundation

/// Совместимость с прежним временным мостом `--stt-bridge`.
///
/// Раньше VoiceCapture поднимала отдельный headless-процесс с собственным
/// HTTP-сервером на порту 18099. Теперь распознавание отдаёт `LocalASRServer`
/// (порт 8791, настройка в меню), а этот флаг остаётся алиасом: он запускает
/// тот же сервер на прежнем порту, чтобы не ломать внешние скрипты.
enum LocalServerCompat {
    static let bridgeArgument = "--stt-bridge"
    static let bridgePort: UInt16 = 18099
}
