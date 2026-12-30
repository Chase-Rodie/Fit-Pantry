//
//  MealPlanView.swift
//  Fit Pantry
//
//  Created by Heather Amistani on 02/28/2025
//

import SwiftUI
import Firebase
import FirebaseFirestore
import FirebaseAuth
import Foundation

// Displays the user's meal plan, allows selection of foods, meal logging, and recipe generation
struct MealPlanView: View {
    @EnvironmentObject var mealManager: TodayMealManager
    @State private var selectedDate = Date()
    @State private var mealPlan: [MealPlanner] = []
    @State private var isLoading = true
    @State private var selectedCategory: MealCategory = .prepared
    @State private var selectedPantryIDs: Set<String> = []
    private var selectedMeals: [MealPlanner] {
        MealPlanner.selectedInventoryItems(from: mealPlan, ids: selectedPantryIDs, category: selectedCategory)
    }
    @State private var showQuantityInput = false
    @State private var isSavingMeal = false
    @State private var mealSaveError: String?
    @State private var selectedMealType: MealType = .breakfast
    @State private var inputQuantities: [String: String] = [:]
    @State private var portionWeights: [String: String] = [:]
    @State private var quantityErrors: [String: String] = [:]
    @State private var selectedUnits: [String: String] = [:]
    @FocusState private var focusedQuantityField: MealQuantityField?

    
    @State private var showMealGen = false

    @State private var generatedRecipe: String = ""
    @State private var isRecipeLoading = false


    var body: some View {
        NavigationView {
            VStack(alignment: .leading) {
                Text("Meal Plan")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                    .padding(.leading)
                
                // Header and date picker
                DatePicker("Select Date", selection: $selectedDate, displayedComponents: .date)
                    .datePickerStyle(.compact)
                    .padding(.horizontal)

                // Allows switching between 'prepared' and 'ingredient' meals
                Picker("Meal Category", selection: $selectedCategory) {
                    ForEach(MealCategory.allCases) { category in
                        Text(category.rawValue).tag(category)
                    }
                }
                .pickerStyle(SegmentedPickerStyle())
                .padding(.horizontal)
                .onChange(of: selectedCategory) { newValue in
                    selectedPantryIDs.removeAll()
                }

                HStack {
                    ForEach(MealType.allCases) { type in
                        NavigationLink(destination: TodayMealView(
                            selectedDate: selectedDate,
                            mealType: type,
                            meals: Binding(
                                get: { mealManager.getMeals(for: selectedDate, type: type) },
                                set: { mealManager.setMeals(for: selectedDate, type: type, meals: $0) }
                            ),
                            onRemove: { _ in
                                Task { await fetchMealsAsync() }
                            }
                        )
                            .environmentObject(mealManager)
                        ){
                            VStack {
                                Image(systemName: "fork.knife")
                                    .foregroundColor(Color("Navy"))
                                Text(type.rawValue)
                                    .foregroundColor(Color("Navy"))
                            }
                            .padding()
                            .background(Color("BackgroundColor").opacity(0.5))
                            .cornerRadius(12)
                        }
                    }
                }
                .padding()

                if isLoading {
                    VStack {
                        ProgressView()
                        Text("Loading meals...")
                            .font(.subheadline)
                            .foregroundColor(.gray)
                    }
                    .padding()
                } else {
                    let filteredMeals = mealPlan.filter { $0.category == selectedCategory && $0.quantity > 0 }
                    if filteredMeals.isEmpty {
                        Text("No \(selectedCategory.rawValue.lowercased()) meals available. Add food to your pantry to use your meal plan!")
                            .font(.headline)
                            .foregroundColor(.gray)
                            .padding()
                    } else {
                        List {
                            ForEach(filteredMeals, id: \.pantryDocID) { meal in
                                HStack {
                                    NavigationLink(destination: MealDetailView(meal: meal.name, foodID: meal.foodID)) {
                                        VStack(alignment: .leading) {
                                            Text("\(meal.name) (\(UnitConverter.displayAmount(meal.quantity, unit: meal.unit ?? "g")))")
                                                .font(.title3)
                                            
                                            if filteredMeals.filter({ $0.name == meal.name }).count > 1 {
                                                Text("Food #\(meal.foodID)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }

                                    Spacer()

                                    Button(action: {
                                        if selectedPantryIDs.contains(meal.pantryDocID) {
                                            selectedPantryIDs.remove(meal.pantryDocID)
                                        } else {
                                            selectedPantryIDs.insert(meal.pantryDocID)
                                        }
                                    }) {
                                        Image(systemName: selectedPantryIDs.contains(meal.pantryDocID) ? "checkmark.circle.fill" : "plus.circle")
                                            .font(.title2)
                                            .foregroundColor(
                                                selectedPantryIDs.contains(meal.pantryDocID) ? Color("Orange") : Color("BackgroundColor")
                                            )
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .contentShape(Rectangle())
                                }
                                .padding(.vertical, 5)
                            }
                        }
                        .listStyle(PlainListStyle())
                        .padding(.horizontal)
                    }
                }
                
                if !selectedMeals.isEmpty {
                    VStack{
                        if selectedCategory == .ingredient {
                            HStack {
                                Button("Generate Recipe") {
                                    showMealGen = true
                                }
                                .padding(6)
                                .background(Color("BackgroundColor"))
                                .foregroundColor(.white)
                                .cornerRadius(8)
                            }
                        }
                        
                        HStack {
                            Text("Add \(selectedMeals.count) to:")
                            ForEach(MealType.allCases) { type in
                                Button(type.rawValue) {
                                    selectedMealType = type
                                    inputQuantities = [:]
                                    portionWeights = [:]
                                    quantityErrors = [:]
                                    mealSaveError = nil
                                    selectedUnits = Dictionary(uniqueKeysWithValues: selectedMeals.map { ($0.pantryDocID, $0.unit ?? "g") })
                                    focusedQuantityField = nil
                                    showQuantityInput = true
                                }
                                .padding(6)
                                .background(Color("Navy"))
                                .foregroundColor(.white)
                                .cornerRadius(8)
                            }
                        }
                        .padding()
                    }
                }
                
                
                Spacer()
            }
            .onAppear {
                mealManager.restoreMeals(for: selectedDate) {
                    print("Meals restored!")
                    Task {
                        await fetchMealsAsync()
                    }
                }
            }
            .sheet(isPresented: $showQuantityInput) {
                quantitySheet
                    .presentationDetents([.large])
                    .interactiveDismissDisabled(isSavingMeal)
            }
            .sheet(isPresented: $showMealGen) {
                MealGenerationView(selectedMeals: Set(selectedMeals))
            }

        }
    }
    
    private var quantitySheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(selectedMeals, id: \.pantryDocID) { meal in
                        QuantityInputRow(
                            meal: meal,
                            amount: Binding(
                                get: { inputQuantities[meal.pantryDocID] ?? "" },
                                set: { inputQuantities[meal.pantryDocID] = $0 }
                            ),
                            selectedUnit: Binding(
                                get: { selectedUnits[meal.pantryDocID] ?? meal.unit ?? "g" },
                                set: { selectedUnits[meal.pantryDocID] = $0 }
                            ),
                            portionWeight: Binding(
                                get: { portionWeights[meal.pantryDocID] ?? "" },
                                set: { portionWeights[meal.pantryDocID] = $0 }
                            ),
                            focusedField: $focusedQuantityField,
                            error: quantityErrors[meal.pantryDocID],
                            showFoodID: selectedMeals.filter { $0.name == meal.name }.count > 1
                        )
                    }
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Log \(selectedMealType.rawValue.lowercased())")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        focusedQuantityField = nil
                        showQuantityInput = false
                    }
                    .disabled(isSavingMeal)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedQuantityField = nil }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if let mealSaveError = mealSaveError {
                        Text(mealSaveError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button(action: submitSelectedMeals) {
                        Text(isSavingMeal ? "Saving…" : (selectedMeals.count == 1 ? "Log food" : "Log \(selectedMeals.count) foods"))
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color("Navy"))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(selectedMeals.isEmpty || isSavingMeal)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.regularMaterial)
            }
        }
    }

    private func submitSelectedMeals() {
        guard !isSavingMeal else { return }
        quantityErrors = [:]
        mealSaveError = nil
        var validMeals: [(meal: MealPlanner, amount: Double, consumedUnit: String, pantryAmount: Double, grams: Double)] = []

        for meal in selectedMeals {
            guard let eaten = UnitConverter.quantity(from: inputQuantities[meal.pantryDocID] ?? "") else {
                quantityErrors[meal.pantryDocID] = "Enter an amount greater than zero."
                continue
            }
            let pantryUnit = meal.unit ?? "g"
            let unit = selectedUnits[meal.pantryDocID] ?? pantryUnit

            guard let pantryAmount = UnitConverter.convert(amount: eaten, from: unit, to: pantryUnit) else {
                quantityErrors[meal.pantryDocID] = "Use a unit compatible with your pantry item."
                continue
            }
            guard pantryAmount <= meal.quantity + 0.000000001 else {
                quantityErrors[meal.pantryDocID] = "You only have \(UnitConverter.displayAmount(meal.quantity, unit: pantryUnit))."
                continue
            }
            guard let grams = UnitConverter.consumedGrams(
                amount: eaten, unit: unit,
                portionGrams: UnitConverter.quantity(from: portionWeights[meal.pantryDocID] ?? "")
            ) else {
                quantityErrors[meal.pantryDocID] = "Enter the total weight eaten in grams."
                continue
            }
            validMeals.append((meal, eaten, unit, min(pantryAmount, meal.quantity), grams))
        }
        guard !validMeals.isEmpty, validMeals.count == selectedMeals.count else { return }

        let date = selectedDate
        let type = selectedMealType
        let dayKey = MealLogStore.dayKey(for: date)
        let mealKey = type.rawValue.lowercased()
        let planned = validMeals.map { value -> MealPlanner in
            var meal = value.meal
            meal.consumedAmount = value.amount
            meal.consumedUnit = value.consumedUnit
            meal.consumedGrams = value.grams
            meal.actualConsumedPantryAmount = value.pantryAmount
            meal.quantity -= value.pantryAmount
            meal.logReference = MealLogEntryReference.new(dayKey: dayKey, mealKey: mealKey)
            return meal
        }

        focusedQuantityField = nil
        isSavingMeal = true
        MealLogStore.savePlannedMeals(planned, dayKey: dayKey, mealKey: mealKey) { error in
            isSavingMeal = false
            if let error = error {
                mealSaveError = error.localizedDescription
                return
            }
            for meal in planned {
                mealManager.appendMeal(for: date, type: type, meal: meal)
                if let index = mealPlan.firstIndex(where: { $0.pantryDocID == meal.pantryDocID }) {
                    mealPlan[index].quantity = meal.quantity
                }
            }
            selectedPantryIDs.removeAll()
            inputQuantities.removeAll()
            portionWeights.removeAll()
            showQuantityInput = false
            Task { await fetchMealsAsync() }
        }
    }

// Fetches pantry items from Firestore and filters them based on user preferences
    func fetchMealsAsync() async {
        await withCheckedContinuation { continuation in
            guard let userID = Auth.auth().currentUser?.uid else {
                print("User not authenticated")
                isLoading = false
                continuation.resume()
                return
            }
            let db = Firestore.firestore()
                .collection("users")
                .document(userID)
                .collection("pantry")

            db.getDocuments { snapshot, error in
                if let error = error {
                    print("Failed to fetch pantry items: \(error.localizedDescription)")
                    isLoading = false
                    continuation.resume()
                    return
                }

                guard let snapshot = snapshot else {
                    print("No pantry data found")
                    isLoading = false
                    continuation.resume()
                    return
                }

                let group = DispatchGroup()
                var fetchedMeals: [MealPlanner] = []

                for doc in snapshot.documents {
                    let data = doc.data()
                    guard let foodID = data["id"] as? Int,
                          let name = data["name"] as? String,
                          let quantity = data["quantity"] as? Double,
                          quantity > 0 else {
                        continue
                    }
                    
                    let unit = data["unit"] as? String ?? "g"

                    group.enter()
                    Firestore.firestore().collection("Food").document(doc.documentID).getDocument { foodSnapshot, error in
                        defer { group.leave() }

                        var mealCategory: MealCategory = .prepared  // Default to .prepared

                        if let foodData = foodSnapshot?.data(),
                           let categoryString = foodData["category"] as? String,
                           let parsedCategory = MealCategory(rawValue: categoryString) {
                            mealCategory = parsedCategory
                        } else {
                            print("Could not find category for foodID \(foodID), defaulting to .prepared")
                        }
                        
                        let foodData = foodSnapshot?.data() ?? [:]
                        let rawCalories = foodData["Calories"] as? Double ?? foodData["calories"] as? Double ?? 0
                        let calories = rawCalories.isFinite && rawCalories >= 0 && rawCalories <= Double(Int32.max)
                            ? Int(rawCalories.rounded()) : 0
                        let protein = foodData["Protein (g)"] as? Double ?? foodData["protein"] as? Double ?? 0
                        let carbs = foodData["Carbohydrate (g)"] as? Double ?? foodData["carbohydrates"] as? Double ?? 0
                        let fat = foodData["Fat (g)"] as? Double ?? foodData["fat"] as? Double ?? 0
                        let dietaryTags = foodSnapshot?.data()?["tags"] as? [String] ?? []

                        let meal = MealPlanner(
                            pantryDocID: doc.documentID,
                            name: name,
                            foodID: String(foodID),
                            imageURL: nil,
                            category: mealCategory,
                            quantity: quantity,
                            dietaryTags: dietaryTags,
                            calories: calories,
                            protein: protein,
                            carbs: carbs,
                            fat: fat,
                            unit: unit
                        )
                        fetchedMeals.append(meal)
                    }
                }
                group.notify(queue: .main) {
                    self.mealPlan = fetchedMeals.sorted {
                        let comparison = $0.name.localizedCaseInsensitiveCompare($1.name)
                        return comparison == .orderedSame
                            ? $0.pantryDocID < $1.pantryDocID
                            : comparison == .orderedAscending
                    }
                    selectedPantryIDs.formIntersection(Set(mealPlan.map(\.pantryDocID)))
                    isLoading = false
                    continuation.resume()
                }
            }
        }
    }
    

}

// View for showing AI-generated recipe based on selected ingredients
struct MealGenerationView: View {
    var selectedMeals: Set<MealPlanner>
    @Environment(\.dismiss) var dismiss
    @State private var recipe: String?
    @State private var generationError: String?
    @State private var saveError: String?
    @State private var isGenerating = false
    @State private var isSaving = false
    @State private var didStart = false
    @State private var showSaveConfirmation = false
    @State private var recipeSaved = false
    @State private var retryUntil: Date?
    @State private var recentRecipeSuggestions: [String] = []

    private var pantryIngredients: [PantryRecipeIngredient] {
        selectedMeals.sorted {
            $0.name == $1.name ? $0.pantryDocID < $1.pantryDocID : $0.name < $1.name
        }.map {
            PantryRecipeIngredient(
                name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines),
                quantity: $0.quantity,
                unit: ($0.unit ?? "g").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
    }

    private func remainingCooldown(at date: Date) -> Int {
        guard let retryUntil else { return 0 }
        return max(0, Int(ceil(retryUntil.timeIntervalSince(date))))
    }

    private var ingredients: [String] {
        var seen = Set<String>()
        return selectedMeals.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .sorted()
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private var canSave: Bool {
        guard let recipe else { return false }
        return !recipe.hasPrefix("Mock connectivity check") &&
            !isGenerating && !isSaving && !recipeSaved
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Available ingredients")
                        .font(.headline)
                    ForEach(Array(pantryIngredients.enumerated()), id: \.offset) { _, ingredient in
                        HStack {
                            Text(ingredient.name)
                            Spacer(minLength: 8)
                            Text("\(UnitConverter.displayAmount(ingredient.quantity, unit: ingredient.unit))")
                                .foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                    Text("Only selected ingredient names, amounts, units and recent generated suggestions are sent to the recipe service.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Divider()
                    if isGenerating {
                        ProgressView("Generating your recipe...")
                    }
                    if let generationError {
                        Text(generationError)
                            .foregroundStyle(.red)
                        if recipe != nil {
                            Text("Showing your last successful recipe.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let recipe {
                        Text(recipe)
                        if !recipe.hasPrefix("Mock connectivity check") {
                            Text("AI-generated recipe")
                                .font(.headline)
                            Text("Check available amounts, any additional required ingredients, allergies, and safe cooking temperatures before preparing this recipe.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let saveError {
                        Text(saveError)
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 16) {
                    Button {
                        Task { await saveRecipe() }
                    } label: {
                        Text(isSaving ? "Saving..." : recipeSaved ? "Saved" : "Save Recipe")
                            .font(.headline)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color.navy)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                            .opacity(canSave ? 1 : 0.5)
                    }
                    .disabled(!canSave)

                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = remainingCooldown(at: context.date)
                        let disabled = isGenerating || isSaving || remaining > 0
                        Button {
                            Task { await generate() }
                        } label: {
                            Text(isGenerating ? "Generating..." : remaining > 0 ? "Retry in \(remaining)s" : recipe == nil ? "Try Again" : "Try Another")
                                .font(.headline)
                                .padding()
                                .frame(maxWidth: .infinity)
                                .background(Color("BackgroundColor"))
                                .foregroundColor(.white)
                                .cornerRadius(10)
                                .opacity(disabled ? 0.5 : 1)
                        }
                        .disabled(disabled)
                    }
                }
                .padding()
                .background(.regularMaterial)
            }
            .navigationTitle("Generated Recipe")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Back") { dismiss() }
                }
            }
            .alert("Recipe Saved!", isPresented: $showSaveConfirmation) {
                Button("OK", role: .cancel) {}
            }
            .task {
                guard !didStart else { return }
                didStart = true
                await generate()
            }
        }
    }

    @MainActor
    private func generate() async {
        guard !isGenerating && !isSaving && remainingCooldown(at: Date()) == 0 else { return }
        isGenerating = true
        generationError = nil
        saveError = nil
        retryUntil = nil
        defer { isGenerating = false }
        do {
            let result = try await MealGenAPI().generateRecipe(
                pantryIngredients: pantryIngredients,
                previousRecipes: recentRecipeSuggestions
            )
            guard !Task.isCancelled else { return }
            recipe = result
            recipeSaved = false
            if !result.hasPrefix("Mock connectivity check") {
                recentRecipeSuggestions.append(String(result.prefix(1200)))
                recentRecipeSuggestions = Array(recentRecipeSuggestions.suffix(3))
            }
        } catch {
            guard !Task.isCancelled else { return }
            generationError = error.localizedDescription
            if let serviceError = error as? MealGenAPIError,
               let delay = serviceError.retryAfterSeconds, delay > 0 && delay <= 86400 {
                retryUntil = Date().addingTimeInterval(TimeInterval(delay))
            }
        }
    }

    @MainActor
    private func saveRecipe() async {
        guard canSave, let recipe else { return }
        guard let userID = Auth.auth().currentUser?.uid else {
            saveError = "Sign in before saving a recipe."
            return
        }

        isSaving = true
        saveError = nil
        defer { isSaving = false }
        let lines = recipe.components(separatedBy: .newlines)
        let title = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Untitled Recipe"
        let cleanedRecipeText = lines.dropFirst().joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let recipeData: [String: Any] = [
            "title": title,
            "recipeText": cleanedRecipeText,
            "ingredients": ingredients,
            "timestamp": Timestamp(date: Date())
        ]

        do {
            try await Firestore.firestore().collection("users")
                .document(userID)
                .collection("SavedRecipes")
                .document()
                .setData(recipeData)
            recipeSaved = true
            showSaveConfirmation = true
        } catch {
            saveError = "Could not save the recipe. Please try again."
        }
    }
}

enum MealQuantityField: Hashable {
    case amount(String)
    case portionWeight(String)
}

struct QuantityInputRow: View {
    let meal: MealPlanner
    @Binding var amount: String
    @Binding var selectedUnit: String
    @Binding var portionWeight: String
    @FocusState.Binding var focusedField: MealQuantityField?
    let error: String?
    let showFoodID: Bool

    var units: [String] { UnitConverter.compatibleUnits(with: meal.unit ?? "g") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(meal.name)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Available: \(UnitConverter.displayAmount(meal.quantity, unit: meal.unit ?? "g"))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if showFoodID {
                    Text("Food #\(meal.foodID)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Amount eaten")
                    .font(.subheadline)
                HStack(spacing: 12) {
                    TextField("Quantity", text: $amount)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .amount(meal.pantryDocID))

                    if units.count == 1 {
                        Text(units[0])
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    } else {
                        Picker("Unit", selection: $selectedUnit) {
                            ForEach(units, id: \.self) { unit in
                                Text(unit).tag(unit)
                            }
                        }
                        .pickerStyle(.menu)
                        .fixedSize(horizontal: true, vertical: false)
                        .onChange(of: selectedUnit) { _, _ in
                            amount = ""
                            portionWeight = ""
                        }
                    }
                }
            }

            if !UnitConverter.isWeight(selectedUnit) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Total weight eaten")
                        .font(.subheadline)
                    HStack {
                        TextField("Weight", text: $portionWeight)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .portionWeight(meal.pantryDocID))
                        Text("g")
                            .foregroundStyle(.secondary)
                    }
                    Text("Enter the total grams from a scale or package label.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let error = error {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }
}

// Parses string input like "0.5" into a Double value
func parseFraction(from string: String) -> Double? {
    let trimmed = string.trimmingCharacters(in: .whitespaces)
    
    if let value = Double(trimmed) {
        return value
    }
    
    if trimmed.contains("/") {
        let parts = trimmed.split(separator: "/")
        if parts.count == 2,
           let numerator = Double(parts[0]),
           let denominator = Double(parts[1]),
           denominator != 0 {
            return numerator / denominator
        }
    }
    
    return nil
}



struct MealPlanView_Previews: PreviewProvider {
    static var previews: some View {
        MealPlanView().environmentObject(TodayMealManager())
    }
}
