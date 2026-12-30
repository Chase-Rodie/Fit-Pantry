//
//  FoodJournalViewModel.swift
//  Fit Pantry
//
//  Created by Lexie Reddon
//

import SwiftUI
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore


@MainActor class FoodJournalViewModel: ObservableObject {

    @Published var showingFoodJournalItemAddView = false
    
    @Published var breakfastFoodEntries: [FoodJournalItem] = []
    @Published var lunchFoodEntries: [FoodJournalItem] = []
    @Published var dinnerFoodEntries: [FoodJournalItem] = []
    @Published var errorMessage: String? = nil
    @Published var deletionError: String? = nil
    @Published private(set) var isDeletingEntry = false
    private var fetchIDs: [String: UUID] = [:]
    
    private let db = Firestore.firestore()
    private let collectionName = "foodEntries"
    @Published var now: Date = Date()
    
    func clearFoodEntries() {
        fetchIDs.removeAll()
        self.breakfastFoodEntries = []
        self.lunchFoodEntries = []
        self.dinnerFoodEntries = []
    }
    
    // Get all the foods a person has eaten for a specfic day
    func fetchFoodEntries(mealName: String, for date: Date, completion: @escaping () -> Void = {}) {
        guard let userID = Auth.auth().currentUser?.uid else {
            self.errorMessage = "User not authenticated"
            completion()
            return
        }
        self.now = date
        let dayKey = MealLogStore.dayKey(for: date)
        let mealKey = mealName.lowercased()
        let fetchID = UUID()
        fetchIDs[mealKey] = fetchID

        let docRef = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("mealLogs")
            .document(dayKey)

        docRef.getDocument { document, error in
            guard self.fetchIDs[mealKey] == fetchID,
                  MealLogStore.dayKey(for: self.now) == dayKey else {
                completion()
                return
            }
            if let error = error {
                self.errorMessage = "Error fetching meal log: \(error.localizedDescription)"
                completion()
                return
            }
            let mealData = document?.data()?[mealKey] as? [[String: Any]] ?? []
            let references = MealLogEntryReference.references(in: mealData, dayKey: dayKey, mealKey: mealKey)

            var entries: [(index: Int, food: FoodJournalItem)] = []
            let group = DispatchGroup()

            for (index, item) in mealData.enumerated() {
                let reference = references[index]
                guard
                    let foodID = item["foodID"] as? String,
                    let name = item["name"] as? String,
                    let amount = item["amount"] as? Double
                else {
                    print("Failed to parse item: \(item)")
                    continue
                }
                
                let unit = item["consumed_unit"] as? String ?? "g"
                let recordedGrams = item["consumed_grams"] as? Double
                let validRecordedGrams: Double? = recordedGrams.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                let knownGrams = UnitConverter.consumedGrams(amount: amount, unit: unit, portionGrams: validRecordedGrams)
                let usesEstimatedWeight = knownGrams == nil
                guard let grams = knownGrams ?? UnitConverter.legacyEstimatedGrams(amount: amount, unit: unit) else {
                    print("Missing valid portion weight for food ID \(foodID)")
                    continue
                }
                let foodDocumentID = item["foodDocID"] as? String ?? foodID

                group.enter()
                
                Firestore.firestore()
                    .collection("Food")
                    .document(foodDocumentID)
                    .getDocument { foodDoc, error in
                        defer { group.leave() }

                        if let error = error {
                            print("Error fetching food doc for ID \(foodID): \(error.localizedDescription)")
                            return
                        }

                        guard let data = foodDoc?.data() else {
                            print("No data for food ID \(foodID)")
                            return
                        }
                        
                        // The existing catalog is treated as nutrition per 100 g.
                        // Support the canonical fields used by search and the older aliases.
                        let scale = grams / 100
                        let rawCalories = (data["Calories"] as? Double ?? data["calories"] as? Double ?? 0) * scale
                        guard rawCalories.isFinite, rawCalories >= 0,
                              rawCalories <= Double(Int32.max) else { return }

                        let entry = FoodJournalItem(
                            id: reference.rowID,
                            name: name,
                            foodGroup: data["Food Group"] as? String ?? data["foodGroup"] as? String ?? "Unknown",
                            food_id: foodID,
                            calories: Int32(rawCalories.rounded()),
                            fat: (data["Fat (g)"] as? Double ?? data["fat"] as? Double ?? 0) * scale,
                            carbohydrates: (data["Carbohydrate (g)"] as? Double ?? data["carbohydrates"] as? Double ?? 0) * scale,
                            protein: (data["Protein (g)"] as? Double ?? data["protein"] as? Double ?? 0) * scale,
                            suitableFor: data["suitableFor"] as? [String] ?? [],
                            quantity: amount,
                            unit: unit,
                            consumedGrams: grams,
                            usesEstimatedWeight: usesEstimatedWeight,
                            logReference: reference
                        )

                        entries.append((index, entry))
                }
            }

            group.notify(queue: .main) {
                defer { completion() }
                guard self.fetchIDs[mealKey] == fetchID,
                      MealLogStore.dayKey(for: self.now) == dayKey else { return }

                let ordered = entries.sorted { $0.index < $1.index }.map { $0.food }
                self.setEntries(ordered, for: mealKey)
                self.saveLocally(foodEntries: ordered, for: mealKey)
            }
        }
    }

    private func setEntries(_ entries: [FoodJournalItem], for mealKey: String) {
        switch mealKey {
        case "breakfast": breakfastFoodEntries = entries
        case "lunch": lunchFoodEntries = entries
        case "dinner": dinnerFoodEntries = entries
        default: break
        }
    }

    func saveLocally(foodEntries: [FoodJournalItem], for mealName: String) {
        let encoder = JSONEncoder()
        if let encoded = try? encoder.encode(foodEntries) {
            UserDefaults.standard.set(encoded, forKey: "\(mealName.lowercased())foodEntries")
        }
    }
    
    func loadLocally(for mealName: String) -> [FoodJournalItem] {
        if let savedData = UserDefaults.standard.data(forKey: "foodEntries_\(mealName.lowercased())"),
           let decodedEntries = try? JSONDecoder().decode([FoodJournalItem].self, from: savedData) {
            return decodedEntries
        }
        return []
    }

    
    func deleteFoodEntry(mealName: String, food: FoodJournalItem) {
        guard !isDeletingEntry else { return }
        let date = now
        let mealKey = mealName.lowercased()
        guard let reference = food.logReference,
              reference.dayKey == MealLogStore.dayKey(for: date),
              reference.mealKey == mealKey else {
            deletionError = "Refresh the journal before deleting this entry."
            return
        }

        isDeletingEntry = true
        deletionError = nil
        MealLogStore.delete(reference) { error in
            if let error = error {
                self.deletionError = error.localizedDescription
            } else if MealLogStore.dayKey(for: self.now) == reference.dayKey {
                // Remove only the selected occurrence, never every matching food.
                switch mealKey {
                case "breakfast": self.breakfastFoodEntries.removeAll { $0.id == food.id }
                case "lunch": self.lunchFoodEntries.removeAll { $0.id == food.id }
                case "dinner": self.dinnerFoodEntries.removeAll { $0.id == food.id }
                default: break
                }
            }

            // Refresh legacy references, whose array positions may have moved.
            guard MealLogStore.dayKey(for: self.now) == reference.dayKey else {
                self.isDeletingEntry = false
                return
            }
            self.fetchFoodEntries(mealName: mealKey, for: date) {
                self.isDeletingEntry = false
            }
        }
    }

    func totalCaloriesForDay()-> Int {
        let breakfastCalories = breakfastFoodEntries.reduce(0) { $0 + Int($1.calories) }
        let lunchCalories = lunchFoodEntries.reduce(0) { $0 + Int($1.calories) }
        let dinnerCalories = dinnerFoodEntries.reduce(0) { $0 + Int($1.calories) }
        
        return breakfastCalories + lunchCalories + dinnerCalories
    }
    
    func totalFatForDay() -> Double {
        let breakfastFat = breakfastFoodEntries.reduce(0) { $0 + Double($1.fat)}
        let lunchFat = lunchFoodEntries.reduce(0) { $0 + Double($1.fat)}
        let dinnerFat = dinnerFoodEntries.reduce(0) { $0 + Double($1.fat)}
        
        return breakfastFat + lunchFat + dinnerFat
    }
    
    func totalCarbsForDay() -> Double {
        let breakfastCarbs = breakfastFoodEntries.reduce(0) { $0 + Double($1.carbohydrates)}
        let lunchCarbs = lunchFoodEntries.reduce(0) { $0 + Double($1.carbohydrates)}
        let dinnerCarbs = dinnerFoodEntries.reduce(0) { $0 + Double($1.carbohydrates)}
        
        return breakfastCarbs + lunchCarbs + dinnerCarbs
    }
    
    func totalProteinForDay() -> Double {
        let breakfastProtein = breakfastFoodEntries.reduce(0) { $0 + Double($1.protein)}
        let lunchProtein = lunchFoodEntries.reduce(0) { $0 + Double($1.protein)}
        let dinnerProtein = dinnerFoodEntries.reduce(0) { $0 + Double($1.protein)}
        
        return breakfastProtein + lunchProtein + dinnerProtein
    }
    
    var hasEstimatedWeights: Bool {
        (breakfastFoodEntries + lunchFoodEntries + dinnerFoodEntries)
            .contains { $0.usesEstimatedWeight == true }
    }

}

/// USED FOR CACLULATING MACROS
struct macroNutrients: Codable, Equatable {
    var cals: Double?
    var fat: Double?
    var carbs: Double?
    var protein: Double?
}

// Calculate user desired macros
class macroCalculator {
    static func getMacros(completion: @escaping (macroNutrients) -> Void) {
        guard let userID = Auth.auth().currentUser?.uid else {
            print("User not authenticated")
            completion(macroNutrients(cals: 2000, fat: 66.7, carbs: 250, protein: 100))
            return
        }

        let profileRef = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("UserInformation")
            .document("profile")

        profileRef.getDocument { document, error in
            if let error = error {
                print("Error fetching profile at getMacros(): \(error.localizedDescription)")
                completion(macroNutrients(cals: 2000, fat: 66.7, carbs: 250, protein: 100))
                return
            }

            let data = document?.data() ?? [:]
            let gender = data["gender"] as? String ?? "Other"
            let age = data["age"] as? Int32 ?? 25
            let weight = data["weight"] as? String ?? "170"
            let height = data["height"] as? String ?? "5, 9"
            let fitnessLevel = data["fitnessLevel"] as? String ?? "Beginner"
            let goal = data["goal"] as? String ?? "Maintain"
            
            // Parse height and convert into cm
            let parsedHeight = parseHeight(from: height)
            let height_cm = (parsedHeight.feet * 30.48) + (parsedHeight.inches * 2.54)
            
            // Parse weight and convert into kg
            let weight_kg = Double(parseWeight(from: weight) / 2.205)
            
            // Set base calories
            var calories = 10 * weight_kg
            calories = calories + (6.25 * height_cm)
            calories = calories - (5.0 * Double(age))
            
            // Adjust base calories based on gender
            if gender == "Male" {
                calories = calories + 5
            }
            else if gender == "Female" {
                calories = calories - 161
            }
            
            // Adjust base calories based on activity level
            if fitnessLevel == "Intermediate" {
                calories = calories * 1.55
            }
            else if fitnessLevel == "Advanced" {
                calories = calories * 1.9
            }
            else { // "Beginner" or not specified
                calories = calories * 1.2
            }
            
            // Adjust if calorie intake is too small
            if calories < 1200 {
                calories = 1200
            }
            
            // Macros
            var fat: Double = 0.0
            var carbs: Double = 0.0
            var protein: Double = 0.0
            
            // Adjust base calories based on goal
            if goal == "LoseWeight" {
                calories = calories - 400
                fat = calories * (1 / 30)
                carbs = calories * (9 / 80)
                protein = calories * (1 / 16)
            }
            else if goal == "GainWeight" {
                calories = calories + 400
                fat = calories * (1 / 45)
                carbs = calories * (1 / 8)
                protein = calories * (3 / 40)
            }
            else {
                fat = calories * (1 / 30)
                carbs = calories * (1 / 8)
                protein = calories * (1 / 20)
            }
            
            // Debugging code
            //let age2: Double = Double(age)

            //print("Profile Data: gender=\(gender), age=\(age), weight=\(weight), height=\(height), fitnessLevel=\(fitnessLevel), goal=\(goal)")
            //print("Age = \(age), height = \(height_cm), weight = \(weight_kg)")
            print("Calories= \(calories), Fat= \(fat), Carbs= \(carbs), Protein= \(protein)")

            completion(macroNutrients(cals: calories, fat: fat, carbs: carbs, protein: protein))
        }
    }
    
    static func parseHeight(from heightString: String) -> (feet: Double, inches: Double) {
        let components = heightString
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }

        if components.count == 2,
           let feet = Double(components[0]),
           let inches = Double(components[1]) {
            return (feet, inches)
        } else {
            return (5, 6) // default if parsing fails
        }
    }
    
    static func parseWeight(from weightString: String) -> Double {
        let pattern = #"(\d+(\.\d+)?)"#
        
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: weightString, range: NSRange(weightString.startIndex..., in: weightString)),
           let range = Range(match.range(at: 1), in: weightString) {
            
            let numberString = String(weightString[range])
            return Double(numberString) ?? 175.0
        }
        
        return 175.0 // default fallback
    }

}
