import Foundation

/// Logical physical dimension supported by the unit converter.
public enum UnitCategory: String, Sendable {
    case length
    case mass
    case temperature
    case volume
    case storage
    case duration
    case speed
    case area
    case energy
    case pressure
}

/// Canonical unit descriptor backed by Foundation `Dimension` for exact conversions.
public struct UnitDefinition: @unchecked Sendable {
    public let category: UnitCategory
    public let dimension: Dimension
    public let displaySymbol: String
    /// Default target unit alias used when the user writes e.g. `70 kg` without `to ...`.
    public let defaultTargetAlias: String

    public init(
        category: UnitCategory,
        dimension: Dimension,
        displaySymbol: String,
        defaultTargetAlias: String
    ) {
        self.category = category
        self.dimension = dimension
        self.displaySymbol = displaySymbol
        self.defaultTargetAlias = defaultTargetAlias
    }
}

/// Central registry of physical units and natural-language aliases using Apple's `Measurement`.
///
/// Keeping all unit aliases and default counterpart mappings here avoids duplicating
/// unit tables between explicit (`to`/`in`) and implicit (`70 kg`) conversion paths.
public enum UnitRegistry {
    /// Resolves a normalized unit token (e.g. `"lbs"`, `"°c"`, `"sqft"`) to its definition.
    public static func resolve(_ rawAlias: String) -> UnitDefinition? {
        let key = normalizeAlias(rawAlias)
        return aliasTable[key]
    }

    /// Converts `value` from `source` to `target` if both share the same physical category.
    public static func convert(
        value: Double,
        from source: UnitDefinition,
        to target: UnitDefinition
    ) -> Double? {
        guard source.category == target.category else { return nil }
        let measurement = Measurement(value: value, unit: source.dimension)
        return measurement.converted(to: target.dimension).value
    }

    /// Formats a length given in `UnitLength.centimeters` or `UnitLength.feet` as feet & inches
    /// when helpful (e.g., `180 cm -> 5 ft 10.9 in`).
    public static func formatFeetAndInches(fromInches totalInches: Double) -> String {
        let sign = totalInches < 0 ? "-" : ""
        let absInches = abs(totalInches)
        var feet = Int(floor(absInches / 12.0))
        var remainingInches = absInches - Double(feet) * 12.0
        if (12.0 - remainingInches) < 0.05 {
            feet += 1
            remainingInches = 0
        }
        let inchesStr = MathParser.formatNumber(remainingInches, maxFractionDigits: 1, grouping: false)
        return "\(sign)\(feet) ft \(inchesStr) in"
    }

    private static func normalizeAlias(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "°", with: "")
            .replacingOccurrences(of: " ", with: "")
    }

    // MARK: - Alias Table

    private static let aliasTable: [String: UnitDefinition] = {
        var map: [String: UnitDefinition] = [:]

        func register(
            _ aliases: [String],
            category: UnitCategory,
            dimension: Dimension,
            symbol: String,
            defaultTarget: String
        ) {
            let def = UnitDefinition(
                category: category,
                dimension: dimension,
                displaySymbol: symbol,
                defaultTargetAlias: defaultTarget
            )
            for alias in aliases {
                map[alias] = def
            }
        }

        // Length & Height
        register(["mm", "millimeter", "millimeters", "millimetre", "millimetres"], category: .length, dimension: UnitLength.millimeters, symbol: "mm", defaultTarget: "in")
        register(["cm", "centimeter", "centimeters", "centimetre", "centimetres"], category: .length, dimension: UnitLength.centimeters, symbol: "cm", defaultTarget: "ft")
        register(["m", "meter", "meters", "metre", "metres"], category: .length, dimension: UnitLength.meters, symbol: "m", defaultTarget: "ft")
        register(["km", "kilometer", "kilometers", "kilometre", "kilometres"], category: .length, dimension: UnitLength.kilometers, symbol: "km", defaultTarget: "mi")
        register(["in", "inch", "inches", "\""], category: .length, dimension: UnitLength.inches, symbol: "in", defaultTarget: "cm")
        register(["ft", "foot", "feet", "'"], category: .length, dimension: UnitLength.feet, symbol: "ft", defaultTarget: "cm")
        register(["yd", "yard", "yards"], category: .length, dimension: UnitLength.yards, symbol: "yd", defaultTarget: "m")
        register(["mi", "mile", "miles"], category: .length, dimension: UnitLength.miles, symbol: "mi", defaultTarget: "km")

        // Mass / Weight
        register(["mg", "milligram", "milligrams"], category: .mass, dimension: UnitMass.milligrams, symbol: "mg", defaultTarget: "g")
        register(["g", "gram", "grams"], category: .mass, dimension: UnitMass.grams, symbol: "g", defaultTarget: "oz")
        register(["kg", "kilogram", "kilograms", "kilo", "kilos"], category: .mass, dimension: UnitMass.kilograms, symbol: "kg", defaultTarget: "lbs")
        register(["t", "tonne", "tonnes", "metricton", "metrictons"], category: .mass, dimension: UnitMass.metricTons, symbol: "t", defaultTarget: "kg")
        register(["oz", "ounce", "ounces"], category: .mass, dimension: UnitMass.ounces, symbol: "oz", defaultTarget: "g")
        register(["lb", "lbs", "pound", "pounds"], category: .mass, dimension: UnitMass.pounds, symbol: "lbs", defaultTarget: "kg")
        register(["st", "stone", "stones"], category: .mass, dimension: UnitMass.stones, symbol: "st", defaultTarget: "kg")

        // Temperature
        register(["c", "celsius", "centigrade"], category: .temperature, dimension: UnitTemperature.celsius, symbol: "°C", defaultTarget: "f")
        register(["f", "fahrenheit"], category: .temperature, dimension: UnitTemperature.fahrenheit, symbol: "°F", defaultTarget: "c")
        register(["k", "kelvin"], category: .temperature, dimension: UnitTemperature.kelvin, symbol: "K", defaultTarget: "c")

        // Volume
        register(["ml", "milliliter", "milliliters", "millilitre", "millilitres"], category: .volume, dimension: UnitVolume.milliliters, symbol: "mL", defaultTarget: "floz")
        register(["l", "liter", "liters", "litre", "litres"], category: .volume, dimension: UnitVolume.liters, symbol: "L", defaultTarget: "gal")
        register(["floz", "fluidounce", "fluidounces"], category: .volume, dimension: UnitVolume.fluidOunces, symbol: "fl oz", defaultTarget: "ml")
        register(["cup", "cups"], category: .volume, dimension: UnitVolume.cups, symbol: "cups", defaultTarget: "ml")
        register(["pt", "pint", "pints"], category: .volume, dimension: UnitVolume.pints, symbol: "pt", defaultTarget: "ml")
        register(["qt", "quart", "quarts"], category: .volume, dimension: UnitVolume.quarts, symbol: "qt", defaultTarget: "l")
        register(["gal", "gallon", "gallons"], category: .volume, dimension: UnitVolume.gallons, symbol: "gal", defaultTarget: "l")
        register(["tbsp", "tablespoon", "tablespoons"], category: .volume, dimension: UnitVolume.tablespoons, symbol: "tbsp", defaultTarget: "ml")
        register(["tsp", "teaspoon", "teaspoons"], category: .volume, dimension: UnitVolume.teaspoons, symbol: "tsp", defaultTarget: "ml")

        // Digital Storage (decimal & binary)
        register(["b", "byte", "bytes"], category: .storage, dimension: UnitInformationStorage.bytes, symbol: "B", defaultTarget: "kb")
        register(["kb", "kilobyte", "kilobytes"], category: .storage, dimension: UnitInformationStorage.kilobytes, symbol: "KB", defaultTarget: "mb")
        register(["mb", "megabyte", "megabytes"], category: .storage, dimension: UnitInformationStorage.megabytes, symbol: "MB", defaultTarget: "gb")
        register(["gb", "gigabyte", "gigabytes"], category: .storage, dimension: UnitInformationStorage.gigabytes, symbol: "GB", defaultTarget: "mb")
        register(["tb", "terabyte", "terabytes"], category: .storage, dimension: UnitInformationStorage.terabytes, symbol: "TB", defaultTarget: "gb")
        register(["kib", "kibibyte", "kibibytes"], category: .storage, dimension: UnitInformationStorage.kibibytes, symbol: "KiB", defaultTarget: "kb")
        register(["mib", "mebibyte", "mebibytes"], category: .storage, dimension: UnitInformationStorage.mebibytes, symbol: "MiB", defaultTarget: "mb")
        register(["gib", "gibibyte", "gibibytes"], category: .storage, dimension: UnitInformationStorage.gibibytes, symbol: "GiB", defaultTarget: "gb")

        // Duration
        register(["ms", "millisecond", "milliseconds"], category: .duration, dimension: UnitDuration.milliseconds, symbol: "ms", defaultTarget: "s")
        register(["s", "sec", "secs", "second", "seconds"], category: .duration, dimension: UnitDuration.seconds, symbol: "s", defaultTarget: "min")
        register(["min", "mins", "minute", "minutes"], category: .duration, dimension: UnitDuration.minutes, symbol: "min", defaultTarget: "hr")
        register(["h", "hr", "hrs", "hour", "hours"], category: .duration, dimension: UnitDuration.hours, symbol: "hr", defaultTarget: "min")

        // Speed
        register(["m/s", "mps"], category: .speed, dimension: UnitSpeed.metersPerSecond, symbol: "m/s", defaultTarget: "kmh")
        register(["kmh", "km/h", "kph"], category: .speed, dimension: UnitSpeed.kilometersPerHour, symbol: "km/h", defaultTarget: "mph")
        register(["mph"], category: .speed, dimension: UnitSpeed.milesPerHour, symbol: "mph", defaultTarget: "kmh")
        register(["kt", "kts", "knot", "knots"], category: .speed, dimension: UnitSpeed.knots, symbol: "knots", defaultTarget: "kmh")

        // Area
        register(["sqm", "m2", "sqmeter", "sqmeters"], category: .area, dimension: UnitArea.squareMeters, symbol: "m²", defaultTarget: "sqft")
        register(["sqft", "ft2", "sqfoot", "sqfeet"], category: .area, dimension: UnitArea.squareFeet, symbol: "ft²", defaultTarget: "sqm")
        register(["acre", "acres"], category: .area, dimension: UnitArea.acres, symbol: "acres", defaultTarget: "sqm")
        register(["ha", "hectare", "hectares"], category: .area, dimension: UnitArea.hectares, symbol: "ha", defaultTarget: "acres")

        // Energy
        register(["j", "joule", "joules"], category: .energy, dimension: UnitEnergy.joules, symbol: "J", defaultTarget: "kcal")
        register(["kj", "kilojoule", "kilojoules"], category: .energy, dimension: UnitEnergy.kilojoules, symbol: "kJ", defaultTarget: "kcal")
        register(["cal", "calorie", "calories"], category: .energy, dimension: UnitEnergy.calories, symbol: "cal", defaultTarget: "j")
        register(["kcal", "kilocalorie", "kilocalories"], category: .energy, dimension: UnitEnergy.kilocalories, symbol: "kcal", defaultTarget: "kj")

        // Pressure
        register(["pa", "pascal", "pascals"], category: .pressure, dimension: UnitPressure.newtonsPerMetersSquared, symbol: "Pa", defaultTarget: "kpa")
        register(["kpa", "kilopascal", "kilopascals"], category: .pressure, dimension: UnitPressure.kilopascals, symbol: "kPa", defaultTarget: "psi")
        register(["bar", "bars"], category: .pressure, dimension: UnitPressure.bars, symbol: "bar", defaultTarget: "psi")
        register(["psi"], category: .pressure, dimension: UnitPressure.poundsForcePerSquareInch, symbol: "psi", defaultTarget: "bar")

        return map
    }()
}
