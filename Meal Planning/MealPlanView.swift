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
                            onRemove: { removedMeal in
                                let restoredAmountInPantryUnits = removedMeal.actualConsumedPantryAmount ?? 0.0

                                print("Restoring \(restoredAmountInPantryUnits) \(removedMeal.unit ?? "g") for \(removedMeal.name) (saved consumed pantry amount)")

                                if !removedMeal.pantryDocID.isEmpty {
                                    updatePantryQuantity(docID: removedMeal.pantryDocID,
                                                         amount: restoredAmountInPantryUnits,
                                                         unit: removedMeal.unit ?? "g")
                                } else {
                                    print("⚠️ pantryDocID is empty for meal: \(removedMeal.name)")
                                }

                                removeMealFromFirestore(removedMeal, for: selectedDate, type: type)

                                Task {
                                    await fetchMealsAsync()
                                }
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
                                            Text("\(meal.name) (\(UnitConverter.displayQuantity(meal.quantity)) \(meal.unit ?? "g"))")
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
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedQuantityField = nil }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: submitSelectedMeals) {
                    Text(selectedMeals.count == 1 ? "Log food" : "Log \(selectedMeals.count) foods")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color("Navy"))
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(selectedMeals.isEmpty)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.regularMaterial)
            }
        }
    }

    private func submitSelectedMeals() {
        quantityErrors = [:]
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
                quantityErrors[meal.pantryDocID] = "You only have \(UnitConverter.displayQuantity(meal.quantity)) \(pantryUnit)."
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

        for value in validMeals {
            let meal = value.meal
            updatePantryQuantity(docID: meal.pantryDocID, amount: -value.pantryAmount,
                                 unit: meal.unit ?? "g")

            var updatedMeal = meal
            updatedMeal.consumedAmount = value.amount
            updatedMeal.consumedUnit = value.consumedUnit
            updatedMeal.consumedGrams = value.grams
            updatedMeal.actualConsumedPantryAmount = value.pantryAmount
            updatedMeal.quantity -= value.pantryAmount
            mealManager.appendMeal(for: selectedDate, type: selectedMealType, meal: updatedMeal)
            logMeal(for: updatedMeal, amount: value.amount, type: selectedMealType)

            if let index = mealPlan.firstIndex(where: { $0.pantryDocID == meal.pantryDocID }) {
                mealPlan[index].quantity -= value.pantryAmount
            }
        }

        selectedPantryIDs.removeAll()
        inputQuantities.removeAll()
        portionWeights.removeAll()
        focusedQuantityField = nil
        showQuantityInput = false
    }

// Updates the pantry quantity in Firestore based on user input
    func updatePantryQuantity(docID: String, amount: Double, unit: String) {
        guard let userID = Auth.auth().currentUser?.uid else {
            print("User not authenticated")
            return
        }

        let db = Firestore.firestore()
        let pantryDoc = db.collection("users")
            .document(userID)
            .collection("pantry")
            .document(docID)

        pantryDoc.getDocument { documentSnapshot, error in
            if let error = error {
                print("Error fetching pantry document: \(error.localizedDescription)")
                return
            }

            guard let data = documentSnapshot?.data(),
                  let currentQuantity = data["quantity"] as? Double else {
                print("Pantry document missing or missing quantity field")
                return
            }

            let currentUnit = data["unit"] as? String ?? "g"
            guard let converted = UnitConverter.convert(amount: abs(amount), from: unit, to: currentUnit) else {
                print("Pantry unit changed; cannot safely adjust quantity without a new measurement.")
                return
            }
            let signedAmount = amount < 0 ? -converted : converted
            let newQuantity = currentQuantity + signedAmount
            guard newQuantity.isFinite, newQuantity >= -0.000000001 else {
                print("Pantry quantity changed; insufficient quantity.")
                return
            }

            pantryDoc.updateData(["quantity": max(0, newQuantity)]) { error in
                if let error = error {
                    print("Error updating quantity: \(error.localizedDescription)")
                } else {
                    print("✅ Pantry \(docID) quantity updated: \(currentQuantity) + \(amount) = \(newQuantity)")
                }
            }
        }
    }
    
// Logs a meal to Firestore under the selected date and meal type
    func logMeal(for meal: MealPlanner, amount: Double, type: MealType) {
        guard let userID = Auth.auth().currentUser?.uid else {
            print("User not authenticated")
            return
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let today = dateFormatter.string(from: selectedDate)

        let logRef = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("mealLogs")
            .document(today)

        guard let grams = meal.consumedGrams else { return }
        let mealData: [String: Any] = [
            "name": meal.name,
            "foodID": meal.foodID,
            "amount": amount,
            "consumed_unit": meal.consumedUnit ?? "g",
            "consumed_grams": grams,
            "pantry_unit": meal.unit ?? "g",
            "foodDocID": meal.pantryDocID,
            "calories": meal.calories,
            "protein": meal.protein,
            "carbs": meal.carbs,
            "fat": meal.fat,
            "pantryDocID": meal.pantryDocID,
            "actual_consumed_pantry_amount": meal.actualConsumedPantryAmount ?? 0.0
        ]

        logRef.setData([type.rawValue.lowercased(): FieldValue.arrayUnion([mealData])], merge: true)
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
    
// Removes a meal from Firestore log for a specific date and type
    func removeMealFromFirestore(_ meal: MealPlanner, for date: Date, type: MealType) {
        guard let userID = Auth.auth().currentUser?.uid else {
            print("User not authenticated")
            return
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateString = formatter.string(from: date)

        let logRef = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("mealLogs")
            .document(dateString)
        logRef.getDocument { snapshot, error in
            guard let data = snapshot?.data(),
                  var array = data[type.rawValue.lowercased()] as? [[String: Any]] else {
                print("Could not get array to update or data is missing")
                return
            }

            array.removeAll {
                ($0["foodID"] as? String == meal.foodID) &&
                ($0["name"] as? String == meal.name)
            }

            logRef.updateData([
                type.rawValue.lowercased(): array
            ]) { error in
                if let error = error {
                    print("Error updating Firestore: \(error.localizedDescription)")
                } else {
                    print("Removed from Firestore successfully")
                }
            }
        }
    }

}

// View for showing AI-generated recipe based on selected ingredients
struct MealGenerationView: View {
    var selectedMeals: Set<MealPlanner>
    @Environment(\.dismiss) var dismiss
    @State private var foodAliases: [FoodAlias] = []
    @State private var recipe: String = "Generating your recipe..."
    
    @State private var showSaveConfirmation = false

    var body: some View {
        NavigationView {
                ZStack {
                    // Background scrollable content
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            
                            // Recipe currently displayed as plain text from AI
                            Text(recipe)
 
                            Text("⚠️ Disclaimer ⚠️")
                                .font(.headline)
                                .padding(.top)
                            Text("These recipes are generated using AI and are for informational purposes only. Please use your best judgment when preparing and consuming meals. Always ensure ingredients are safe to eat, properly cooked, and that any allergies or dietary restrictions are considered. FitPantry is not responsible for any adverse effects resulting from the use of AI-generated content.")
                            // Makes space above the fixed button
                            Spacer(minLength: 80)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }

                    // Fixed bottom buttons with solid background
                    VStack(spacing: 0) {
                        Spacer()

                        ZStack {
                            // Background layer (solid white)
                            Rectangle()
                                .fill(Color.white)
                                .frame(height: 80)
                                .shadow(radius: 5)

                            // Button row
                            HStack(spacing: 16) {
                                Button(action: {
                                    saveRecipe()
                                }) {
                                    Text("Save Recipe")
                                        .font(.headline)
                                        .padding()
                                        .frame(maxWidth: .infinity)
                                        .background(Color.navy)
                                        .foregroundColor(.white)
                                        .cornerRadius(10)
                                }
                                .alert(isPresented: $showSaveConfirmation) {
                                    Alert(
                                        title: Text("Recipe Saved!"),
                                        dismissButton: .default(Text("OK"))
                                    )
                                }


                                Button(action: {
                                    generate()
                                }) {
                                    Text("Regenerate")
                                        .font(.headline)
                                        .padding()
                                        .frame(maxWidth: .infinity)
                                        .background(Color("BackgroundColor"))
                                        .foregroundColor(.white)
                                        .cornerRadius(10)
                                }
                            }
                            .padding(.horizontal)
                        }
                    }

                }
            
            .navigationTitle("Generated Recipe")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Back") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                fetchAliasesAndGenerate()
            }
        }
    }
    
    // Used with Legacy AI and is no longer implemented
    func fetchAliasesAndGenerate() {
        let db = Firestore.firestore()
        let foodIDs = selectedMeals.map { $0.foodID }
        var fetchedAliases: [FoodAlias] = []
        let group = DispatchGroup()

        for id in foodIDs {
            group.enter()
            db.collection("Food").document(id).getDocument { docSnapshot, error in
                defer { group.leave() }

                if let doc = docSnapshot, let data = doc.data() {
                    let alias = data["alias"] as? String ?? "Unknown Alias"
                    let name = data["name"] as? String ?? "Unknown Name"
                    let food = FoodAlias(id: id, alias: alias, name: name)
                    if !(alias == "prepared_na") {
                        fetchedAliases.append(food)
                    }
                } else {
                    let food = FoodAlias(id: id, alias: "Unknown Alias", name: "Unknown Name")
                    fetchedAliases.append(food)
                }
            }
        }

        group.notify(queue: .main) {
            self.foodAliases = fetchedAliases
            generate()
        }
    }
    
    // Makes API call to generate recipe
    func generate() {
        //let ingredients = foodAliases.map { $0.alias }
        let ingredients = foodAliases
            .map { $0.name }
            .filter { !$0.isEmpty }
        
        recipe = "Generating your recipe..."
        
        Task { @MainActor in
            do {
                recipe = try await MealGenAPI()
                    .generateRecipe(ingredients: ingredients)
            } catch {
                recipe = error.localizedDescription
            }
        }
    }
    
    // Save's recipe to users saved recipes in Firestore
    func saveRecipe() {
        guard let userID = Auth.auth().currentUser?.uid else {
            print("User not authenticated")
            return
        }
        
        let db = Firestore.firestore()
        let docRef = db.collection("users")
            .document(userID)
            .collection("SavedRecipes")
            .document()
        
        // Get title from recipe
        let title = recipe.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Untitled Recipe"
        
        // Remove the title line and trim whitespace/newlines
        let lines = recipe.components(separatedBy: .newlines)
        let cleanedRecipeText = lines
            .dropFirst() // drops the first line regardless
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let recipeData: [String: Any] = [
            "title": title,
            "recipeText": cleanedRecipeText,
            "ingredients": foodAliases.map { $0.name },
            "timestamp": Timestamp(date: Date())
        ]

        docRef.setData(recipeData) { error in
            if let error = error {
                print("Error saving recipe: \(error.localizedDescription)")
            } else {
                print("Recipe saved successfully!")
                showSaveConfirmation = true
            }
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
                Text("Available: \(UnitConverter.displayQuantity(meal.quantity)) \(meal.unit ?? "g")")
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
