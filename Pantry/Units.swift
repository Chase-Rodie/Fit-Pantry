//
//  Units.swift
//  Fit Pantry
//
//  Created by Heather Amistani on 4/20/25.
//

import Foundation

// Weight, volume and item counts represent different kinds of quantities.
// A food's density or portion weight is needed to convert between them.
struct UnitConverter {
    static let weightUnits = ["g", "oz", "lbs", "kg"]
    static let volumeUnits = ["ml", "L", "tsp", "tbsp", "cup", "gal"]
    static let countUnits = ["piece", "slice", "egg", "clove", "serving", "can", "loaf"]

    private static let gramsPerUnit: [String: Double] = [
        "mg": 0.001, "g": 1, "oz": 28.349523125,
        "lbs": 453.59237, "kg": 1000
    ]
    private static let millilitersPerUnit: [String: Double] = [
        "ml": 1, "L": 1000, "tsp": 4.92892159375,
        "tbsp": 14.78676478125, "cup": 236.5882365,
        "gal": 3785.411784
    ]

    static func isWeight(_ unit: String) -> Bool {
        gramsPerUnit[unit] != nil
    }

    static func isSupported(_ unit: String) -> Bool {
        isWeight(unit) || millilitersPerUnit[unit] != nil || countUnits.contains(unit)
    }

    // Only offer units that can be safely converted using the inventory unit.
    static func compatibleUnits(with unit: String) -> [String] {
        if isWeight(unit) {
            return unit == "mg" ? weightUnits + ["mg"] : weightUnits
        }
        if millilitersPerUnit[unit] != nil { return volumeUnits }
        return [unit]
    }

    static func convert(amount: Double, from fromUnit: String, to toUnit: String) -> Double? {
        guard amount.isFinite, amount >= 0,
              isSupported(fromUnit), isSupported(toUnit) else { return nil }
        if fromUnit == toUnit { return amount }

        let converted: Double
        if let from = gramsPerUnit[fromUnit], let to = gramsPerUnit[toUnit] {
            converted = amount * (from / to)
        } else if let from = millilitersPerUnit[fromUnit], let to = millilitersPerUnit[toUnit] {
            converted = amount * (from / to)
        } else {
            return nil
        }
        return converted.isFinite ? converted : nil
    }

    static func quantity(from text: String) -> Double? {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = Double(input)
        guard let value = value, value.isFinite, value > 0 else { return nil }
        return value
    }

    // Keep small nonzero quantities visible without unnecessary trailing zeroes.
    // This is display-only; the stored Double is never rounded.
    static func displayQuantity(_ amount: Double) -> String {
        guard amount.isFinite else { return "—" }
        if amount == 0 { return "0" }
        return String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), amount)
    }

    static func displayAmount(_ amount: Double, unit: String) -> String {
        let plural: [String: String] = [
            "piece": "pieces", "slice": "slices", "egg": "eggs", "clove": "cloves",
            "serving": "servings", "can": "cans", "loaf": "loaves"
        ]
        let label = amount == 1 ? unit : (plural[unit] ?? unit)
        return "\(displayQuantity(amount)) \(label)"
    }

    // Keep ingredient-specific count units out of unrelated food pickers,
    // while continuing to display and allow any already-stored count unit.
    static func countOptions(for name: String, including currentUnit: String) -> [String] {
        let preferred = suggestedUnit(for: name)
        return countUnits.filter { unit in
            !["egg", "clove"].contains(unit) || unit == preferred || unit == currentUnit
        }
    }

    // A non-weight quantity needs the total grams of the actual portion,
    // not a guessed universal weight for a cup, slice, or serving.
    static func consumedGrams(amount: Double, unit: String, portionGrams: Double?) -> Double? {
        guard amount.isFinite, amount > 0, isSupported(unit) else { return nil }
        if isWeight(unit) {
            guard let grams = convert(amount: amount, from: unit, to: "g"), grams > 0 else { return nil }
            return grams
        }
        guard let grams = portionGrams, grams.isFinite, grams > 0 else { return nil }
        return grams
    }

    // Suggest a convenient unit for records whose names explicitly describe a
    // countable portion. The user can still choose weight or volume.
    static func suggestedUnit(for name: String) -> String {
        let words = name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        if words.contains("slice") || words.contains("slices") { return "slice" }
        if words.contains("loaf") || words.contains("loaves") { return "loaf" }
        if words.contains("waffle") || words.contains("waffles") { return "piece" }
        // Ordinary sliced breads are convenient to log by slice. Do not
        // infer a gram weight from the name or extend this to mixed dishes.
        let normalizedName = words.filter { !$0.isEmpty }.joined(separator: " ")
        let wholeEggNames: Set<String> = [
            "egg", "eggs", "egg raw", "eggs raw", "raw egg", "raw eggs",
            "whole egg", "whole eggs", "egg whole", "eggs whole",
            "whole egg raw", "whole eggs raw", "egg whole raw", "eggs whole raw",
            "egg hard boiled", "eggs hard boiled", "hard boiled egg", "hard boiled eggs"
        ]
        let garlicNames: Set<String> = [
            "garlic", "garlic raw", "raw garlic", "garlic clove", "garlic cloves"
        ]
        if wholeEggNames.contains(normalizedName) { return "egg" }
        if garlicNames.contains(normalizedName) { return "clove" }

        let slicedBreadNames: Set<String> = [
            "white bread", "bread white", "whole wheat bread", "bread whole wheat",
            "wheat bread", "bread wheat", "rye bread", "bread rye",
            "sourdough bread", "bread sourdough", "multigrain bread", "bread multigrain"
        ]
        if slicedBreadNames.contains(normalizedName) { return "slice" }
        return "g"
    }

    // Older saved non-weight meal logs lack actual portion weights. Maintain
    // their original estimates for compatibility, and flag them in the UI.
    static func legacyEstimatedGrams(amount: Double, unit: String) -> Double? {
        if let grams = consumedGrams(amount: amount, unit: unit, portionGrams: nil) {
            return grams
        }
        let oldRatios: [String: Double] = [
            "cup": 340, "tbsp": 14.175, "tsp": 5.69, "slice": 35,
            "can": 340.2, "loaf": 800, "ml": 1, "L": 1000, "gal": 3785.411
        ]
        guard amount.isFinite, amount > 0, let factor = oldRatios[unit] else { return nil }
        let grams = amount * factor
        return grams.isFinite ? grams : nil
    }
}
