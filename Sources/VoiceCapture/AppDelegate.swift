import AVFoundation
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var settings = AppSettings.load()
    private let history = RecognitionHistory.shared

    private var statusItem: NSStatusItem!
    private let recorder = AudioRecorder()
    private let clipboard = ClipboardManager()
    private let statusUI = StatusController()
    /// Монитор хоткея существует только в GUI-процессе: у `--stt-bridge` его нет,
    /// поэтому все обращения опциональные — иначе сохранение настроек в мосту падало.
    private var hotkeys: GlobalHotkeyMonitor?
    private var settingsWC: SettingsWindowController?
    private lazy var appleTranslation = AppleTranslationService()
    private let todoWidget = TodoWidgetController()
    /// Фиксируется при отпускании хоткея: ⇧ удерживался → результат идёт в список дел.
    private var addCurrentResultAsTodo = false

    private var isProcessing = false
    private var discardPendingResult = false
    private var historyCycleIndex: Int?
    /// Фиксируется при отпускании основного хоткея: Option должен был удерживаться до конца.
    private var translateCurrentResult = false
    private var recordingStartedAt: Date?
    private var lastRecordingDuration: TimeInterval = 0
    private let workQueue = DispatchQueue(label: "voicecapture.work", qos: .userInitiated)
    private let prewarmQueue = DispatchQueue(label: "voicecapture.prewarm", qos: .utility)
    // Параллельная очередь для гонки (Local + Groq одновременно на разных потоках).
    private let raceQueue = DispatchQueue(
        label: "voicecapture.race", qos: .userInitiated, attributes: .concurrent)

    // Кэш распознавателя, чтобы тяжёлая модель (large-v3 ~3 ГБ) грузилась один раз, а не на каждое нажатие.
    private var cachedRecognizer: Recognizer?
    private var cachedRecognizerKey: String?

    // Отдельный кэш локального распознавателя для параллельного режима
    // (чтобы large-v3 не перезагружалась на каждое нажатие).
    private var cachedLocalRecognizer: LocalWhisperRecognizer?
    private var cachedLocalKey: String?

    // FluidAudio живёт отдельно: его API асинхронный и модель переиспользуется между live/final pass.
    private let fluidRecognizer = FluidAudioRecognizer()
    private let fluidProRecognizer = FluidAudioRecognizer(variant: .fluidSpeechPro)
    private let gigaV3Recognizer = GigaAMRecognizer(model: .v3)
    private let gigaV4Recognizer = GigaAMRecognizer(model: .v4)
    private func gigaRecognizer(for backend: RecognitionBackend) -> GigaAMRecognizer {
        backend == .gigaAMv4 ? gigaV4Recognizer : gigaV3Recognizer
    }
    /// Local OpenAI-compatible STT server for other apps (127.0.0.1 only). Shares the recognizers above.
    private lazy var localServer: LocalASRServer = {
        let engine = LocalASREngine(
            gigaV3: gigaV3Recognizer, gigaV4: gigaV4Recognizer,
            parakeet: fluidRecognizer, fluidPro: fluidProRecognizer,
            settingsProvider: { [unowned self] in self.settings },
            dictationBusy: { [unowned self] in self.recorder.isRecording || self.isProcessing },
            whisperProvider: { [unowned self] file, language in
                self.serverWhisperRecognizer(file: file, language: language)
            })
        return LocalASRServer(engine: engine)
    }()
    private var serverWhisper: LocalWhisperRecognizer?
    private var serverWhisperKey: String?
    /// Переключение раскладки одиночным tap Fn / 🌐 (логика портирована из Normal-Switcher).
    private let fnSwitcher = FnLayoutSwitcher()
    private var liveBackend: RecognitionBackend = .fluidAudio
    private var liveTask: Task<Void, Never>?
    private var gigaFinalTask: Task<Void, Never>?
    private var gigaJobID = 0
    private var fluidPreviewTimer: DispatchSourceTimer?
    private var fluidPreviewInFlight = false
    private var fluidLatestSamples: [Float] = []
    private var fluidLatestText = ""
    private var fluidSessionID = 0
    private var fluidLastPreviewSampleCount = 0
    private var fluidPreviewPass = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains(LocalServerCompat.bridgeArgument) {
            startBridgeAlias()
            return
        }

        setupMenuBar()
        applyAppearanceSettings()
        setupHotkeys()
        recorder.microphoneUID = settings.microphoneUID
        if settings.todoEnabled {
            todoWidget.show()
        }
        // Устанавливаем невидимый SwiftUI translationTask host заранее, чтобы
        // первый перевод не гонялся с инициализацией системной сессии.
        _ = appleTranslation

        // Запрос разрешений при старте.
        AudioRecorder.requestPermission { granted in
            if !granted {
                NSLog("[App] Доступ к микрофону не предоставлен")
            }
        }
        // Проверяем доступ ТИХО (prompt: false), чтобы системное окно не выскакивало каждый запуск.
        // Если доступа нет — покажем свою подсказку один раз.
        var didShowLaunchHint = false
        if !GlobalHotkeyMonitor.ensureAccessibilityPermission(prompt: false) {
            showAccessibilityHint()
            didShowLaunchHint = true
        }
        if !didShowLaunchHint && !settings.hasShownFirstRunHint {
            settings.hasShownFirstRunHint = true
            settings.save()
            statusUI.show(.done(FirstRunHint.message(hotkey: settings.hotkeyDisplayName)))
        }

        // Прогрев модели в фоне, чтобы первое распознавание не ждало загрузки 3 ГБ.
        prewarmRecognizer()
        applyLocalServerSettings()
        // Хвосты прошлого падения (действие Fn, индикатор языка) — до включения по настройке.
        fnSwitcher.restoreLeftovers()
        applyFnLayoutSettings()

        // Daily update check against GitHub Releases.
        NotificationCenter.default.addObserver(
            forName: Updater.willRelaunch, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.endFluidLiveSession()
                self?.hotkeys?.stop()
            }
        }
        // Второй запуск (клик по значку, `open -a`, ярлык): приложение уже работает,
        // поэтому просто показываем настройки вместо второй копии.
        DistributedNotificationCenter.default().addObserver(
            forName: SingleInstancePolicy.showSettingsNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.openSettings()
            }
        }
        MainActor.assumeIsolated { Updater.shared.start() }
    }

    private func prewarmRecognizer() {
        let s = settings

        if s.backend.isGigaAM {
            guard GigaAMModelStore.model(for: s.backend).isDownloaded else { return }
            let recognizer = gigaRecognizer(for: s.backend)
            Task {
                do { try await recognizer.prepare() } catch {
                    NSLog("[GigaAM] Подготовка: \(error.localizedDescription)")
                }
            }
            return
        }
        if s.backend == .fluidSpeechPro {
            guard FluidSpeechProStore.isDownloaded else { return }
            Task { [weak self] in
                do {
                    try await self?.fluidProRecognizer.prepare()
                    NSLog("[App] Fluid Speech Pro готов к работе")
                } catch {
                    NSLog("[App] Fluid Speech Pro: \(error.localizedDescription)")
                }
            }
            return
        }
        if s.backend == .fluidAudio {
            Task { [weak self] in
                guard let self = self else { return }
                do {
                    NSLog("[App] Прогрев FluidAudio/Parakeet в фоне…")
                    try await self.fluidRecognizer.prepare()
                    NSLog("[App] FluidAudio/Parakeet готов к работе")
                } catch {
                    NSLog("[App] Не удалось подготовить FluidAudio: \(error.localizedDescription)")
                }
            }
            return
        }

        // Прогреваем локальную модель, если она используется напрямую ИЛИ в параллельном режиме.
        if s.parallelRaceApplicable {
            let r = makeLocalRecognizer(s)
            prewarmQueue.async {
                NSLog("[App] Прогрев модели (параллельный режим) в фоне…")
                r.prewarm()
                NSLog("[App] Модель готова к работе")
            }
            return
        }
        guard s.backend == .local else { return }
        // Создаём recognizer СИНХРОННО на главном потоке (запись в кэш без гонки),
        // а тяжёлую загрузку модели делаем в отдельной фоновой очереди.
        let r = makeRecognizer(s)
        prewarmQueue.async {
            NSLog("[App] Прогрев модели в фоне…")
            r.prewarm()
            NSLog("[App] Модель готова к работе")
        }
    }

    // MARK: - Menu bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setMenuBarIcon(active: false)

        let menu = NSMenu()
        menu.delegate = self  // меню перестраивается при каждом открытии (счётчики/история динамические)
        statusItem.menu = menu
    }

    private func setMenuBarIcon(active: Bool) {
        guard let button = statusItem.button else { return }
        let resource = active ? "StatusIconActive" : "StatusIcon"
        if let url = Bundle.main.url(forResource: resource, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            image.isTemplate = !active
            image.size = NSSize(width: 18, height: 18)
            button.image = image
        } else {
            button.image = NSImage(
                systemSymbolName: "mic.fill", accessibilityDescription: "VoiceCapture")
            button.image?.isTemplate = true
        }
    }

    /// Иконка приложения из бандла — чтобы значок был везде: окна, панели, «О программе».
    private func appIconImage() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSImage(named: NSImage.applicationIconName)
    }

    private func applyAppearanceSettings() {
        if let icon = appIconImage() {
            NSApp.applicationIconImage = icon
        }
        // Минимальное главное меню нужно, только когда приложение показывает значок в Dock:
        // в режиме «только меню-бар» оно не отображается.
        NSApp.mainMenu = makeMainMenu()
        applyDockVisibility()
    }

    private func applyDockVisibility() {
        let policy: NSApplication.ActivationPolicy = settings.showInDock ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        main.addItem(appMenuItem)

        let about = NSMenuItem(
            title: "О программе VoiceCapture", action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(
            title: "Настройки…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(
            NSMenuItem(
                title: "Скрыть VoiceCapture", action: #selector(NSApplication.hide(_:)),
                keyEquivalent: "h"))
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(
            title: "Выйти из VoiceCapture", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        return main
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let credits = NSAttributedString(
            string:
                "Диктовка на русском с локальным распознаванием и сервером для других приложений.\n"
                + "Переключение раскладки по Fn основано на Normal-Switcher (MIT, © 2026 Matthew Avgul).",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "VoiceCapture",
            .applicationVersion: version,
            .version: "",
            .credits: credits,
        ])
    }

    /// Повторный запуск (`open -a VoiceCapture`, клик по значку в Dock) открывает настройки.
    /// Процесс `--stt-bridge` настроек не показывает: монитора хоткея у него нет.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
        -> Bool
    {
        guard SingleInstancePolicy.allowsSettingsUI(arguments: CommandLine.arguments) else {
            return false
        }
        openSettings()
        return true
    }

    /// Перестраиваем меню при каждом открытии — счётчики и история актуальны.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "3.6.0"
        menu.addItem(NSMenuItem(title: "VoiceCapture \(version)", action: nil, keyEquivalent: ""))
        let aboutItem = NSMenuItem(
            title: "О программе…", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)
        if let update = MainActor.assumeIsolated({ Updater.shared.available }) {
            let item = NSMenuItem(
                title: "⬆︎ Доступно обновление \(update.version)…",
                action: #selector(showUpdate), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let todoState = settings.todoEnabled ? "включён" : "выключен"
        let todoItem = NSMenuItem(
            title: "Список дел: \(todoState)", action: #selector(toggleTodoFromMenu),
            keyEquivalent: "")
        todoItem.target = self
        menu.addItem(todoItem)
        menu.addItem(localServerMenuItem())
        menu.addItem(fnLayoutMenuItem())
        if let url = localServer.baseURL {
            let copy = NSMenuItem(
                title: "Скопировать адрес сервера (\(url))", action: #selector(copyServerURL),
                keyEquivalent: "")
            copy.target = self
            menu.addItem(copy)
        }
        menu.addItem(.separator())

        let info = NSMenuItem(
            title: MenuModeLabel.title(
                base: "Запись: зажмите \(settings.hotkeyDisplayName) и говорите",
                targetName: settings.translationTarget.displayName,
                todoEnabled: settings.todoEnabled),
            action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)

        // --- Счётчики ---
        let stats = NSMenuItem(
            title: "Распознано: \(history.totalCount) · слов: \(history.totalWords)",
            action: nil, keyEquivalent: "")
        stats.isEnabled = false
        menu.addItem(stats)
        menu.addItem(.separator())

        let pasteLast = NSMenuItem(
            title: "Вставить последнее", action: #selector(pasteLastHistory), keyEquivalent: "")
        pasteLast.target = self
        pasteLast.isEnabled = HistoryMenuSupport.lastText(history.entries.map(\.text)) != nil
        menu.addItem(pasteLast)
        let pastePrevious = NSMenuItem(
            title: "Вставить предыдущее", action: #selector(pastePreviousHistory), keyEquivalent: "")
        pastePrevious.target = self
        pastePrevious.isEnabled = history.entries.count > 1
        menu.addItem(pastePrevious)

        // --- История (подменю) ---
        let historyItem = NSMenuItem(title: "История", action: nil, keyEquivalent: "")
        let historySub = NSMenu()
        if history.entries.isEmpty {
            let empty = NSMenuItem(title: "Пусто", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            historySub.addItem(empty)
        } else {
            for (index, entry) in history.entries.enumerated() {
                let preview =
                    entry.text.count > 50
                    ? String(entry.text.prefix(50)) + "…"
                    : entry.text
                let item = NSMenuItem(
                    title: preview, action: #selector(copyHistoryEntry(_:)), keyEquivalent: "")
                item.target = self
                item.tag = index
                item.toolTip = entry.text
                historySub.addItem(item)
            }
            historySub.addItem(.separator())
            let clear = NSMenuItem(
                title: "Очистить историю", action: #selector(clearHistory), keyEquivalent: "")
            clear.target = self
            historySub.addItem(clear)
        }
        historyItem.submenu = historySub
        menu.addItem(historyItem)
        menu.addItem(.separator())

        menu.addItem(
            NSMenuItem(title: "Настройки…", action: #selector(openSettings), keyEquivalent: ","))
        let dockItem = NSMenuItem(
            title: "Показывать значок в Dock", action: #selector(toggleDockIcon), keyEquivalent: "")
        dockItem.target = self
        dockItem.state = settings.showInDock ? .on : .off
        menu.addItem(dockItem)
        menu.addItem(
            NSMenuItem(title: "Папка моделей…", action: #selector(openModels), keyEquivalent: ""))
        let downloadModelItem = NSMenuItem(
            title: "Скачать модель…", action: #selector(downloadModel), keyEquivalent: "")
        downloadModelItem.target = self
        menu.addItem(downloadModelItem)
        let microphoneItem = NSMenuItem(title: "Микрофон", action: nil, keyEquivalent: "")
        let microphoneSub = NSMenu()
        let devices = AudioRecorder.availableInputDevices()
        if devices.isEmpty {
            let empty = NSMenuItem(title: "Нет устройств", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            microphoneSub.addItem(empty)
        } else {
            for device in devices {
                let deviceItem = NSMenuItem(
                    title: MicrophoneMenuSupport.title(
                        name: device.name, uid: device.uid, selectedUID: settings.microphoneUID),
                    action: #selector(selectMicrophone(_:)), keyEquivalent: "")
                deviceItem.target = self
                deviceItem.representedObject = device.uid
                microphoneSub.addItem(deviceItem)
            }
            microphoneSub.addItem(.separator())
        }
        let defaultItem = NSMenuItem(
            title: MicrophoneMenuSupport.title(
                name: "Системный по умолчанию", uid: "", selectedUID: settings.microphoneUID),
            action: #selector(selectMicrophone(_:)), keyEquivalent: "")
        defaultItem.target = self
        defaultItem.representedObject = ""
        microphoneSub.addItem(defaultItem)
        microphoneItem.submenu = microphoneSub
        menu.addItem(microphoneItem)
        if settings.backend == .fluidAudio, FluidAudioRecognizer.isModelDownloaded {
            menu.addItem(
                NSMenuItem(
                    title: "Удалить модель FluidAudio", action: #selector(deleteFluidAudioModel),
                    keyEquivalent: ""))
        }
        menu.addItem(
            NSMenuItem(
                title: "Проверить доступ (Accessibility)", action: #selector(checkAccessibility),
                keyEquivalent: ""))
        let restartHotkeys = NSMenuItem(
            title: "Перезапустить монитор хоткея", action: #selector(restartHotkeyMonitor),
            keyEquivalent: "")
        restartHotkeys.target = self
        menu.addItem(restartHotkeys)
        let checkUpdates = NSMenuItem(
            title: "Проверить обновления…", action: #selector(checkUpdates), keyEquivalent: "")
        checkUpdates.target = self
        menu.addItem(checkUpdates)
        menu.addItem(.separator())
        let guideItem = NSMenuItem(
            title: "Как пользоваться", action: #selector(showUsageGuide), keyEquivalent: "")
        guideItem.target = self
        menu.addItem(guideItem)
        let copyDiagnosticsItem = NSMenuItem(
            title: "Скопировать диагностику", action: #selector(copyDiagnostics), keyEquivalent: "")
        copyDiagnosticsItem.target = self
        menu.addItem(copyDiagnosticsItem)
        menu.addItem(
            NSMenuItem(title: "Перезапустить", action: #selector(restart), keyEquivalent: "r"))
        menu.addItem(NSMenuItem(title: "Выход", action: #selector(quit), keyEquivalent: "q"))
    }

    // MARK: - Hotkeys

    private func setupHotkeys() {
        let monitor = GlobalHotkeyMonitor(settings: settings)
        hotkeys = monitor
        monitor.onPress = { [weak self] in self?.startRecording() }
        monitor.onRelease = { [weak self] shouldTranslate, asTodo in
            self?.stopRecordingAndProcess(
                shouldTranslate: shouldTranslate,
                asTodo: asTodo && (self?.settings.todoEnabled ?? false))
        }
        monitor.onCancel = { [weak self] in self?.cancelCurrentTranscription() }
        monitor.onTodoModifierChanged = { [weak self] active in
            guard let self = self, self.recorder.isRecording else { return }
            self.statusUI.setTodoMode(self.settings.todoEnabled && active)
        }
        monitor.onTranslationModifierChanged = { [weak self] active in
            guard let self = self, self.recorder.isRecording else { return }
            let badge = active ? self.settings.translationTarget.badge : nil
            self.statusUI.setTranslationBadge(badge)
        }
        monitor.start()
    }

    // MARK: - Recording flow

    /// Escape: закрывает оверлей и не даёт запоздавшему результату появиться снова.
    private func cancelCurrentTranscription() {
        if recorder.isRecording {
            recorder.cancel()
            endFluidLiveSession()
        }
        discardPendingResult = true
        isProcessing = false
        VCLog.app.info("transcription cancelled by Escape")
        recordingStartedAt = nil
        lastRecordingDuration = 0
        translateCurrentResult = false
        addCurrentResultAsTodo = false
        statusUI.setTodoMode(false)
        statusUI.setTranslationBadge(nil)
        statusUI.show(.idle)
        setMenuBarIcon(active: false)
    }

    private func startRecording() {
        guard !isProcessing else {
            statusUI.show(.error(ErrorGuidance.message(BusyNotice.message)))
            return
        }
        guard !recorder.isRecording else { return }

        translateCurrentResult = false
        addCurrentResultAsTodo = false
        discardPendingResult = false
        statusUI.setTranslationBadge(nil)
        statusUI.setTodoMode(false)
        let useFluidAudio = settings.backend.isLiveCoreML
        liveBackend = settings.backend
        if liveBackend.isGigaAM && !GigaAMModelStore.model(for: liveBackend).isDownloaded {
            statusUI.show(
                .error(
                    "Сначала скачайте \(GigaAMModelStore.model(for: liveBackend).title) в настройках"
                ))
            return
        }
        if liveBackend == .fluidSpeechPro && !FluidSpeechProStore.isDownloaded {
            statusUI.show(.error(ErrorGuidance.message("Сначала скачайте Fluid Speech Pro в настройках")))
            return
        }

        if recorder.start() {
            if useFluidAudio {
                beginFluidLiveSession()
            }
            setMenuBarIcon(active: true)
            statusUI.show(.recording)
            recordingStartedAt = Date()
            lastRecordingDuration = 0
        } else {
            if useFluidAudio {
                endFluidLiveSession()
            }
            setMenuBarIcon(active: false)
            statusUI.show(.error(ErrorGuidance.message("Не удалось начать запись")))
        }
    }

    private func stopRecordingAndProcess(shouldTranslate: Bool, asTodo: Bool) {
        guard recorder.isRecording else { return }
        setMenuBarIcon(active: false)
        translateCurrentResult = shouldTranslate
        addCurrentResultAsTodo = asTodo
        let samples = recorder.stop()
        lastRecordingDuration = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        recordingStartedAt = nil
        endFluidLiveSession()

        guard samples.count > SilenceGate.minimumSamples else {  // < 0.1с — игнор
            NSLog(
                "[App] Слишком коротко (\(samples.count) сэмплов) — держите \(settings.hotkeyDisplayName) дольше"
            )
            statusUI.show(.error(ErrorGuidance.message("Слишком коротко — держите \(settings.hotkeyDisplayName) дольше")))
            return
        }

        // Фильтр тишины проверяет СЫРОЙ уровень до нормализации: normalize()
        // усиливает тихий микрофон в 60 раз, поэтому старый RMS после
        // нормализации пропускал «Okay.» на почти пустом сигнале.
        let rms = recorder.lastRawRMS
        let peak = recorder.lastRawPeak
        VCLog.audio.info("raw rms=\(rms, format: .fixed(precision: 4)) peak=\(peak, format: .fixed(precision: 3)) samples=\(samples.count)")
        NSLog(
            "[App] К распознаванию: \(samples.count) сэмплов, сырой RMS=\(String(format: "%.4f", rms)) Peak=\(String(format: "%.3f", peak))"
        )
        guard !SilenceGate.isSilent(sampleCount: samples.count, rawRMS: rms, rawPeak: peak) else {
            NSLog("[App] Тишина/слабый сигнал (RMS=\(rms), Peak=\(peak)) — пропуск")
            statusUI.show(.error(ErrorGuidance.message("Тишина — ничего не сказано")))
            return
        }

        isProcessing = true
        statusUI.show(.processing)

        if liveBackend.isGigaAM {
            var capturedSettings = settings
            capturedSettings.backend = liveBackend
            transcribeGigaFinal(samples: samples, settings: capturedSettings)
            return
        }

        // Watchdog: если распознавание подвисло — сбрасываем состояние, чтобы app не залип.
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self = self, self.isProcessing else { return }
            NSLog("[App] WATCHDOG: распознавание висит >90с — сброс")
            self.isProcessing = false
            self.statusUI.show(.error(ErrorGuidance.message("Распознавание зависло — попробуйте снова")))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: watchdog)

        var currentSettings = settings
        currentSettings.backend = liveBackend

        if currentSettings.backend == .fluidAudio || currentSettings.backend == .fluidSpeechPro {
            transcribeFluidFinal(samples: samples, settings: currentSettings, watchdog: watchdog)
            return
        }

        // Параллельный режим («гонка»): Groq + Local одновременно, кто первый — тот и победил.
        if currentSettings.parallelRaceApplicable {
            runParallel(samples: samples, settings: currentSettings, watchdog: watchdog)
            return
        }

        // recognizer берём здесь, на главном потоке (без гонки за кэш).
        let recognizer = makeRecognizer(currentSettings)
        workQueue.async { [weak self] in
            guard let self = self else { return }
            NSLog("[App] Старт transcribe…")
            do {
                let text = try recognizer.transcribe(samples: samples)
                DispatchQueue.main.async {
                    watchdog.cancel()
                    self.handleResult(text, settings: currentSettings)
                }
            } catch {
                DispatchQueue.main.async {
                    watchdog.cancel()
                    self.isProcessing = false
                    self.statusUI.show(.error(ErrorGuidance.message(error.localizedDescription)))
                }
            }
        }
    }

    // MARK: - FluidAudio live + final

    private func beginFluidLiveSession() {
        fluidSessionID += 1
        let sessionID = fluidSessionID
        fluidLatestSamples.removeAll(keepingCapacity: true)
        fluidLatestText = ""
        fluidPreviewInFlight = false
        fluidLastPreviewSampleCount = 0
        fluidPreviewPass = 0
        NSLog("[FluidAudio Live] Сессия \(sessionID) началась")

        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = liveBackend.isGigaAM ? 1.2 : 0.35
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            self?.requestFluidPreview(sessionID: sessionID)
        }
        fluidPreviewTimer = timer
        timer.resume()
    }

    private func endFluidLiveSession() {
        liveTask?.cancel()
        liveTask = nil
        fluidPreviewTimer?.setEventHandler {}
        fluidPreviewTimer?.cancel()
        fluidPreviewTimer = nil
        fluidSessionID += 1  // инвалидирует callback текущего preview
        fluidLatestSamples.removeAll(keepingCapacity: false)
    }

    private func requestFluidPreview(sessionID: Int) {
        guard recorder.isRecording,
            fluidSessionID == sessionID,
            !fluidPreviewInFlight
        else { return }

        let snapshot = recorder.currentSamples()
        fluidLatestSamples = snapshot
        guard snapshot.count >= 8_000,
            snapshot.count - fluidLastPreviewSampleCount >= 4_000
        else { return }
        fluidLastPreviewSampleCount = snapshot.count
        fluidPreviewInFlight = true
        fluidPreviewPass += 1
        let pass = fluidPreviewPass
        let audioSeconds = String(format: "%.1f", Double(snapshot.count) / 16_000.0)
        NSLog("[FluidAudio Live] Preview #\(pass): \(snapshot.count) samples (\(audioSeconds)s)")

        let backend = liveBackend
        liveTask = Task { [weak self] in
            guard let self = self else { return }
            do {
                let text: String
                if backend.isGigaAM {
                    text = try await self.gigaRecognizer(for: backend).transcribe(
                        samples: snapshot, preview: true)
                } else {
                    text = try await self.fluidRecognizer(for: backend).transcribe(
                        samples: snapshot, russian: self.settings.language == "ru")
                }
                await MainActor.run {
                    guard self.fluidSessionID == sessionID, self.recorder.isRecording else {
                        return
                    }
                    self.fluidPreviewInFlight = false
                    guard !text.isEmpty else {
                        NSLog("[FluidAudio Live] Preview #\(pass): пустой результат")
                        return
                    }
                    let cleanedText = SpeechTextCleaner.clean(text)
                    let stableText =
                        cleanedText.isEmpty
                        ? ""
                        : self.stabilizeFluidPreview(
                            previous: self.fluidLatestText, current: cleanedText)
                    self.fluidLatestText = stableText
                    NSLog("[FluidAudio Live] Preview #\(pass): \(stableText)")
                    self.statusUI.show(.liveText(stableText))
                }
            } catch {
                await MainActor.run {
                    guard self.fluidSessionID == sessionID else { return }
                    self.fluidPreviewInFlight = false
                    NSLog("[FluidAudio Live] Preview #\(pass) error: \(error.localizedDescription)")
                }
            }
        }
    }

    private func stabilizeFluidPreview(previous: String, current: String) -> String {
        guard !previous.isEmpty else { return current }
        guard !current.isEmpty else { return previous }

        let previousWords = previous.split(separator: " ").map(String.init)
        let currentWords = current.split(separator: " ").map(String.init)
        var commonPrefix = 0

        while commonPrefix < min(previousWords.count, currentWords.count) {
            let oldWord = previousWords[commonPrefix]
                .lowercased()
                .trimmingCharacters(in: .punctuationCharacters)
            let newWord = currentWords[commonPrefix]
                .lowercased()
                .trimmingCharacters(in: .punctuationCharacters)
            guard oldWord == newWord else { break }
            commonPrefix += 1
        }

        // Если начало совпадает хотя бы наполовину, принимаем полный свежий transcript.
        // При случайной нестабильности первого окна оставляем прежний текст, чтобы UI не прыгал.
        if commonPrefix >= max(1, previousWords.count / 2)
            || currentWords.count > previousWords.count + 3
        {
            return current
        }
        return previous
    }

    private func transcribeGigaFinal(samples: [Float], settings: AppSettings) {
        gigaJobID += 1
        let job = gigaJobID
        // Duration-aware watchdog, with cancellation and stale-result protection.
        let timeout = max(120, Double(samples.count) / 16000 * 2)
        let watchdog = DispatchWorkItem { [weak self] in
            guard let self, self.gigaJobID == job, self.isProcessing else { return }
            self.gigaJobID += 1
            self.gigaFinalTask?.cancel()
            self.isProcessing = false
            self.statusUI.show(.error(ErrorGuidance.message("GigaAM: превышено время обработки")))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let recognizer = gigaRecognizer(for: settings.backend)
        let source = GigaAMModelStore.model(for: settings.backend).title
        gigaFinalTask = Task { [weak self] in
            guard let self else { return }
            do {
                let text = try await recognizer.transcribe(samples: samples)
                await MainActor.run {
                    watchdog.cancel()
                    guard self.gigaJobID == job else { return }
                    self.gigaFinalTask = nil
                    self.handleResult(text, settings: settings, source: source)
                }
            } catch {
                await MainActor.run {
                    watchdog.cancel()
                    guard self.gigaJobID == job else { return }
                    self.gigaFinalTask = nil
                    self.isProcessing = false
                    self.statusUI.show(.error(ErrorGuidance.message(error.localizedDescription)))
                }
            }
        }
    }

    private func fluidRecognizer(for backend: RecognitionBackend) -> FluidAudioRecognizer {
        backend == .fluidSpeechPro ? fluidProRecognizer : fluidRecognizer
    }

    private func transcribeFluidFinal(
        samples: [Float], settings: AppSettings, watchdog: DispatchWorkItem
    ) {
        let recognizer = fluidRecognizer(for: settings.backend)
        let source = settings.backend == .fluidSpeechPro ? "FluidSpeechPro" : "FluidAudio"
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let text = try await recognizer.transcribe(
                    samples: samples, russian: settings.language == "ru")
                await MainActor.run {
                    watchdog.cancel()
                    self.handleResult(text, settings: settings, source: source)
                }
            } catch {
                await MainActor.run {
                    watchdog.cancel()
                    self.isProcessing = false
                    self.statusUI.show(.error(ErrorGuidance.message(error.localizedDescription)))
                }
            }
        }
    }

    // MARK: - Совместный режим (Groq сразу, Local с задержкой как страховка)

    /// Стратегия: сразу шлём Groq (обычно мгновенный). Если за `localDelay` секунд
    /// Groq не вернул результат — параллельно запускаем локальный whisper, и дальше гонка.
    /// Побеждает первый успешный непустой результат. Так в большинстве случаев CPU не дёргаем.
    private func runParallel(samples: [Float], settings: AppSettings, watchdog: DispatchWorkItem) {
        let localDelay: TimeInterval = max(0, settings.localStartDelay)

        let groq = GroqRecognizer(
            apiKey: settings.groqApiKey, model: settings.groqModel, language: settings.language,
            prompt: settings.initialPrompt)

        let lock = NSLock()
        var settled = false  // победитель уже определён
        var groqDone = false  // Groq завершился (успех или провал)
        var localStarted = false  // локальный движок уже запущен
        var groqFailed = false  // Groq завершился без результата

        // Принимает результат от движка. Возвращает обработку победы/провала.
        func accept(_ text: String?, _ name: String) {
            lock.lock()
            let isWinner = !settled && (text?.isEmpty == false)
            if isWinner { settled = true }
            lock.unlock()

            if isWinner, let text = text {
                NSLog("[Race] Победил: \(name)")
                DispatchQueue.main.async {
                    watchdog.cancel()
                    self.handleResult(text, settings: settings, source: name)
                }
            }
        }

        // Запуск локального движка (страховка). Вызывается из таймера или при провале Groq.
        func startLocalIfNeeded(reason: String) {
            lock.lock()
            if settled || localStarted {
                lock.unlock()
                return
            }
            localStarted = true
            lock.unlock()

            NSLog("[Race] Запуск Local (\(reason))…")
            let local = self.makeLocalRecognizer(settings)
            self.raceQueue.async {
                let t = try? local.transcribe(samples: samples)
                accept(t, "Local")
                // Если оба отработали без результата — показываем ошибку.
                lock.lock()
                let bothFailed = self.boolAnd(!settled, groqDone, (t?.isEmpty != false))
                lock.unlock()
                if bothFailed {
                    NSLog("[Race] Оба движка не дали результата")
                    DispatchQueue.main.async {
                        watchdog.cancel()
                        self.isProcessing = false
                        self.statusUI.show(.error(ErrorGuidance.message("Распознавание не дало результата")))
                    }
                }
            }
        }

        // 1) Groq — сразу.
        NSLog("[Race] Старт Groq…")
        raceQueue.async {
            let t = try? groq.transcribe(samples: samples)
            lock.lock()
            groqDone = true
            groqFailed = (t?.isEmpty != false)
            lock.unlock()
            accept(t, "Groq")
            // Groq провалился раньше таймера — сразу подключаем Local.
            if groqFailed {
                startLocalIfNeeded(reason: "Groq не дал результата")
            }
        }

        // 2) Таймер: через localDelay секунд, если Groq ещё не победил — запускаем Local.
        raceQueue.asyncAfter(deadline: .now() + localDelay) {
            startLocalIfNeeded(reason: "Groq тупит > \(Int(localDelay))с")
        }
    }

    /// Хелпер: логическое И трёх условий (для читаемости под локом).
    private func boolAnd(_ a: Bool, _ b: Bool, _ c: Bool) -> Bool { a && b && c }

    /// Создаёт/переиспользует локальный распознаватель (отдельный кэш для параллельного режима).
    private func makeLocalRecognizer(_ s: AppSettings) -> LocalWhisperRecognizer {
        let key = "local|\(s.localModel)|\(s.language)|\(s.initialPrompt)"
        if let cached = cachedLocalRecognizer, cachedLocalKey == key {
            return cached
        }
        let r = LocalWhisperRecognizer(
            modelURL: s.localModelURL, language: s.language, initialPrompt: s.initialPrompt)
        cachedLocalRecognizer = r
        cachedLocalKey = key
        return r
    }

    private func handleResult(_ text: String, settings: AppSettings, source: String? = nil) {
        if discardPendingResult {
            discardPendingResult = false
            isProcessing = false
            addCurrentResultAsTodo = false
            translateCurrentResult = false
            statusUI.show(.idle)
            return
        }
        let text = SpeechTextCleaner.clean(text)
        guard !text.isEmpty else {
            isProcessing = false
            addCurrentResultAsTodo = false
            translateCurrentResult = false
            NSLog("[App] Пустой результат распознавания")
            statusUI.show(.error(ErrorGuidance.message("Пустой результат")))
            return
        }
        if HallucinationFilter.shouldDiscard(
            text: text, duration: lastRecordingDuration
        ) {
            isProcessing = false
            addCurrentResultAsTodo = false
            translateCurrentResult = false
            NSLog("[App] Короткий filler-результат (\(text)) — пропуск")
            statusUI.show(
                .error(
                    ErrorGuidance.message(
                        "Слишком коротко — держите \(settings.hotkeyDisplayName) дольше"
                    )))
            return
        }
        if let source = source {
            NSLog("[App] РЕЗУЛЬТАТ (\(source)): \(text)")
        } else {
            NSLog("[App] РЕЗУЛЬТАТ: \(text)")
        }

        // Режим «в список дел» (⇧): не вставляем и не переводим, а добавляем задачу.
        if addCurrentResultAsTodo {
            addCurrentResultAsTodo = false
            translateCurrentResult = false
            isProcessing = false
            TodoStore.shared.add(text)
            history.add(text: text, source: source ?? "")
            historyCycleIndex = nil
            statusUI.show(.done("📝 В дела: \(text)"))
            return
        }

        guard translateCurrentResult else {
            finishResult(text, settings: settings, source: source)
            return
        }

        translateCurrentResult = false
        guard appleTranslation.isAvailable else {
            isProcessing = false
            statusUI.show(.error(ErrorGuidance.message("Перевод требует macOS 15+")))
            NSLog("[Translation] macOS < 15 — исходный русский текст оставлен в буфере")
            clipboard.copy(text)
            history.add(text: text, source: source ?? "")
            historyCycleIndex = nil
            return
        }

        statusUI.show(.translating(settings.translationTarget.badge))
        NSLog("[Translation] ru → \(settings.translationTarget.rawValue): старт")
        appleTranslation.translate(text, target: settings.translationTarget) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let translated):
                NSLog("[Translation] РЕЗУЛЬТАТ: \(translated)")
                let translatedSource = [source, "Apple Translation"].compactMap { $0 }.joined(
                    separator: " + ")
                self.finishResult(
                    translated, settings: settings,
                    source: translatedSource.isEmpty ? "Apple Translation" : translatedSource)
            case .failure(let error):
                self.isProcessing = false
                NSLog("[Translation] Ошибка: \(error.localizedDescription)")
                self.statusUI.show(.error(ErrorGuidance.message("Перевод: \(error.localizedDescription)")))
                // Русский исходник не теряем: он остаётся в буфере и истории.
                self.clipboard.copy(text)
                self.history.add(text: text, source: source ?? "")
            historyCycleIndex = nil
            }
        }
    }

    private func finishResult(_ text: String, settings: AppSettings, source: String?) {
        isProcessing = false
        clipboard.copy(text)
        history.add(text: text, source: source ?? "")
            historyCycleIndex = nil
        statusUI.show(.done(text))
        if settings.autoPaste {
            let duration = lastRecordingDuration
            if LongRecordingPrompt.shouldConfirm(seconds: duration) {
                DispatchQueue.main.async { [weak self] in
                    let alert = NSAlert()
                    alert.messageText = "Вставить длинный текст?"
                    alert.informativeText = "Запись длилась \(Int(duration)) с. Текст уже в буфере и истории."
                    alert.addButton(withTitle: "Вставить")
                    alert.addButton(withTitle: "Не вставлять")
                    if alert.runModal() == .alertFirstButtonReturn {
                        self?.waitForModifiersReleasedThenPaste()
                    }
                }
            } else {
                waitForModifiersReleasedThenPaste()
            }
        }
    }

    /// Ждёт отпускания всех модификаторов, затем шлёт Cmd+V. Не блокирует главный поток.
    private func waitForModifiersReleasedThenPaste(attempt: Int = 0) {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let anyHeld =
            flags.contains(.maskCommand) || flags.contains(.maskControl)
            || flags.contains(.maskAlternate) || flags.contains(.maskShift)

        // Максимум ~1.5 сек ожидания (30 попыток по 50 мс), потом вставляем как есть.
        if anyHeld && attempt < 30 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.waitForModifiersReleasedThenPaste(attempt: attempt + 1)
            }
            return
        }

        // Небольшая пауза, чтобы фокус гарантированно вернулся в целевое поле
        // и буфер обмена успел обновиться.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.clipboard.paste()
        }
    }

    private func makeRecognizer(_ s: AppSettings) -> Recognizer {
        // Ключ кэша: backend + модель/язык/промпт. Если те же — переиспользуем загруженную модель.
        let key: String
        switch s.backend {
        case .local, .both: key = "local|\(s.localModel)|\(s.language)|\(s.initialPrompt)"
        case .fluidAudio, .fluidSpeechPro, .gigaAM, .gigaAMv4:
            preconditionFailure("Core ML использует отдельный async-пайплайн")
        case .groq: key = "groq|\(s.groqModel)|\(s.language)"
        }

        if let cached = cachedRecognizer, cachedRecognizerKey == key {
            return cached
        }

        let recognizer: Recognizer
        switch s.backend {
        case .local, .both:
            recognizer = LocalWhisperRecognizer(
                modelURL: s.localModelURL, language: s.language, initialPrompt: s.initialPrompt)
        case .fluidAudio, .fluidSpeechPro, .gigaAM, .gigaAMv4:
            preconditionFailure("Core ML использует отдельный async-пайплайн")
        case .groq:
            recognizer = GroqRecognizer(
                apiKey: s.groqApiKey, model: s.groqModel, language: s.language,
                prompt: s.initialPrompt)
        }
        cachedRecognizer = recognizer
        cachedRecognizerKey = key
        return recognizer
    }

    // MARK: - Menu actions

    @objc private func toggleDockIcon() {
        settings.showInDock.toggle()
        settings.save()
        applyDockVisibility()
    }

    @objc private func openSettings() {
        // В мосту `--stt-bridge` настроек нет: монитор хоткея там не создаётся.
        guard SingleInstancePolicy.allowsSettingsUI(arguments: CommandLine.arguments) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let wc = SettingsWindowController(
            settings: settings,
            onSave: { [weak self] updated in
                guard let self = self else { return }
                self.settings = updated
                self.hotkeys?.updateSettings(updated)
                self.recorder.microphoneUID = updated.microphoneUID
                if updated.todoEnabled {
                    self.todoWidget.show()
                } else {
                    self.todoWidget.hide()
                    self.statusUI.setTodoMode(false)
                }
                self.applyLocalServerSettings()
                self.applyFnLayoutSettings()
                // Настройки изменились — сбрасываем кэш распознавателя (модель/язык могли поменяться).
                self.cachedRecognizer = nil
                self.cachedRecognizerKey = nil
                self.cachedLocalRecognizer = nil
                self.cachedLocalKey = nil
                // Перепрогреваем модель под новые настройки (актуально и для параллельного режима).
                self.prewarmRecognizer()
            },
            onHotkeyCaptureChanged: { [weak self] isCapturing in
                guard let self = self else { return }
                if isCapturing {
                    self.hotkeys?.stop()
                } else {
                    // При отмене через Escape пользователь может всё ещё держать
                    // модификаторы. Не запускаем запись старым хоткеем до их отпускания.
                    self.resumeHotkeysAfterModifiersReleased()
                }
            }
        )
        self.settingsWC = wc
        wc.showWindow(nil)
        wc.window?.makeKeyAndOrderFront(nil)
    }

    private func resumeHotkeysAfterModifiersReleased() {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let anyHeld =
            flags.contains(.maskCommand) || flags.contains(.maskControl)
            || flags.contains(.maskAlternate) || flags.contains(.maskShift)

        guard anyHeld else {
            hotkeys?.start()
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.resumeHotkeysAfterModifiersReleased()
        }
    }

    @objc private func openModels() {
        if settings.backend.isGigaAM {
            let model = GigaAMModelStore.model(for: settings.backend)
            NSWorkspace.shared.open(
                model.isDownloaded ? model.directory : AppSettings.modelsDirectory)
            return
        }
        if settings.backend == .fluidSpeechPro {
            NSWorkspace.shared.open(
                FluidSpeechProStore.isDownloaded
                    ? FluidSpeechProStore.directory : AppSettings.modelsDirectory)
            return
        }
        let directory =
            settings.backend == .fluidAudio
            ? FluidAudioRecognizer.modelDirectory
            : AppSettings.modelsDirectory
        NSWorkspace.shared.open(directory)
    }

    @objc private func deleteFluidAudioModel() {
        let alert = NSAlert()
        alert.messageText = "Удалить Parakeet TDT v3?"
        alert.informativeText =
            "Будет удалена локальная модель FluidAudio (~500 MB). Её можно скачать снова в Настройках."
        alert.addButton(withTitle: "Удалить")
        alert.addButton(withTitle: "Отмена")

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FluidAudioRecognizer.deleteModel()
            statusUI.show(.done("Модель FluidAudio удалена"))
        } catch {
            statusUI.show(.error(ErrorGuidance.message("Не удалось удалить модель: \(error.localizedDescription)")))
        }
    }

    @objc private func checkAccessibility() {
        let ok = GlobalHotkeyMonitor.ensureAccessibilityPermission(prompt: true)
        let alert = NSAlert()
        alert.messageText = ok ? "Доступ Accessibility предоставлен" : "Нужен доступ Accessibility"
        alert.informativeText =
            ok
            ? "Горячие клавиши и авто-вставка будут работать."
            : "Откройте Системные настройки → Конфиденциальность и безопасность → Универсальный доступ и включите VoiceCapture, затем перезапустите приложение."
        alert.runModal()
    }

    private func showAccessibilityHint() {
        let alert = NSAlert()
        alert.messageText = "Требуется доступ Accessibility"
        alert.informativeText =
            "Для глобальных горячих клавиш и авто-вставки разрешите VoiceCapture в Системные настройки → Конфиденциальность и безопасность → Универсальный доступ, затем перезапустите приложение."
        alert.runModal()
    }

    @objc private func checkUpdates() {
        MainActor.assumeIsolated { Updater.shared.check(userInitiated: true) }
    }

    @objc private func showUpdate() {
        MainActor.assumeIsolated { Updater.shared.showAvailable() }
    }

    @objc func copyDiagnostics() {
        let version =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "3.6.0"
        let bundleID = Bundle.main.bundleIdentifier ?? "unknown"
        let macOS = ProcessInfo.processInfo.operatingSystemVersionString
        let axTrusted = AXIsProcessTrusted()
        let micGranted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let inputDevice = AudioRecorder.defaultInputDeviceName() ?? "none"
        let lastRecognition = history.entries.first?.date.ISO8601Format()

        let report = DiagnosticReport.render(
            version: version,
            bundleID: bundleID,
            macOS: macOS,
            axTrusted: axTrusted,
            micGranted: micGranted,
            inputDevice: inputDevice,
            hotkey: settings.hotkeyDisplayName,
            monitor: hotkeys?.diagnosticSummary ?? "монитор не запущен",
            backend: String(describing: settings.backend),
            historyCount: history.totalCount,
            lastRecognition: lastRecognition)
        clipboard.copy(report)
        statusUI.show(.done("Диагностика скопирована"))
    }

    @objc private func restart() {
        // Перезапуск: запускаем новый экземпляр того же бинарника и завершаем текущий.
        // Замок снимаем ДО запуска: иначе новая копия видит занятый lock и выходит,
        // а после нашего выхода приложение остаётся закрытым.
        InstanceLock.release()
        let bundleURL = Bundle.main.bundleURL
        let task = Process()

        if bundleURL.pathExtension == "app" {
            // Запущены как .app — открываем через `open -n` (новый экземпляр).
            task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            task.arguments = ["-n", bundleURL.path]
        } else {
            // Запущены как голый бинарник (swift run) — перезапускаем его напрямую.
            task.executableURL = Bundle.main.executableURL
        }

        do {
            try task.run()
        } catch {
            NSLog("[App] Не удалось перезапустить: \(error.localizedDescription)")
        }

        hotkeys?.stop()
        NSApp.terminate(nil)
    }

    // MARK: - История

    @objc private func pasteLastHistory() {
        guard let text = HistoryMenuSupport.lastText(history.entries.map(\.text)) else { return }
        historyCycleIndex = history.entries.count - 1
        clipboard.copy(text)
        waitForModifiersReleasedThenPaste()
        statusUI.show(.done("Вставлено"))
    }

    @objc private func pastePreviousHistory() {
        guard let index = HistoryCycle.nextIndex(
            current: historyCycleIndex, count: history.entries.count) else { return }
        historyCycleIndex = index
        let text = history.entries[index].text
        clipboard.copy(text)
        waitForModifiersReleasedThenPaste()
        statusUI.show(.done("Вставлено \(index + 1)/\(history.entries.count)"))
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        let uid = sender.representedObject as? String ?? ""
        settings.microphoneUID = uid
        recorder.microphoneUID = uid
        settings.save()
        statusUI.show(.done(uid.isEmpty ? "Микрофон: по умолчанию" : "Микрофон выбран"))
    }

    @objc private func downloadModel() {
        openSettings()
    }

    @objc private func showUsageGuide() {
        let alert = NSAlert()
        alert.messageText = "Как пользоваться VoiceCapture"
        alert.informativeText = UsageGuide.text
        alert.addButton(withTitle: "Понятно")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func restartHotkeyMonitor() {
        hotkeys?.stop()
        hotkeys?.start()
        statusUI.show(.done("Монитор хоткея перезапущен"))
    }

    @objc private func copyHistoryEntry(_ sender: NSMenuItem) {
        let index = sender.tag
        guard index >= 0, index < history.entries.count else { return }
        let text = history.entries[index].text
        clipboard.copy(text)
        statusUI.show(.done(text))
    }

    @objc private func clearHistory() {
        history.clear()
    }

    @objc private func toggleTodoFromMenu() {
        settings.todoEnabled.toggle()
        settings.save()
        if settings.todoEnabled {
            todoWidget.show()
        } else {
            todoWidget.hide()
            statusUI.setTodoMode(false)
        }
        hotkeys?.updateSettings(settings)
    }

    // MARK: - Local STT server

    private func applyLocalServerSettings() {
        if settings.localServerEnabled {
            localServer.start(port: UInt16(clamping: settings.localServerPort))
        } else if localServer.state != .stopped {
            localServer.stop()
        }
    }

    private func localServerMenuItem() -> NSMenuItem {
        let title: String
        switch localServer.state {
        case .running(let port): title = "Сервер распознавания: включён (127.0.0.1:\(port))"
        case .starting(let port): title = "Сервер распознавания: запуск (порт \(port))…"
        case .failed(let message): title = "Сервер распознавания: ошибка — \(message)"
        case .stopped: title = "Сервер распознавания: выключен"
        }
        let item = NSMenuItem(
            title: title, action: #selector(toggleLocalServer), keyEquivalent: "")
        item.target = self
        item.state = settings.localServerEnabled ? .on : .off
        item.toolTip =
            "OpenAI-совместимый API для других приложений на этом Mac: POST /v1/audio/transcriptions. Доступен только локально."
        return item
    }

    @objc private func toggleLocalServer() {
        settings.localServerEnabled.toggle()
        settings.save()
        applyLocalServerSettings()
    }

    @objc private func copyServerURL() {
        guard let url = localServer.baseURL else { return }
        clipboard.copy(url)
        statusUI.show(.done("Скопировано: \(url)"))
    }

    /// Whisper for server requests: reuse the dictation instance when it matches, otherwise keep one extra.
    private func serverWhisperRecognizer(file: String, language: String) -> LocalWhisperRecognizer {
        if file == settings.localModel, language == settings.language {
            return makeLocalRecognizer(settings)
        }
        let key = "\(file)|\(language)"
        if let serverWhisper, serverWhisperKey == key { return serverWhisper }
        let r = LocalWhisperRecognizer(
            modelURL: AppSettings.modelsDirectory.appendingPathComponent(file),
            language: language,
            initialPrompt: language == settings.language ? settings.initialPrompt : "")
        serverWhisper = r
        serverWhisperKey = key
        return r
    }

    // MARK: - Fn / 🌐 layout switching

    /// Приводит переключение раскладки в соответствие с настройками.
    /// Восстановление хвостов прошлого падения делаем один раз при запуске.
    private func applyFnLayoutSettings() {
        if settings.fnLayoutSwitching {
            fnSwitcher.enable(hideIndicator: settings.fnHideLanguageIndicator)
        } else {
            fnSwitcher.disable()
        }
    }

    private func fnLayoutMenuItem() -> NSMenuItem {
        let title: String
        switch fnSwitcher.state {
        case .on:
            let layout = fnSwitcher.currentLayout.map { " (\($0))" } ?? ""
            title = "Раскладка по Fn: включено\(layout)"
        case .failed(let message):
            title = "Раскладка по Fn: ошибка — \(message)"
        case .off:
            title = "Раскладка по Fn: выключено"
        }
        let item = NSMenuItem(
            title: title, action: #selector(toggleFnLayoutSwitching), keyEquivalent: "")
        item.target = self
        item.state = settings.fnLayoutSwitching ? .on : .off
        item.toolTip =
            "Одиночное нажатие Fn / 🌐 переключает раскладку. Fn + стрелки, Delete и F-клавиши работают как обычно."
        return item
    }

    @objc private func toggleFnLayoutSwitching() {
        settings.fnLayoutSwitching.toggle()
        settings.save()
        applyFnLayoutSettings()
    }

    @objc private func quit() {
        localServer.stop()
        fnSwitcher.shutdown()
        endFluidLiveSession()
        hotkeys?.stop()
        NSApp.terminate(nil)
    }


    /// Совместимость со старым флагом `--stt-bridge`: тот же локальный сервер на прежнем порту 18099,
    /// без меню и хоткея. Нужен только внешним скриптам, которые ещё ходят на 18099.
    private func startBridgeAlias() {
        localServer.onStateChange = { state in
            switch state {
            case .running(let port):
                VCLog.app.info("STT bridge listening on \(port) (compat)")
            case .failed(let message):
                VCLog.app.error("STT bridge failed: \(message)")
            case .starting, .stopped:
                break
            }
        }
        localServer.start(port: LocalServerCompat.bridgePort)
    }
}
