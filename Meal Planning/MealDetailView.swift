//
//  MealDetailView.swift
//  Fit Pantry
//
//  Created by Heather Amistani on 02/28/2025
//

import SwiftUI
import Foundation
import Firebase
import FirebaseFirestore

// Format catalog nutrient values for display only. The source values and
// the nutrition calculations elsewhere in the app remain unrounded.
enum NutritionDetailDisplay {
    static func amount(_ value: Double?, unit: String, locale: Locale = .current) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        if value > 0 && value < 0.01 {
            let minimum = formatter.string(from: NSNumber(value: 0.01)) ?? "0.01"
            return "<\(minimum) \(unit)"
        }
        guard let formatted = formatter.string(from: NSNumber(value: value)) else { return "—" }
        return "\(formatted) \(unit)"
    }
}

// Displays detailed nutrition facts and food metadata for a specific food item.
struct MealDetailView: View {
    let meal: String
    let foodID: String
    @State private var foodDetails: [String: Any]?
    @State private var isLoading = false
    @State private var failedToLoad = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(foodDetails?["name"] as? String ?? meal)
                    .font(.largeTitle)
                    .fontWeight(.bold)

                Text("Nutrition facts per 100 g")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                if let details = foodDetails {
                    VStack(spacing: 0) {
                        nutrientRow("Calories", value: nutrient(in: details, keys: ["calories", "Calories"]), unit: "kcal")
                        Divider()
                        nutrientRow("Protein", value: nutrient(in: details, keys: ["protein", "Protein (g)"]), unit: "g")
                        Divider()
                        nutrientRow("Carbohydrates", value: nutrient(in: details, keys: ["carbohydrates", "Carbohydrate (g)"]), unit: "g")
                        Divider()
                        nutrientRow("Fat", value: nutrient(in: details, keys: ["fat", "Fat (g)"]), unit: "g")
                        Divider()
                        nutrientRow("Sugar", value: nutrient(in: details, keys: ["sugars", "Sugar (g)", "Sugars (g)"]), unit: "g")
                    }

                    if let foodGroup = (details["food_group"] as? String ?? details["Food Group"] as? String),
                       !foodGroup.isEmpty {
                        Text("Food group: \(foodGroup)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if failedToLoad {
                    Text("Couldn't load nutrition facts.")
                        .foregroundStyle(.secondary)
                    Button("Retry") { loadDetails() }
                } else {
                    ProgressView("Loading nutrition facts…")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onAppear {
            if foodDetails == nil && !isLoading {
                loadDetails()
            }
        }
    }

    private func nutrient(in details: [String: Any], keys: [String]) -> Double? {
        for key in keys {
            if let value = details[key] as? Double, value.isFinite && value >= 0 {
                return value
            }
        }
        return nil
    }

    private func nutrientRow(_ label: String, value: Double?, unit: String) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 12)
            Text(NutritionDetailDisplay.amount(value, unit: unit))
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .padding(.vertical, 10)
    }

    private func loadDetails() {
        guard !isLoading else { return }
        isLoading = true
        failedToLoad = false
        FirestoreManager().fetchFoodDetails(for: foodID) { details in
            DispatchQueue.main.async {
                foodDetails = details
                failedToLoad = details == nil
                isLoading = false
            }
        }
    }
}

struct MealDetailView_Previews: PreviewProvider {
    static var previews: some View {
        MealDetailView(meal: "Chicken and Rice", foodID: "168103")
    }
}
