import Foundation

/// Файловый замок на один процесс. Держится открытым весь жизненный цикл и снимается
/// при выходе или явном `release()` (нужно перед перезапуском, чтобы новая копия
/// успела взять замок).
enum InstanceLock {
    private static var descriptor: Int32 = -1

    static var isHeld: Bool { descriptor >= 0 }

    /// `true`, если замок взят нами; `false` — файл уже заперт другим процессом.
    static func acquire(path: String) -> Bool {
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(
            atPath: directory, withIntermediateDirectories: true)

        let fd = open(path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        descriptor = fd
        return true
    }

    static func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}
