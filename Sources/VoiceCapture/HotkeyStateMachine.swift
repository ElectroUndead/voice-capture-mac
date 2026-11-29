import CoreGraphics

struct HotkeyConfiguration {
    let keyCode: Int
    let requiresCommand: Bool
    let requiresControl: Bool
    let requiresOption: Bool
    let requiresShift: Bool
}

struct HotkeySnapshot {
    let flags: CGEventFlags
    let keyHeld: Bool
}

enum HotkeyTransition: Equatable {
    case press(translationModifier: Bool, todoModifier: Bool)
    case release(shouldTranslate: Bool, asTodo: Bool)
    case translationChanged(Bool)
    case todoChanged(Bool)
}

enum HotkeyMonitorMode: String {
    case stopped, tap, polling
}

struct HotkeyMonitorDiagnostics {
    var mode: HotkeyMonitorMode
    var tapEnabled: Bool
    var generation: Int
    var recoveryCount: Int
    var lastError: String?

    func render() -> String {
        var parts = [
            "mode=\(mode.rawValue)",
            "tap=\(tapEnabled)",
            "gen=\(generation)",
            "recovery=\(recoveryCount)",
        ]
        if let error = lastError, !error.isEmpty {
            parts.append("error=\(error)")
        }
        return parts.joined(separator: " ")
    }
}

struct HotkeyStateMachine {
    var configuration: HotkeyConfiguration

    private var isActive = false
    private var translationModifier = false
    private var todoModifier = false

    init(configuration: HotkeyConfiguration) {
        self.configuration = configuration
    }

    mutating func reset() {
        isActive = false
        translationModifier = false
        todoModifier = false
    }

    mutating func reduce(_ snapshot: HotkeySnapshot) -> [HotkeyTransition] {
        var transitions: [HotkeyTransition] = []

        let hasRequiredModifier = configuration.requiresCommand
            || configuration.requiresControl
            || configuration.requiresOption
            || configuration.requiresShift
        let commandOK = !configuration.requiresCommand || snapshot.flags.contains(.maskCommand)
        let controlOK = !configuration.requiresControl || snapshot.flags.contains(.maskControl)
        let optionOK = !configuration.requiresOption || snapshot.flags.contains(.maskAlternate)
        let shiftOK = !configuration.requiresShift || snapshot.flags.contains(.maskShift)
        let keyOK = configuration.keyCode < 0 || snapshot.keyHeld
        let comboSatisfied = hasRequiredModifier && commandOK && controlOK
            && optionOK && shiftOK && keyOK

        // Option and Shift are extra modifiers only when they are not part of the
        // primary combo; otherwise they belong to comboSatisfied above.
        let optionHeld = !configuration.requiresOption && snapshot.flags.contains(.maskAlternate)
        let shiftHeld = !configuration.requiresShift && snapshot.flags.contains(.maskShift)

        if comboSatisfied {
            if !isActive {
                isActive = true
                translationModifier = optionHeld
                todoModifier = shiftHeld
                transitions.append(.press(translationModifier: optionHeld, todoModifier: shiftHeld))
            } else {
                if optionHeld != translationModifier {
                    translationModifier = optionHeld
                    transitions.append(.translationChanged(optionHeld))
                }
                if shiftHeld != todoModifier {
                    todoModifier = shiftHeld
                    transitions.append(.todoChanged(shiftHeld))
                }
            }
        } else if isActive {
            transitions.append(.release(shouldTranslate: translationModifier, asTodo: todoModifier))
            transitions.append(.translationChanged(false))
            transitions.append(.todoChanged(false))
            isActive = false
            translationModifier = false
            todoModifier = false
        }

        return transitions
    }
}