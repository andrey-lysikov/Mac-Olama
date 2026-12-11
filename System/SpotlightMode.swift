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
    // The grammar excludes names, assignments, comparisons and literals before JSC.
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
        if features.converters, let request = unitConversion(text) { return request }
        if features.converters, let request = conversion(text, target: features.targetCurrency) { return request }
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

    private static let unitDays = UnitDuration(symbol: "d", converter: UnitConverterLinear(coefficient: 86_400))
    private static let unitWeeks = UnitDuration(symbol: "wk", converter: UnitConverterLinear(coefficient: 604_800))

    private static let unitAliases: [String: Dimension] = [
        // Length
        "мм": UnitLength.millimeters, "mm": UnitLength.millimeters,
        "миллиметр": UnitLength.millimeters, "миллиметра": UnitLength.millimeters, "миллиметров": UnitLength.millimeters, "миллиметры": UnitLength.millimeters,
        "millimeter": UnitLength.millimeters, "millimeters": UnitLength.millimeters,
        "см": UnitLength.centimeters, "cm": UnitLength.centimeters,
        "сантиметр": UnitLength.centimeters, "сантиметра": UnitLength.centimeters, "сантиметров": UnitLength.centimeters, "сантиметры": UnitLength.centimeters,
        "centimeter": UnitLength.centimeters, "centimeters": UnitLength.centimeters,
        "м": UnitLength.meters, "m": UnitLength.meters,
        "метр": UnitLength.meters, "метра": UnitLength.meters, "метров": UnitLength.meters, "метры": UnitLength.meters,
        "meter": UnitLength.meters, "meters": UnitLength.meters, "metre": UnitLength.meters, "metres": UnitLength.meters,
        "км": UnitLength.kilometers, "km": UnitLength.kilometers,
        "километр": UnitLength.kilometers, "километра": UnitLength.kilometers, "километров": UnitLength.kilometers, "километры": UnitLength.kilometers,
        "kilometer": UnitLength.kilometers, "kilometers": UnitLength.kilometers, "kilometre": UnitLength.kilometers, "kilometres": UnitLength.kilometers,
        "мили": UnitLength.miles, "миль": UnitLength.miles, "миля": UnitLength.miles, "mi": UnitLength.miles, "mile": UnitLength.miles, "miles": UnitLength.miles,
        "ярд": UnitLength.yards, "ярда": UnitLength.yards, "ярдов": UnitLength.yards, "ярды": UnitLength.yards, "yd": UnitLength.yards, "yard": UnitLength.yards, "yards": UnitLength.yards,
        "фт": UnitLength.feet, "фут": UnitLength.feet, "фута": UnitLength.feet, "футов": UnitLength.feet, "футы": UnitLength.feet,
        "ft": UnitLength.feet, "foot": UnitLength.feet, "feet": UnitLength.feet,
        "дюйм": UnitLength.inches, "дюйма": UnitLength.inches, "дюймов": UnitLength.inches, "дюймы": UnitLength.inches,
        "in": UnitLength.inches, "inch": UnitLength.inches, "inches": UnitLength.inches,
        "морск": UnitLength.nauticalMiles, "nm": UnitLength.nauticalMiles, "nmi": UnitLength.nauticalMiles,
        // Mass
        "мг": UnitMass.milligrams, "mg": UnitMass.milligrams,
        "миллиграмм": UnitMass.milligrams, "миллиграмма": UnitMass.milligrams, "миллиграммов": UnitMass.milligrams, "миллиграммы": UnitMass.milligrams,
        "milligram": UnitMass.milligrams, "milligrams": UnitMass.milligrams,
        "г": UnitMass.grams, "гр": UnitMass.grams, "g": UnitMass.grams,
        "грамм": UnitMass.grams, "грамма": UnitMass.grams, "граммов": UnitMass.grams, "граммы": UnitMass.grams, "gram": UnitMass.grams, "grams": UnitMass.grams,
        "кг": UnitMass.kilograms, "kg": UnitMass.kilograms,
        "килограмм": UnitMass.kilograms, "килограмма": UnitMass.kilograms, "килограммов": UnitMass.kilograms, "килограммы": UnitMass.kilograms,
        "kilogram": UnitMass.kilograms, "kilograms": UnitMass.kilograms,
        "т": UnitMass.metricTons, "тонна": UnitMass.metricTons, "тонны": UnitMass.metricTons, "тонн": UnitMass.metricTons, "t": UnitMass.metricTons,
        "ton": UnitMass.metricTons, "tons": UnitMass.metricTons, "tonne": UnitMass.metricTons, "tonnes": UnitMass.metricTons,
        "фунт": UnitMass.pounds, "фунта": UnitMass.pounds, "фунтов": UnitMass.pounds, "фунты": UnitMass.pounds,
        "lb": UnitMass.pounds, "lbs": UnitMass.pounds, "pound": UnitMass.pounds, "pounds": UnitMass.pounds,
        "унция": UnitMass.ounces, "унции": UnitMass.ounces, "унций": UnitMass.ounces, "oz": UnitMass.ounces, "ounce": UnitMass.ounces, "ounces": UnitMass.ounces,
        "стоун": UnitMass.stones, "ст": UnitMass.stones, "st": UnitMass.stones, "stone": UnitMass.stones, "stones": UnitMass.stones,
        // Duration
        "мс": UnitDuration.milliseconds, "ms": UnitDuration.milliseconds,
        "миллисекунда": UnitDuration.milliseconds, "миллисекунды": UnitDuration.milliseconds, "миллисекунд": UnitDuration.milliseconds,
        "millisecond": UnitDuration.milliseconds, "milliseconds": UnitDuration.milliseconds,
        "с": UnitDuration.seconds, "сек": UnitDuration.seconds, "s": UnitDuration.seconds, "sec": UnitDuration.seconds, "secs": UnitDuration.seconds,
        "секунда": UnitDuration.seconds, "секунды": UnitDuration.seconds, "секунд": UnitDuration.seconds, "second": UnitDuration.seconds, "seconds": UnitDuration.seconds,
        "мин": UnitDuration.minutes, "min": UnitDuration.minutes, "mins": UnitDuration.minutes,
        "минута": UnitDuration.minutes, "минуты": UnitDuration.minutes, "минут": UnitDuration.minutes, "minute": UnitDuration.minutes, "minutes": UnitDuration.minutes,
        "ч": UnitDuration.hours, "час": UnitDuration.hours, "часа": UnitDuration.hours, "часов": UnitDuration.hours,
        "h": UnitDuration.hours, "hr": UnitDuration.hours, "hrs": UnitDuration.hours, "hour": UnitDuration.hours, "hours": UnitDuration.hours,
        "д": unitDays, "день": unitDays, "дня": unitDays, "дней": unitDays, "day": unitDays, "days": unitDays,
        "нед": unitWeeks, "неделя": unitWeeks, "недели": unitWeeks, "недель": unitWeeks, "wk": unitWeeks, "week": unitWeeks, "weeks": unitWeeks,
        // Temperature
        "°c": UnitTemperature.celsius, "c": UnitTemperature.celsius, "°с": UnitTemperature.celsius,
        "цельсий": UnitTemperature.celsius, "цельсия": UnitTemperature.celsius, "celsius": UnitTemperature.celsius,
        "°f": UnitTemperature.fahrenheit, "f": UnitTemperature.fahrenheit,
        "фаренгейт": UnitTemperature.fahrenheit, "фаренгейта": UnitTemperature.fahrenheit, "fahrenheit": UnitTemperature.fahrenheit,
        "k": UnitTemperature.kelvin, "к": UnitTemperature.kelvin, "кельвин": UnitTemperature.kelvin, "кельвинов": UnitTemperature.kelvin, "kelvin": UnitTemperature.kelvin,
        // Volume
        "мл": UnitVolume.milliliters, "ml": UnitVolume.milliliters,
        "миллилитр": UnitVolume.milliliters, "миллилитра": UnitVolume.milliliters, "миллилитров": UnitVolume.milliliters, "миллилитры": UnitVolume.milliliters,
        "milliliter": UnitVolume.milliliters, "milliliters": UnitVolume.milliliters, "millilitre": UnitVolume.milliliters, "millilitres": UnitVolume.milliliters,
        "л": UnitVolume.liters, "l": UnitVolume.liters,
        "литр": UnitVolume.liters, "литра": UnitVolume.liters, "литров": UnitVolume.liters, "литры": UnitVolume.liters,
        "liter": UnitVolume.liters, "liters": UnitVolume.liters, "litre": UnitVolume.liters, "litres": UnitVolume.liters,
        "галлон": UnitVolume.gallons, "галлона": UnitVolume.gallons, "галлонов": UnitVolume.gallons, "галлоны": UnitVolume.gallons,
        "gal": UnitVolume.gallons, "gallon": UnitVolume.gallons, "gallons": UnitVolume.gallons,
        "пинт": UnitVolume.pints, "пинта": UnitVolume.pints, "пинты": UnitVolume.pints, "pt": UnitVolume.pints, "pint": UnitVolume.pints, "pints": UnitVolume.pints,
        "чаш": UnitVolume.cups, "чашка": UnitVolume.cups, "чашки": UnitVolume.cups, "чашек": UnitVolume.cups, "cup": UnitVolume.cups, "cups": UnitVolume.cups,
        "стл": UnitVolume.tablespoons, "tbsp": UnitVolume.tablespoons, "tablespoon": UnitVolume.tablespoons, "tablespoons": UnitVolume.tablespoons,
        "чл": UnitVolume.teaspoons, "tsp": UnitVolume.teaspoons, "teaspoon": UnitVolume.teaspoons, "teaspoons": UnitVolume.teaspoons,
        "floz": UnitVolume.fluidOunces, "fl.oz": UnitVolume.fluidOunces, "fluidounce": UnitVolume.fluidOunces, "fluidounces": UnitVolume.fluidOunces,
        // Data
        "б": UnitInformationStorage.bytes, "b": UnitInformationStorage.bytes,
        "байт": UnitInformationStorage.bytes, "байта": UnitInformationStorage.bytes, "байтов": UnitInformationStorage.bytes, "byte": UnitInformationStorage.bytes, "bytes": UnitInformationStorage.bytes,
        "бит": UnitInformationStorage.bits, "bit": UnitInformationStorage.bits, "bits": UnitInformationStorage.bits,
        "кб": UnitInformationStorage.kilobytes, "kb": UnitInformationStorage.kilobytes,
        "килобайт": UnitInformationStorage.kilobytes, "килобайта": UnitInformationStorage.kilobytes, "килобайтов": UnitInformationStorage.kilobytes,
        "kilobyte": UnitInformationStorage.kilobytes, "kilobytes": UnitInformationStorage.kilobytes,
        "мб": UnitInformationStorage.megabytes, "mb": UnitInformationStorage.megabytes,
        "мегабайт": UnitInformationStorage.megabytes, "мегабайта": UnitInformationStorage.megabytes, "мегабайтов": UnitInformationStorage.megabytes,
        "megabyte": UnitInformationStorage.megabytes, "megabytes": UnitInformationStorage.megabytes,
        "гб": UnitInformationStorage.gigabytes, "gb": UnitInformationStorage.gigabytes,
        "гигабайт": UnitInformationStorage.gigabytes, "гигабайта": UnitInformationStorage.gigabytes, "гигабайтов": UnitInformationStorage.gigabytes,
        "gigabyte": UnitInformationStorage.gigabytes, "gigabytes": UnitInformationStorage.gigabytes,
        "тб": UnitInformationStorage.terabytes, "tb": UnitInformationStorage.terabytes,
        "терабайт": UnitInformationStorage.terabytes, "терабайта": UnitInformationStorage.terabytes, "терабайтов": UnitInformationStorage.terabytes,
        "terabyte": UnitInformationStorage.terabytes, "terabytes": UnitInformationStorage.terabytes,
        // Speed
        "км/ч": UnitSpeed.kilometersPerHour, "km/h": UnitSpeed.kilometersPerHour, "kmh": UnitSpeed.kilometersPerHour, "kph": UnitSpeed.kilometersPerHour,
        "м/с": UnitSpeed.metersPerSecond, "m/s": UnitSpeed.metersPerSecond, "mps": UnitSpeed.metersPerSecond,
        "миль/ч": UnitSpeed.milesPerHour, "mph": UnitSpeed.milesPerHour,
        "узел": UnitSpeed.knots, "узла": UnitSpeed.knots, "узлов": UnitSpeed.knots, "kn": UnitSpeed.knots, "kt": UnitSpeed.knots, "knot": UnitSpeed.knots, "knots": UnitSpeed.knots,
        // Area
        "мм²": UnitArea.squareMillimeters, "mm2": UnitArea.squareMillimeters, "мм2": UnitArea.squareMillimeters,
        "см²": UnitArea.squareCentimeters, "cm2": UnitArea.squareCentimeters, "см2": UnitArea.squareCentimeters,
        "м²": UnitArea.squareMeters, "m2": UnitArea.squareMeters, "м2": UnitArea.squareMeters,
        "км²": UnitArea.squareKilometers, "km2": UnitArea.squareKilometers, "км2": UnitArea.squareKilometers,
        "га": UnitArea.hectares, "ha": UnitArea.hectares, "гектар": UnitArea.hectares, "гектара": UnitArea.hectares, "гектаров": UnitArea.hectares,
        "hectare": UnitArea.hectares, "hectares": UnitArea.hectares,
        "акр": UnitArea.acres, "акра": UnitArea.acres, "акров": UnitArea.acres, "acre": UnitArea.acres, "acres": UnitArea.acres,
        "фт²": UnitArea.squareFeet, "ft2": UnitArea.squareFeet, "sqft": UnitArea.squareFeet,
        // Pressure
        "па": UnitPressure.newtonsPerMetersSquared, "pa": UnitPressure.newtonsPerMetersSquared,
        "паскаль": UnitPressure.newtonsPerMetersSquared, "паскаля": UnitPressure.newtonsPerMetersSquared, "паскалей": UnitPressure.newtonsPerMetersSquared,
        "pascal": UnitPressure.newtonsPerMetersSquared, "pascals": UnitPressure.newtonsPerMetersSquared,
        "кпа": UnitPressure.kilopascals, "kpa": UnitPressure.kilopascals, "kilopascal": UnitPressure.kilopascals, "kilopascals": UnitPressure.kilopascals,
        "мпа": UnitPressure.megapascals, "mpa": UnitPressure.megapascals, "megapascal": UnitPressure.megapascals, "megapascals": UnitPressure.megapascals,
        "бар": UnitPressure.bars, "bar": UnitPressure.bars, "bars": UnitPressure.bars,
        "мбар": UnitPressure.millibars, "mbar": UnitPressure.millibars, "millibar": UnitPressure.millibars, "millibars": UnitPressure.millibars,
        "psi": UnitPressure.poundsForcePerSquareInch, "ммрт": UnitPressure.millimetersOfMercury, "mmhg": UnitPressure.millimetersOfMercury,
        // Energy
        "дж": UnitEnergy.joules, "j": UnitEnergy.joules, "джоуль": UnitEnergy.joules, "джоуля": UnitEnergy.joules, "джоулей": UnitEnergy.joules,
        "joule": UnitEnergy.joules, "joules": UnitEnergy.joules,
        "кдж": UnitEnergy.kilojoules, "kj": UnitEnergy.kilojoules,
        "килоджоуль": UnitEnergy.kilojoules, "килоджоуля": UnitEnergy.kilojoules, "килоджоулей": UnitEnergy.kilojoules,
        "kilojoule": UnitEnergy.kilojoules, "kilojoules": UnitEnergy.kilojoules,
        "кал": UnitEnergy.calories, "cal": UnitEnergy.calories, "калория": UnitEnergy.calories, "калории": UnitEnergy.calories, "калорий": UnitEnergy.calories,
        "calorie": UnitEnergy.calories, "calories": UnitEnergy.calories,
        "ккал": UnitEnergy.kilocalories, "kcal": UnitEnergy.kilocalories,
        "килокалория": UnitEnergy.kilocalories, "килокалории": UnitEnergy.kilocalories, "килокалорий": UnitEnergy.kilocalories,
        "kilocalorie": UnitEnergy.kilocalories, "kilocalories": UnitEnergy.kilocalories,
        "квтч": UnitEnergy.kilowattHours, "kwh": UnitEnergy.kilowattHours, "kilowatthour": UnitEnergy.kilowattHours, "kilowatthours": UnitEnergy.kilowattHours,
        // Power
        "вт": UnitPower.watts, "w": UnitPower.watts, "ватт": UnitPower.watts, "ватта": UnitPower.watts, "ваттов": UnitPower.watts, "watt": UnitPower.watts, "watts": UnitPower.watts,
        "квт": UnitPower.kilowatts, "kw": UnitPower.kilowatts, "киловатт": UnitPower.kilowatts, "киловатта": UnitPower.kilowatts, "киловаттов": UnitPower.kilowatts,
        "kilowatt": UnitPower.kilowatts, "kilowatts": UnitPower.kilowatts,
        "лс": UnitPower.horsepower, "hp": UnitPower.horsepower,
    ]

    static func unitConversion(_ text: String) -> SpotlightIntent? {
        let pattern = #"^([+-]?(?:[0-9]+(?:[.,][0-9]+)?|[.,][0-9]+))\s*([^\s0-9]+)(?:\s+(?:in|to|в)\s+([^\s0-9]+))?$"#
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
        guard compatibleUnits(from, target) else { return nil }
        let value = Measurement(value: amount, unit: from).converted(to: target).value
        return .unitConversion(amount: amount, from: fromText, to: target.symbol, value: value)
    }

    private static func compatibleUnits(_ from: Dimension, _ to: Dimension) -> Bool {
        switch (from, to) {
        case (is UnitLength, is UnitLength), (is UnitMass, is UnitMass), (is UnitDuration, is UnitDuration),
            (is UnitTemperature, is UnitTemperature), (is UnitVolume, is UnitVolume),
            (is UnitInformationStorage, is UnitInformationStorage), (is UnitSpeed, is UnitSpeed),
            (is UnitArea, is UnitArea), (is UnitPressure, is UnitPressure), (is UnitEnergy, is UnitEnergy),
            (is UnitPower, is UnitPower):
            true
        default: false
        }
    }

    private static func defaultUnit(for dimension: Dimension) -> Dimension? {
        switch dimension {
        case is UnitLength:
            if dimension == UnitLength.kilometers { return UnitLength.miles }
            if dimension == UnitLength.miles { return UnitLength.kilometers }
            if dimension == UnitLength.centimeters { return UnitLength.inches }
            if dimension == UnitLength.inches { return UnitLength.centimeters }
            if dimension == UnitLength.meters { return UnitLength.feet }
            if dimension == UnitLength.feet { return UnitLength.meters }
            return UnitLength.kilometers
        case is UnitMass:
            if dimension == UnitMass.kilograms { return UnitMass.pounds }
            if dimension == UnitMass.pounds { return UnitMass.kilograms }
            if dimension == UnitMass.grams { return UnitMass.kilograms }
            if dimension == UnitMass.milligrams { return UnitMass.grams }
            if dimension == UnitMass.ounces { return UnitMass.grams }
            return UnitMass.kilograms
        case is UnitDuration:
            if dimension == UnitDuration.milliseconds { return UnitDuration.seconds }
            if dimension == UnitDuration.seconds { return UnitDuration.milliseconds }
            if dimension == UnitDuration.minutes { return UnitDuration.seconds }
            if dimension == UnitDuration.hours { return UnitDuration.minutes }
            if dimension == unitDays { return UnitDuration.hours }
            if dimension == unitWeeks { return unitDays }
            return UnitDuration.seconds
        case is UnitTemperature: return dimension == UnitTemperature.celsius ? UnitTemperature.fahrenheit : UnitTemperature.celsius
        case is UnitVolume: return dimension == UnitVolume.liters ? UnitVolume.gallons : UnitVolume.liters
        case is UnitInformationStorage: return dimension == UnitInformationStorage.gigabytes ? UnitInformationStorage.megabytes : UnitInformationStorage.gigabytes
        case is UnitSpeed: return dimension == UnitSpeed.kilometersPerHour ? UnitSpeed.milesPerHour : UnitSpeed.kilometersPerHour
        case is UnitArea: return dimension == UnitArea.squareMeters ? UnitArea.hectares : UnitArea.squareMeters
        case is UnitPressure: return dimension == UnitPressure.bars ? UnitPressure.kilopascals : UnitPressure.bars
        case is UnitEnergy: return dimension == UnitEnergy.kilocalories ? UnitEnergy.kilojoules : UnitEnergy.kilocalories
        case is UnitPower: return dimension == UnitPower.horsepower ? UnitPower.kilowatts : UnitPower.horsepower
        default: return nil
        }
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
        return String(localized: "\(days) days", table: "System")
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
        // Multi-word questions go to the model; app names and launch commands need no round trip.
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
        // Compact form: 100aed, 100$, 100 €. The longer form also takes a destination.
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
        // Aliases for common English/Russian spellings of built-in applications.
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
