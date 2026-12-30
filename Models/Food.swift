//
//  Foods.swift
//  Fit Pantry
//
//  Created by Zach Greenhill on 11/29/24.
//

import Foundation
import CryptoKit

// Model for Foods
struct Food: Identifiable, Decodable, Encodable, Sendable {
    var id: String
    var name: String
    var foodGroup: String
    var food_id: Int32
    var calories: Double  
    var fat: Double
    var carbohydrates: Double
    var protein: Double
    var suitableFor: [String]
}

// Model for Pantry Item
struct PantryItem: Identifiable, Decodable {
    let id: String
    let food_id: Int
    let name: String
    let quantity: Double
    let unit: String
}


struct FoodJournalItem: Identifiable, Decodable, Encodable {
    var id: String
    var name: String
    var foodGroup: String
    var food_id: String
    var calories: Int32
    var fat: Double //Float32
    var carbohydrates: Double //Float32
    var protein: Double //Float32
    var suitableFor: [String]
    var quantity: Double
    var unit: String
    var consumedGrams: Double? = nil
    var usesEstimatedWeight: Bool? = nil
    var logReference: MealLogEntryReference? = nil
}

struct DailyTargets {
    let calories: Int
    let protein: Int
    let fats: Int
    let carbs: Int
}

// A food catalog ID identifies a type of food. A log reference identifies one
// occasion on which it was eaten, even if its label and quantity are identical.
struct MealLogEntryReference: Codable, Equatable, Sendable {
    let dayKey: String
    let mealKey: String
    let entryID: String?
    let legacyIndex: Int?
    let legacySnapshot: String?

    static func new(dayKey: String, mealKey: String) -> Self {
        Self(dayKey: dayKey, mealKey: mealKey.lowercased(),
             entryID: UUID().uuidString, legacyIndex: nil, legacySnapshot: nil)
    }

    static func references(in entries: [[String: Any]], dayKey: String, mealKey: String) -> [Self] {
        let signature = snapshotSignature(entries)
        return entries.enumerated().map { index, entry in
            let id: String? = (entry["entryID"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return Self(dayKey: dayKey, mealKey: mealKey.lowercased(), entryID: id,
                        legacyIndex: id == nil ? index : nil,
                        legacySnapshot: id == nil ? signature : nil)
        }
    }

    var rowID: String {
        entryID ?? "legacy-\(dayKey)-\(mealKey)-\(legacyIndex ?? -1)"
    }

    func index(in entries: [[String: Any]]) -> Int? {
        if let entryID = entryID {
            let matches = entries.indices.filter { entries[$0]["entryID"] as? String == entryID }
            return matches.count == 1 ? matches.first : nil
        }
        // Older logs have no IDs. Only remove the exact position the user
        // saw if the entire saved meal array is still unchanged.
        guard let index = legacyIndex, entries.indices.contains(index),
              let signature = legacySnapshot,
              signature == Self.snapshotSignature(entries),
              (entries[index]["entryID"] as? String ?? "").isEmpty else {
            return nil
        }
        return index
    }

    private static func snapshotSignature(_ entries: [[String: Any]]) -> String? {
        guard JSONSerialization.isValidJSONObject(entries),
              let data = try? JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys]) else {
            return nil
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
