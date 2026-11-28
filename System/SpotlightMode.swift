//  Copyright © AndreyLysikov
//  SPDX-License-Identifier: Apache-2.0

import AppKit
import Observation
import SwiftUI

// SpotlightInterpreter

enum SpotlightIntent: Equatable {
    case calculation(expression: String, value: String)
    case conversion(amount: Double, from: String, to: String)
    case application(String)
    case unitConversion(amount: Double, from: String, to: String, value: Double)
    case worldClock(zone: String)
    case dateAnswer(String)
    case timer(minutes: Double)
    case fileSearch(String)
    case openWebsite(String)
    case openSystemSettings(String)
    case copyText(String)
    case reminder(title: String, due: String?)
    case systemCommand(String)
}

struct SpotlightApplication: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    var id: String { url.path }
    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }
}

struct SpotlightInterpreter {
    // The grammar deliberately excludes JavaScript names, assignments,
    // comparisons and string literals before code reaches JavaScriptCore.
    private static let allowedMath = CharacterSet(charactersIn: "0123456789.+-*/%^()×÷,")
    private static let codeAliases: [String: String] = [
        "₽": "RUB", "РУБ": "RUB", "RUR": "RUB", "$": "USD", "ДОЛ": "USD",
        "€": "EUR", "£": "GBP", "¥": "JPY", "元": "CNY",
    ]

    struct Features {
        var applications = true
        var calculator = true
        var converters = true
        var time = true
        var files = true
        var actions = true
        var targetCurrency = "RUB"
    }

    static func interpret(_ input: String, features: Features) -> SpotlightIntent? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if features.converters, let request = conversion(text, target: features.targetCurrency) { return request }
        if features.converters, let request = unitConversion(text) { return request }
        if features.time, let request = timeRequest(text) { return request }
        if features.files, let request = fileRequest(text) { return request }
        if features.actions, let request = actionRequest(text) { return request }
        if features.calculator {
            if let percent = percentExpression(text), let value = evaluate(percent.expression) {
                return .calculation(expression: percent.display, value: value)
            }
            if let expression = mathExpression(text), let value = evaluate(expression) {
                return .calculation(expression: expression, value: value)
            }
        }
        if features.applications, let query = applicationQuery(text) { return .application(query) }
        return nil
    }

    // Units

    // Foundation's Measurement covers length, mass, temperature, volume, data…
    private static let unitAliases: [String: Dimension] = [
        // Length
        "мм": UnitLength.millimeters, "mm": UnitLength.millimeters,
        "см": UnitLength.centimeters, "cm": UnitLength.centimeters,
        "м": UnitLength.meters, "m": UnitLength.meters,
        "км": UnitLength.kilometers, "km": UnitLength.kilometers,
        "мили": UnitLength.miles, "миль": UnitLength.miles, "мили.": UnitLength.miles, "mi": UnitLength.miles, "mile": UnitLength.miles, "miles": UnitLength.miles,
        "ярд": UnitLength.yards, "ярдов": UnitLength.yards, "yd": UnitLength.yards,
        "фт": UnitLength.feet, "фут": UnitLength.feet, "футов": UnitLength.feet, "ft": UnitLength.feet, "feet": UnitLength.feet,
        "дюйм": UnitLength.inches, "дюймов": UnitLength.inches, "in": UnitLength.inches, "inch": UnitLength.inches,
        "морск": UnitLength.nauticalMiles, "nm": UnitLength.nauticalMiles,
        // Mass
        "г": UnitMass.grams, "гр": UnitMass.grams, "g": UnitMass.grams, "gram": UnitMass.grams, "grams": UnitMass.grams,
        "кг": UnitMass.kilograms, "kg": UnitMass.kilograms,
        "т": UnitMass.metricTons, "тонн": UnitMass.metricTons, "t": UnitMass.metricTons,
        "фунт": UnitMass.pounds, "фунтов": UnitMass.pounds, "lb": UnitMass.pounds, "lbs": UnitMass.pounds,
        "унция": UnitMass.ounces, "унций": UnitMass.ounces, "oz": UnitMass.ounces,
        "стоун": UnitMass.stones, "st": UnitMass.stones,
        // Temperature
        "°c": UnitTemperature.celsius, "c": UnitTemperature.celsius, "°с": UnitTemperature.celsius, "с": UnitTemperature.celsius,
        "°f": UnitTemperature.fahrenheit, "f": UnitTemperature.fahrenheit,
        "k": UnitTemperature.kelvin, "к": UnitTemperature.kelvin,
        // Volume
        "мл": UnitVolume.milliliters, "ml": UnitVolume.milliliters,
        "л": UnitVolume.liters, "l": UnitVolume.liters, "литр": UnitVolume.liters, "литров": UnitVolume.liters,
        "галлон": UnitVolume.gallons, "галлонов": UnitVolume.gallons, "gal": UnitVolume.gallons,
        "пинт": UnitVolume.pints, "pt": UnitVolume.pints,
        "чаш": UnitVolume.cups, "cup": UnitVolume.cups, "cups": UnitVolume.cups,
        // Data
        "б": UnitInformationStorage.bytes, "b": UnitInformationStorage.bytes, "байт": UnitInformationStorage.bytes,
        "кб": UnitInformationStorage.kilobytes, "kb": UnitInformationStorage.kilobytes,
        "мб": UnitInformationStorage.megabytes, "mb": UnitInformationStorage.megabytes,
        "гб": UnitInformationStorage.gigabytes, "gb": UnitInformationStorage.gigabytes,
        "тб": UnitInformationStorage.terabytes, "tb": UnitInformationStorage.terabytes,
        // Speed
        "км/ч": UnitSpeed.kilometersPerHour, "km/h": UnitSpeed.kilometersPerHour, "kmh": UnitSpeed.kilometersPerHour,
        "м/с": UnitSpeed.metersPerSecond, "m/s": UnitSpeed.metersPerSecond,
        "миль/ч": UnitSpeed.milesPerHour, "mph": UnitSpeed.milesPerHour,
        // Area
        "м²": UnitArea.squareMeters, "m2": UnitArea.squareMeters, "м2": UnitArea.squareMeters,
        "км²": UnitArea.squareKilometers, "km2": UnitArea.squareKilometers, "км2": UnitArea.squareKilometers,
        "га": UnitArea.hectares, "ha": UnitArea.hectares,
    ]

    static func unitConversion(_ text: String) -> SpotlightIntent? {
        let pattern = #"^([0-9]+(?:[.,][0-9]+)?)\s*([^\s0-9]+)(?:\s+(?:in|to|в)\s+([^\s0-9]+))?$"#
        guard let match = text.wholeMatch(of: try! Regex(pattern)),
            let amountText = match.output[1].substring,
            let amount = Double(amountText.replacingOccurrences(of: ",", with: ".")),
            let fromText = match.output[2].substring?.lowercased().trimmingCharacters(in: .punctuationCharacters),
            let from = unitAliases[fromText]
        else { return nil }
        let target: Dimension
        if let toText = match.output[3].substring?.lowercased().trimmingCharacters(in: .punctuationCharacters) {
            guard let unit = unitAliases[toText] else { return nil }
            target = unit
        } else {
            // No explicit target: the sensible default for the dimension.
            guard let fallback = defaultUnit(for: from) else { return nil }
            target = fallback
        }
        guard type(of: from) == type(of: target) else { return nil }
        let value = Measurement(value: amount, unit: from).converted(to: target).value
        return .unitConversion(amount: amount, from: fromText, to: unitName(target), value: value)
    }

    private static func defaultUnit(for dimension: Dimension) -> Dimension? {
        switch dimension {
        case is UnitLength: dimension == UnitLength.kilometers ? UnitLength.miles : UnitLength.kilometers
        case is UnitMass: dimension == UnitMass.kilograms ? UnitMass.pounds : UnitMass.kilograms
        case is UnitTemperature: dimension == UnitTemperature.celsius ? UnitTemperature.fahrenheit : UnitTemperature.celsius
        case is UnitVolume: dimension == UnitVolume.liters ? UnitVolume.gallons : UnitVolume.liters
        case is UnitInformationStorage: dimension == UnitInformationStorage.gigabytes ? UnitInformationStorage.megabytes : UnitInformationStorage.gigabytes
        case is UnitSpeed: dimension == UnitSpeed.kilometersPerHour ? UnitSpeed.milesPerHour : UnitSpeed.kilometersPerHour
        case is UnitArea: dimension == UnitArea.squareMeters ? UnitArea.hectares : UnitArea.squareMeters
        default: nil
        }
    }

    private static func unitName(_ dimension: Dimension) -> String {
        unitAliases.first { $0.value == dimension && $0.key.count <= 4 }?.key ?? dimension.symbol
    }

    // Time and dates

    private static let cityZones: [String: String] = [
        "москва": "Europe/Moscow", "moscow": "Europe/Moscow", "мск": "Europe/Moscow",
        "лондон": "Europe/London", "london": "Europe/London",
        "париж": "Europe/Paris", "paris": "Europe/Paris",
        "берлин": "Europe/Berlin", "berlin": "Europe/Berlin",
        "токио": "Asia/Tokyo", "tokyo": "Asia/Tokyo",
        "пекин": "Asia/Shanghai", "beijing": "Asia/Shanghai", "китай": "Asia/Shanghai",
        "дубай": "Asia/Dubai", "dubai": "Asia/Dubai", "оаэ": "Asia/Dubai",
        "нью-йорк": "America/New_York", "new york": "America/New_York", "нью йорк": "America/New_York",
        "лос-анджелес": "America/Los_Angeles", "los angeles": "America/Los_Angeles", "ла": "America/Los_Angeles",
        "чикаго": "America/Chicago", "chicago": "America/Chicago",
        "сидней": "Australia/Sydney", "sydney": "Australia/Sydney",
        "санкт-петербург": "Europe/Moscow", "питер": "Europe/Moscow", "spb": "Europe/Moscow",
        "екатеринбург": "Asia/Yekaterinburg", "екб": "Asia/Yekaterinburg",
        "новосибирск": "Asia/Novosibirsk",
        "владивосток": "Asia/Vladivostok",
        "калининград": "Europe/Kaliningrad",
        "самара": "Europe/Samara",
        "иркутск": "Asia/Irkutsk",
        "красноярск": "Asia/Krasnoyarsk",
        "казань": "Europe/Moscow",
        "стамбул": "Europe/Istanbul", "istanbul": "Europe/Istanbul",
        "дубаи": "Asia/Dubai",
        "сингапур": "Asia/Singapore", "singapore": "Asia/Singapore",
        "сеул": "Asia/Seoul", "seoul": "Asia/Seoul",
        "гонконг": "Asia/Hong_Kong", "hong kong": "Asia/Hong_Kong",
        "бангкок": "Asia/Bangkok", "bangkok": "Asia/Bangkok",
        "тель-авив": "Asia/Jerusalem", "tel aviv": "Asia/Jerusalem",
        "рим": "Europe/Rome", "rome": "Europe/Rome",
        "мадрид": "Europe/Madrid", "madrid": "Europe/Madrid",
        "амстердам": "Europe/Amsterdam", "amsterdam": "Europe/Amsterdam",
        "прага": "Europe/Prague", "prague": "Europe/Prague",
        "варшава": "Europe/Warsaw", "warsaw": "Europe/Warsaw",
        "киев": "Europe/Kyiv", "kyiv": "Europe/Kyiv",
        "минск": "Europe/Minsk", "minsk": "Europe/Minsk",
        "астана": "Asia/Almaty", "алматы": "Asia/Almaty", "almaty": "Asia/Almaty",
        "ташкент": "Asia/Tashkent", "tashkent": "Asia/Tashkent",
        "баку": "Asia/Baku", "baku": "Asia/Baku",
        "ереван": "Asia/Yerevan", "yerevan": "Asia/Yerevan",
        "тбилиси": "Asia/Tbilisi", "tbilisi": "Asia/Tbilisi",
    ]

    static func timeRequest(_ text: String) -> SpotlightIntent? {
        let lower = text.lowercased()
        // "время в токио", "time in tokyo", "который час в лондоне"
        for prefix in ["время в ", "time in ", "который час в ", "который час ", "what time in ", "часовой пояс "] {
            if lower.hasPrefix(prefix) {
                let city = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .punctuationCharacters)
                if let zone = cityZones[city] { return .worldClock(zone: zone) }
                return nil
            }
        }
        // Direct city name with no other meaning
        if let zone = cityZones[lower] { return .worldClock(zone: zone) }
        // "через 90 дней", "in 3 days"
        if let days = daysFromPattern(lower) {
            return .dateAnswer(days)
        }
        // "сколько дней до нового года", "days until christmas"
        if let days = daysUntilPattern(lower) {
            return .dateAnswer(days)
        }
        // "какой день 1 сентября 2027", "what day is 2027-09-01"
        if let weekday = weekdayOfDate(lower) {
            return .dateAnswer(weekday)
        }
        // "таймер 10 минут", "timer 10 min"
        if let minutes = timerPattern(lower) {
            return .timer(minutes: minutes)
        }
        return nil
    }

    private static func daysFromPattern(_ text: String) -> String? {
        let pattern = #"^(?:через|in)\s+([0-9]+)\s*(?:дней|дня|день|days?|d)$"#
        guard let match = text.wholeMatch(of: try! Regex(pattern)),
            let count = Int(match.output[1].substring ?? "")
        else { return nil }
        let date = Calendar.current.date(byAdding: .day, value: count, to: .now)!
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = .full
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    private static func daysUntilPattern(_ text: String) -> String? {
        let pattern = #"^(?:сколько дней до|days until|сколько осталось до)\s+(.+)$"#
        guard let match = text.wholeMatch(of: try! Regex(pattern)),
            let name = match.output[1].substring
        else { return nil }
        let holidays: [String: (Int, Int)] = [
            "нового года": (1, 1), "новый год": (1, 1), "new year": (1, 1),
            "рождества": (12, 25), "christmas": (12, 25),
            "8 марта": (3, 8), "9 мая": (5, 9), "23 февраля": (2, 23),
        ]
        guard let (month, day) = holidays[name.lowercased()] else { return nil }
        let calendar = Calendar.current
        var components = calendar.dateComponents([.year], from: .now)
        components.month = month
        components.day = day
        var target = calendar.date(from: components)!
        if target < .now { target = calendar.date(byAdding: .year, value: 1, to: target)! }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: target)).day ?? 0
        return String(localized: "\(days) days")
    }

    private static func weekdayOfDate(_ text: String) -> String? {
        let pattern = #"^(?:какой день|what day is)\s+(.+)$"#
        guard let match = text.wholeMatch(of: try! Regex(pattern)),
            let dateText = match.output[1].substring.map(String.init)
        else { return nil }
        let formats = ["d MMMM yyyy", "d.MM.yyyy", "yyyy-MM-dd", "d MMM yyyy"]
        let formatter = DateFormatter()
        formatter.locale = .current
        for format in formats {
            formatter.dateFormat = format
            if let date = formatter.date(from: dateText) {
                formatter.dateStyle = .full
                formatter.timeStyle = .none
                return formatter.string(from: date)
            }
        }
        // Try English month names too
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["d MMMM yyyy", "MMMM d, yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: dateText) {
                formatter.locale = .current
                formatter.dateStyle = .full
                formatter.timeStyle = .none
                return formatter.string(from: date)
            }
        }
        return nil
    }

    private static func timerPattern(_ text: String) -> Double? {
        let pattern = #"^(?:таймер|timer|напомни через)\s+([0-9]+(?:[.,][0-9]+)?)\s*(?:минут|мин|minutes?|min|m)$"#
        guard let match = text.wholeMatch(of: try! Regex(pattern)),
            let minutes = Double(match.output[1].substring?.replacingOccurrences(of: ",", with: ".") ?? "")
        else { return nil }
        return minutes
    }

    // Files, websites, system settings

    private static let systemSettingsPanes: [String: String] = [
        "wifi": "x-apple.systempreferences:com.apple.wifi-settings-extension",
        "wi-fi": "x-apple.systempreferences:com.apple.wifi-settings-extension",
        "вайфай": "x-apple.systempreferences:com.apple.wifi-settings-extension",
        "bluetooth": "x-apple.systempreferences:com.apple.BluetoothSettings",
        "блютуз": "x-apple.systempreferences:com.apple.BluetoothSettings",
        "дисплей": "x-apple.systempreferences:com.apple.Displays-Settings.extension",
        "display": "x-apple.systempreferences:com.apple.Displays-Settings.extension",
        "звук": "x-apple.systempreferences:com.apple.Sound-Settings.extension",
        "sound": "x-apple.systempreferences:com.apple.Sound-Settings.extension",
        "батарея": "x-apple.systempreferences:com.apple.Battery-Settings.extension",
        "battery": "x-apple.systempreferences:com.apple.Battery-Settings.extension",
        "обои": "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
        "wallpaper": "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
        "уведомления": "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
        "notifications": "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
        "сеть": "x-apple.systempreferences:com.apple.Network-Settings.extension",
        "network": "x-apple.systempreferences:com.apple.Network-Settings.extension",
        "принтеры": "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
        "printers": "x-apple.systempreferences:com.apple.Print-Scan-Settings.extension",
        "клавиатура": "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
        "keyboard": "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
        "трекпад": "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
        "trackpad": "x-apple.systempreferences:com.apple.Trackpad-Settings.extension",
        "мышь": "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
        "mouse": "x-apple.systempreferences:com.apple.Mouse-Settings.extension",
        "язык": "x-apple.systempreferences:com.apple.Localization-Settings.extension",
        "language": "x-apple.systempreferences:com.apple.Localization-Settings.extension",
        "дата": "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
        "date": "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
        "время": "x-apple.systempreferences:com.apple.Date-Time-Settings.extension",
        "пользователи": "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
        "users": "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension",
        "конфиденциальность": "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        "privacy": "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        "безопасность": "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        "security": "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension",
        "экран": "x-apple.systempreferences:com.apple.Displays-Settings.extension",
        "screen": "x-apple.systempreferences:com.apple.Displays-Settings.extension",
    ]

    static func fileRequest(_ text: String) -> SpotlightIntent? {
        let lower = text.lowercased()
        // "найти отчёт", "find report", "search invoice"
        for prefix in ["найти ", "find ", "search ", "поиск "] {
            if lower.hasPrefix(prefix) {
                let query = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return query.count >= 2 ? .fileSearch(query) : nil
            }
        }
        // "открыть github.com", "open example.com", "перейти на ..."
        for prefix in ["открыть ", "open ", "перейти на ", "go to ", "сайт "] {
            if lower.hasPrefix(prefix) {
                let url = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if url.contains(".") && !url.contains(" ") { return .openWebsite(url) }
                return nil
            }
        }
        // "открыть настройки wifi", "open settings bluetooth"
        for prefix in ["открыть настройки ", "open settings ", "настройки ", "settings "] {
            if lower.hasPrefix(prefix) {
                let name = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if let url = systemSettingsPanes[name] { return .openSystemSettings(url) }
                return nil
            }
        }
        return nil
    }

    // Actions: clipboard, reminders, system commands

    static func actionRequest(_ text: String) -> SpotlightIntent? {
        let lower = text.lowercased()
        // "копировать hello", "copy hello"
        for prefix in ["копировать ", "copy ", "скопируй "] {
            if lower.hasPrefix(prefix) {
                let payload = String(lower.dropFirst(prefix.count))
                return payload.isEmpty ? nil : .copyText(payload)
            }
        }
        // "напомни позвонить в 18:00", "remind me to call at 6pm"
        for prefix in ["напомни ", "напомнить ", "remind me ", "remind "] {
            if lower.hasPrefix(prefix) {
                let rest = String(lower.dropFirst(prefix.count))
                return parseReminder(rest)
            }
        }
        // "выключить", "перезагрузить", "спящий режим", "заблокировать", "громкость 50"
        if let command = systemCommand(lower) { return command }
        return nil
    }

    private static func parseReminder(_ text: String) -> SpotlightIntent? {
        // Try to extract time: "в 18:00", "at 18:00", "at 6pm"
        let timePattern = #"(?:в|at)\s+([0-9]{1,2}[:.][0-9]{2}|[0-9]{1,2}\s*(?:am|pm|утра|вечера))$"#
        var title = text
        var due: String?
        if let match = text.range(of: timePattern, options: .regularExpression) {
            let timeText = String(text[match])
            due = parseTime(timeText)
            title = String(text[..<match.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        guard !title.isEmpty else { return nil }
        return .reminder(title: title, due: due)
    }

    private static func parseTime(_ text: String) -> String? {
        let cleaned = text.replacingOccurrences(of: "в ", with: "").replacingOccurrences(of: "at ", with: "")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["HH:mm", "H:mm", "h a", "ha"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: cleaned.lowercased().replacingOccurrences(of: ".", with: ":")) {
                let out = DateFormatter()
                out.dateFormat = "yyyy-MM-dd HH:mm"
                out.locale = Locale(identifier: "en_US_POSIX")
                return out.string(from: date)
            }
        }
        return nil
    }

    private static func systemCommand(_ text: String) -> SpotlightIntent? {
        let commands: [String: String] = [
            "выключить": "shutdown", "shut down": "shutdown", "shutdown": "shutdown",
            "перезагрузить": "restart", "перезагрузка": "restart", "restart": "restart", "reboot": "restart",
            "спящий режим": "sleep", "сон": "sleep", "sleep": "sleep",
            "заблокировать": "lock", "заблокировать экран": "lock", "lock": "lock", "lock screen": "lock",
        ]
        if let action = commands[text] { return .systemCommand(action) }
        // "громкость 50", "volume 50"
        let volumePattern = #"^(?:громкость|volume)\s+([0-9]{1,3})$"#
        if let match = text.wholeMatch(of: try! Regex(volumePattern)),
            let level = Int(match.output[1].substring ?? ""), (0...100).contains(level)
        {
            return .systemCommand("volume:\(level)")
        }
        // "громкость вверх/вниз", "volume up/down"
        if ["громкость вверх", "volume up", "громче"].contains(text) { return .systemCommand("volume:up") }
        if ["громкость вниз", "volume down", "тише"].contains(text) { return .systemCommand("volume:down") }
        if ["выключить звук", "mute", "без звука"].contains(text) { return .systemCommand("mute") }
        return nil
    }

    // Percentages: "15% от 2400", "20% of 500", "+10% к 300"
    static func percentExpression(_ text: String) -> (expression: String, display: String)? {
        let lower = text.lowercased()
        // "15% от 2400" → "2400 * 15 / 100"
        let ofPattern = #"^([0-9]+(?:[.,][0-9]+)?)\s*%\s*(?:от|of)\s+([0-9]+(?:[.,][0-9]+)?)$"#
        if let match = lower.wholeMatch(of: try! Regex(ofPattern)),
            let percent = match.output[1].substring, let base = match.output[2].substring
        {
            let p = percent.replacingOccurrences(of: ",", with: ".")
            let b = base.replacingOccurrences(of: ",", with: ".")
            return ("\(b) * \(p) / 100", "\(percent)% of \(base)")
        }
        // "+10% к 300" → "300 * 1.1", "-5% от 200" → "200 * 0.95"
        let changePattern = #"^([+-])([0-9]+(?:[.,][0-9]+)?)\s*%\s*(?:к|to|от|of)\s+([0-9]+(?:[.,][0-9]+)?)$"#
        if let match = lower.wholeMatch(of: try! Regex(changePattern)),
            let sign = match.output[1].substring, let percent = match.output[2].substring, let base = match.output[3].substring
        {
            let p = Double(percent.replacingOccurrences(of: ",", with: "."))! / 100
            let multiplier = sign == "+" ? 1 + p : 1 - p
            let b = base.replacingOccurrences(of: ",", with: ".")
            return ("\(b) * \(multiplier)", "\(sign)\(percent)% of \(base)")
        }
        return nil
    }

    static func applicationQuery(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, !trimmed.contains(where: \.isNumber), !trimmed.contains("\n") else { return nil }
        let words = trimmed.split(separator: " ")
        let launchWords: Set<String> = ["open", "launch", "start", "открой", "откройте", "запусти", "запустите", "старт"]
        if words.count >= 2, launchWords.contains(words[0].lowercased()) {
            let name = words.dropFirst().joined(separator: " ")
            return name.count >= 2 ? name : nil
        }
        // A normal multi-word question belongs to the model. A single app-name
        // prefix or an explicit launch command never needs a model round trip.
        return words.count == 1 ? trimmed : nil
    }

    static func mathExpression(_ text: String) -> String? {
        guard text.count <= 160, text.unicodeScalars.allSatisfy({ allowedMath.contains($0) || $0 == " " }),
            text.contains(where: \.isNumber), text.contains(where: { "+-*/%^×÷".contains($0) })
        else { return nil }
        // Do not flash intermediate errors while a number or a closing parenthesis is being typed.
        guard let last = text.last, last.isNumber || last == ")" || last == "%" else { return nil }
        var parentheses = 0
        for character in text {
            if character == "(" { parentheses += 1 }
            if character == ")" { parentheses -= 1; if parentheses < 0 { return nil } }
        }
        guard parentheses == 0 else { return nil }
        let expression = text.replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "%", with: "/100")
        // Replace ^ with exponentiation rather than JavaScript's bitwise XOR.
        return expression.replacingOccurrences(of: "^", with: "**")
    }

    static func evaluate(_ expression: String) -> String? {
        let output = JavaScriptToolProvider.evaluate(expression, timeLimit: 0.3, maxOutput: 500)
        guard output.hasPrefix("Result: "), let raw = output.dropFirst("Result: ".count).split(separator: "\n").first else { return nil }
        let value = String(raw)
        guard value != "null", value != "Infinity", value != "-Infinity", value != "NaN", let number = Double(value), number.isFinite else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 10
        formatter.locale = .current
        return formatter.string(from: NSNumber(value: number)) ?? value
    }

    static func conversion(_ text: String, target: String) -> SpotlightIntent? {
        // Compact Spotlight form: 100aed, 100 USD, 100$, 100 €. The longer form
        // also accepts an explicit destination: 100 usd in eur / 100 usd to rub.
        let pattern = #"(?i)^([0-9]+(?:[.,][0-9]+)?)\s*([a-z]{3}|[$€£₽¥])(?:\s+(?:in|to|в)\s*([a-z]{3}|[$€£₽¥]))?$"#
        guard let match = text.wholeMatch(of: try! Regex(pattern)),
            let amountText = match.output[1].substring,
            let amount = Double(amountText.replacingOccurrences(of: ",", with: ".")),
            let sourceText = match.output[2].substring
        else { return nil }
        let from = currencyCode(String(sourceText))
        let to = match.output[3].substring.map { currencyCode(String($0)) } ?? target.uppercased()
        guard from != to else { return nil }
        return .conversion(amount: amount, from: from, to: to)
    }

    private static func currencyCode(_ code: String) -> String {
        let upper = code.uppercased()
        return codeAliases[upper] ?? upper
    }
}

// SpotlightApplicationIndex

@MainActor
@Observable
final class SpotlightApplicationIndex {
    private(set) var applications: [SpotlightApplication] = []
    private var refreshTask: Task<Void, Never>?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        refresh()
    }

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task.detached(priority: .utility) {
            let found = Self.scan()
            guard !Task.isCancelled else { return }
            await MainActor.run { self.applications = found }
        }
    }

    func match(_ query: String) -> (application: SpotlightApplication, completion: String)? {
        let folded = fold(query)
        guard !folded.isEmpty else { return nil }
        let candidates = applications.compactMap { app -> (Int, SpotlightApplication)? in
            let names = [app.name] + aliases(for: app.name)
            var rank: Int?
            for name in names {
                let candidate = fold(name)
                if candidate == folded { rank = min(rank ?? 100, 0) }
                else if candidate.hasPrefix(folded) { rank = min(rank ?? 100, 1) }
                else if candidate.split(separator: " ").contains(where: { $0.hasPrefix(folded) }) { rank = min(rank ?? 100, 2) }
                else if initials(of: candidate).hasPrefix(folded) { rank = min(rank ?? 100, 3) }
            }
            return rank.map { ($0, app) }
        }
        guard let best = candidates.sorted(by: { lhs, rhs in
            lhs.0 != rhs.0 ? lhs.0 < rhs.0 : lhs.1.name.localizedStandardCompare(rhs.1.name) == .orderedAscending
        }).first?.1 else { return nil }
        let completion = fold(best.name).hasPrefix(folded) ? String(best.name.dropFirst(query.count)) : ""
        return (best, completion)
    }

    func launch(_ application: SpotlightApplication, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: application.url, configuration: configuration) { _, error in
            Task { @MainActor in completion(error == nil) }
        }
    }

    private func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "ё", with: "е").lowercased()
    }

    private func initials(of name: String) -> String {
        name.split(separator: " ").compactMap(\.first).map(String.init).joined()
    }

    private func aliases(for name: String) -> [String] {
        // Bundle display names cover most localized apps. These aliases cover
        // common English/Russian spellings of the built-in applications.
        let aliases: [String: [String]] = [
            "Safari": ["сафари"], "Terminal": ["терминал"], "Calculator": ["калькулятор"],
            "Calendar": ["календарь"], "Notes": ["заметки"], "Reminders": ["напоминания"],
            "Mail": ["почта"], "Messages": ["сообщения"], "Music": ["музыка"], "Photos": ["фото"],
            "System Settings": ["настройки", "системные настройки", "system preferences"],
            "Visual Studio Code": ["vscode", "vs code", "код"], "Finder": ["файндер", "фаиндер"],
            "App Store": ["аппстор", "апп стор"], "Activity Monitor": ["мониторинг системы"],
            "TextEdit": ["текстовый редактор"], "Preview": ["просмотр"], "Maps": ["карты"],
        ]
        return aliases[name] ?? []
    }

    nonisolated private static func scan() -> [SpotlightApplication] {
        let manager = FileManager.default
        var roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
        roots += roots.map { $0.appendingPathComponent("Utilities", isDirectory: true) }
        var result: [String: SpotlightApplication] = [:]
        for root in roots {
            guard let enumerator = manager.enumerator(
                at: root, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension == "app" else { continue }
                let bundle = Bundle(url: url)
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? url.deletingPathExtension().lastPathComponent
                result[url.path] = SpotlightApplication(url: url, name: name)
                enumerator.skipDescendants()
            }
        }
        return result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// SpotlightRates

actor SpotlightRates {
    struct Conversion: Sendable {
        let value: Double
        let date: String
    }

    static let shared = SpotlightRates()
    private var table: CurrencyToolProvider.Table?
    private var loadedAt: Date?
    private var request: Task<CurrencyToolProvider.Table?, Never>?

    func convert(amount: Double, from: String, to: String) async -> Conversion? {
        guard let table = await currentTable(), let fromRate = table.rates[from], let toRate = table.rates[to] else { return nil }
        return Conversion(value: amount * fromRate / toRate, date: table.date)
    }

    private func currentTable() async -> CurrencyToolProvider.Table? {
        // Refresh after an hour; CBR itself publishes one official table per day.
        if let table, let loadedAt, Date().timeIntervalSince(loadedAt) < 3600 { return table }
        if let request {
            if let fresh = await request.value {
                table = fresh
                loadedAt = .now
                return fresh
            }
            return table
        }
        let task = Task<CurrencyToolProvider.Table?, Never> {
            var components = URLComponents(string: "https://www.cbr.ru/scripts/XML_daily.asp")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "dd/MM/yyyy"
            components?.queryItems = [URLQueryItem(name: "date_req", value: formatter.string(from: .now))]
            guard let url = components?.url else { return nil }
            guard let (data, response) = try? await HTTP.get(url, userAgent: HTTP.appUserAgent, accept: nil), response.statusCode == 200 else { return nil }
            return CurrencyToolProvider.parse(data)
        }
        request = task
        if let fresh = await task.value {
            table = fresh
            loadedAt = .now
        }
        request = nil
        return table
    }
}
