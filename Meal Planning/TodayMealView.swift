//
//  TodayMealView.swift
//  Fit Pantry
//
//  Created by Heather Amistani on 3/28/25.
//

import SwiftUI

// Displays and manages meals for a selected date and type, with nutrition summaries and goal feedback
struct TodayMealView: View {
    @EnvironmentObject var todayMealManager: TodayMealManager
    @Environment(\.dismiss) var dismiss
    @StateObject private var goalsVM = GoalsViewModel()
    @State private var isDeleting = false
    @State private var deletionError: String?

    let selectedDate: Date
    let mealType: MealType
    @Binding var meals: [MealPlanner]
    var onRemove: (MealPlanner) -> Void
    var dailyGoal: DailyTargets?

    var body: some View {
        VStack {
            Text("\(mealType.rawValue) Meals")
                .font(.largeTitle)
                .bold()
                .padding()
            
            Text("Date: \(selectedDate.formatted(date: .abbreviated, time: .omitted))")

            if meals.isEmpty {
                Text("No meals added yet.")
                    .foregroundColor(.gray)
            } else {
                List {
                    ForEach(meals, id: \.historyRowID) { meal in
                        HStack {
                            Text("\(meal.name) (\(UnitConverter.displayAmount(meal.consumedAmount ?? 0, unit: meal.consumedUnit ?? "g")))")
                            Spacer()
                            Button {
                                deleteMeal(meal)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.borderless)
                            .disabled(isDeleting)
                        }
                    }
                }
                
                if !meals.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Image(systemName: "chart.bar.fill")
                                .foregroundColor(Color("BackgroundColor"))
                            Text("Meal Totals")
                                .font(.headline)
                                .foregroundColor(Color("Navy"))
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            Label("Calories: \(mealTotals.calories)", systemImage: "flame.fill")
                            Label("Protein: \(String(format: "%.1f", mealTotals.protein))g", systemImage: "bolt.fill")
                            Label("Carbs: \(String(format: "%.1f", mealTotals.carbs))g", systemImage: "leaf.fill")
                            Label("Fat: \(String(format: "%.1f", mealTotals.fat))g", systemImage: "drop.fill")
                        }
                        .font(.subheadline)
                        .foregroundColor(.primary)
                        if meals.contains(where: { $0.usesEstimatedWeight }) {
                            Text("Some older entries use estimated portion weights.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if let targets = goalsVM.dailyTargets {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Your Goals:")
                                    .font(.caption)
                                    .bold()
                                Text("• Calories: \(targets.calories) kcal")
                                Text("• Protein: \(targets.protein)g  • Carbs: \(targets.carbs)g  • Fat: \(targets.fats)g")
                            }
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.horizontal)
                        }

                        if !goalProgressMessage.isEmpty {
                            Text(goalProgressMessage)
                                .font(.footnote)
                                .foregroundColor(.orange)
                                .padding()
                                .background(Color.yellow.opacity(0.1))
                                .cornerRadius(8)
                                .padding(.horizontal, -10)
                        }
                    }
                    .padding()
                    .background(
                        LinearGradient(
                            gradient: Gradient(colors: [Color.white, Color.white.opacity(0.95)]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .cornerRadius(16)
                    .shadow(color: Color.gray.opacity(0.2), radius: 5, x: 0, y: 3)
                    .padding(.horizontal)
                }
            }
        }
        .alert("Couldn't delete food", isPresented: Binding(
            get: { deletionError != nil },
            set: { if !$0 { deletionError = nil } }
        )) {
            Button("OK", role: .cancel) { deletionError = nil }
        } message: {
            Text(deletionError ?? "")
        }
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: {
                    dismiss()
                }) {
                    HStack {
                        Image(systemName: "chevron.left")
                        Text("Back")
                    }
                    .foregroundColor(Color("BackgroundColor"))
                }
            }
        }
    }
    
    private func deleteMeal(_ meal: MealPlanner) {
        guard !isDeleting else { return }
        guard let reference = meal.logReference,
              reference.dayKey == MealLogStore.dayKey(for: selectedDate),
              reference.mealKey == mealType.rawValue.lowercased() else {
            deletionError = "Refresh this meal before deleting an entry."
            return
        }
        isDeleting = true
        MealLogStore.delete(reference) { error in
            if let error = error {
                deletionError = error.localizedDescription
            } else {
                // Update local history only after the transaction succeeded.
                meals.removeAll { $0.historyRowID == meal.historyRowID }
                onRemove(meal)
            }
            todayMealManager.restoreMeals(for: selectedDate) {
                isDeleting = false
            }
        }
    }

// Calculates total nutritional values for the current meal list
    var mealTotals: (calories: Int, protein: Double, carbs: Double, fat: Double) {
        let filteredMeals = meals
        var totalCalories = 0
        var totalProtein = 0.0
        var totalCarbs = 0.0
        var totalFat = 0.0

        for meal in filteredMeals {
            guard let grams = meal.nutritionWeight else { continue }
            let scale = grams / 100
            let calories = Double(meal.calories) * scale
            guard calories.isFinite, calories >= 0, calories <= Double(Int32.max) else { continue }

            totalCalories += Int(calories.rounded())
            totalProtein += meal.protein * scale
            totalCarbs += meal.carbs * scale
            totalFat += meal.fat * scale
        }

        return (totalCalories, totalProtein, totalCarbs, totalFat)
    }
    
// Generates a message comparing current meal totals to user goals
    var goalProgressMessage: String {
        guard let targets = goalsVM.dailyTargets else { return "" }
        var message = ""

        if mealTotals.calories < targets.calories {
            message += "You're \(targets.calories - mealTotals.calories) kcal under your goal.\n"
        } else {
            message += "You've exceeded your calorie goal by \(mealTotals.calories - targets.calories) kcal.\n"
        }

        if mealTotals.protein < Double(targets.protein) {
            message += "Try adding more protein.\n"
        }
        if mealTotals.carbs < Double(targets.carbs) {
            message += "Consider adding more carbs.\n"
        }
        if mealTotals.fat < Double(targets.fats) {
            message += "You're still under your fat goal."
        }

        return message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
}
