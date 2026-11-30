import AppKit
import Foundation
import IOKit

/// mVoice: shortcuts macOS already owns, so a recorded key does not silently fight the system.
/// The keyboard ones come from System Settings → Клавиатура → Сочетания клавиш
/// (`com.apple.symbolichotkeys`, with the stock values for entries never changed), plus the few
/// every app reserves (⌘Q, ⌘Tab…). The 🌐/fn key has its own setting, read by `globeKeyAction`.
enum SystemShortcuts {
    private struct Entry {
        let name: String
        let keyCode: UInt16
        let modifiers: NSEvent.ModifierFlags
    }

    private static let cmd = NSEvent.ModifierFlags.command
    private static let opt = NSEvent.ModifierFlags.option
    private static let ctrl = NSEvent.ModifierFlags.control
    private static let shift = NSEvent.ModifierFlags.shift

    /// Symbolic hotkey id → stock value. Used when the user never touched that entry.
    private static let symbolicDefaults: [Int: Entry] = [
        28: Entry(name: String(localized: "Снимок экрана"), keyCode: 20, modifiers: [cmd, shift]),
        29: Entry(name: String(localized: "Снимок экрана в буфер"), keyCode: 20, modifiers: [cmd, shift, ctrl]),
        30: Entry(name: String(localized: "Снимок области экрана"), keyCode: 21, modifiers: [cmd, shift]),
        31: Entry(name: String(localized: "Снимок области в буфер"), keyCode: 21, modifiers: [cmd, shift, ctrl]),
        184: Entry(name: String(localized: "Параметры снимка экрана"), keyCode: 23, modifiers: [cmd, shift]),
        64: Entry(name: String(localized: "Spotlight"), keyCode: 49, modifiers: [cmd]),
        65: Entry(name: String(localized: "Поиск в Finder"), keyCode: 49, modifiers: [cmd, opt]),
        60: Entry(name: String(localized: "Предыдущий источник ввода"), keyCode: 49, modifiers: [ctrl]),
        61: Entry(name: String(localized: "Следующий источник ввода"), keyCode: 49, modifiers: [ctrl, opt]),
        32: Entry(name: String(localized: "Mission Control"), keyCode: 126, modifiers: [ctrl]),
        33: Entry(name: String(localized: "Окна программы"), keyCode: 125, modifiers: [ctrl]),
        79: Entry(name: String(localized: "Переход на стол слева"), keyCode: 123, modifiers: [ctrl]),
        81: Entry(name: String(localized: "Переход на стол справа"), keyCode: 124, modifiers: [ctrl]),
    ]

    /// Reserved by macOS or by every app; not listed in System Settings.
    private static let fixed: [Entry] = [
        Entry(name: String(localized: "Переключение программ"), keyCode: 48, modifiers: [cmd]),
        Entry(name: String(localized: "Переключение окон"), keyCode: 50, modifiers: [cmd]),
        Entry(name: String(localized: "Принудительное завершение"), keyCode: 53, modifiers: [cmd, opt]),
        Entry(name: String(localized: "Блокировка экрана"), keyCode: 12, modifiers: [cmd, ctrl]),
        Entry(name: String(localized: "Эмодзи и символы"), keyCode: 49, modifiers: [cmd, ctrl]),
        Entry(name: String(localized: "Выход из программы"), keyCode: 12, modifiers: [cmd]),
        Entry(name: String(localized: "Закрыть окно"), keyCode: 13, modifiers: [cmd]),
        Entry(name: String(localized: "Скрыть программу"), keyCode: 4, modifiers: [cmd]),
        Entry(name: String(localized: "Свернуть окно"), keyCode: 46, modifiers: [cmd]),
        Entry(name: String(localized: "Копировать"), keyCode: 8, modifiers: [cmd]),
        Entry(name: String(localized: "Вставить"), keyCode: 9, modifiers: [cmd]),
        Entry(name: String(localized: "Вырезать"), keyCode: 7, modifiers: [cmd]),
        Entry(name: String(localized: "Отменить правку"), keyCode: 6, modifiers: [cmd]),
        Entry(name: String(localized: "Выбрать всё"), keyCode: 0, modifiers: [cmd]),
        Entry(name: String(localized: "Сохранить"), keyCode: 1, modifiers: [cmd]),
    ]

    private static let comparedModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    /// What macOS does with the shortcut, or nil when it is free.
    /// Only keyboard shortcuts with a regular key can clash; a lone modifier or a mouse button can't.
    static func owner(of shortcut: HotkeyShortcut) -> String? {
        guard !shortcut.isMouseShortcut, !shortcut.isModifierOnlyShortcut else { return nil }
        let modifiers = shortcut.relevantModifierFlags.intersection(Self.comparedModifiers)
        return Self.entries().first { $0.keyCode == shortcut.keyCode && $0.modifiers == modifiers }?.name
    }

    private static func entries() -> [Entry] {
        let stored = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
            as? [String: Any] ?? [:]
        var result: [Entry] = []
        for (id, stock) in Self.symbolicDefaults {
            guard let entry = stored[String(id)] as? [String: Any] else {
                result.append(stock)
                continue
            }
            guard (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int) == 1) else { continue }
            guard let value = entry["value"] as? [String: Any],
                  let parameters = value["parameters"] as? [Int], parameters.count >= 3,
                  parameters[1] != 65535
            else {
                result.append(stock)
                continue
            }
            let flags = NSEvent.ModifierFlags(rawValue: UInt(parameters[2])).intersection(Self.comparedModifiers)
            result.append(Entry(name: stock.name, keyCode: UInt16(parameters[1]), modifiers: flags))
        }
        return result + Self.fixed
    }

    // MARK: - 🌐 / fn

    /// What macOS does on a press of 🌐 (Клавиатура → «Нажатие клавиши 🌐»). nil: nothing, the key is free.
    static var globeKeyAction: String? {
        let raw = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
        // Never changed: new Macs ship with «Показать эмодзи и символы».
        let value = (raw as? Int) ?? 2
        switch value {
        case 0: return nil
        case 1: return String(localized: "меняет язык ввода")
        case 3: return String(localized: "запускает диктовку macOS")
        default: return String(localized: "открывает эмодзи")
        }
    }

    /// fn reaches macOS only from Apple keyboards (built-in, Magic Keyboard). On others (Logitech
    /// K780, MX Keys…) the keyboard handles fn itself and no app ever sees it. True when every
    /// connected keyboard is Apple's: one third-party keyboard is enough to make fn unreliable,
    /// e.g. a MacBook with the lid closed still lists its built-in keyboard.
    /// Read from the I/O Registry, which needs no Input Monitoring permission.
    static var onlyAppleKeyboardsConnected: Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(iterator) }
        var sawKeyboard = false
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard property("PrimaryUsagePage") as? Int == 1, property("PrimaryUsage") as? Int == 6 else { continue }
            sawKeyboard = true
            let builtIn = (property("Built-In") as? Bool) ?? ((property("Built-In") as? Int) == 1)
            let vendor = property("VendorID") as? Int
            // 0x05AC — Apple USB vendor id, 0x004C — Apple Bluetooth.
            if !builtIn, vendor != 0x05AC, vendor != 0x004C { return false }
        }
        return sawKeyboard
    }

    static func usesGlobeKey(_ shortcut: HotkeyShortcut) -> Bool {
        shortcut.isModifierOnlyShortcut && shortcut.keyCode == 63
    }

    static let keyboardSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")

    // MARK: - Pause while recording

    /// macOS runs its own shortcuts (⌘⇧4, ⌘Space…) before the event reaches our window, so the
    /// recorder could never see them. While a shortcut is being recorded we pause them, the same
    /// way other shortcut recorders do; WindowServer also restores them if mVoice quits.
    static func setSystemShortcutsPaused(_ paused: Bool) {
        guard paused != Self.systemShortcutsPaused,
              let connection = Self.mainConnection, let setMode = Self.setHotKeyMode
        else { return }
        // 0 — system shortcuts work, 1 — they are off for everyone until switched back.
        _ = setMode(connection(), paused ? 1 : 0)
        Self.systemShortcutsPaused = paused
    }

    private static var systemShortcutsPaused = false
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias SetHotKeyModeFn = @convention(c) (Int32, Int32) -> Int32
    private static let mainConnection: MainConnectionFn? = Self.symbol("CGSMainConnectionID")
    private static let setHotKeyMode: SetHotKeyModeFn? = Self.symbol("CGSSetGlobalHotKeyOperatingMode")

    private static func symbol<T>(_ name: String) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
