//
//  FoodJournalAddItemView.swift
//  Fit Pantry
//
//  Modified version of AddFoodView for FoodJournalView

import SwiftUI
import FirebaseAuth
import FirebaseFirestore

struct FoodJournalAddItemView: View {
    let mealName: String
    let selectedDate: Date
    @ObservedObject var viewModel: FoodJournalViewModel
    
    // Search bar text
    @State private var searchText: String = ""
    // Track selected item
    @State private var selectedItem: Food? = nil
    // Temp variable - is later converted to numerical value
    @State private var amountStr: String = ""
    // The amount the of the food the user ate
    @State private var portionGramsStr = ""
    // Error message for invalid queries
    @State private var errorMessage: String? = nil
    
    // Variables to control popups
    @State private var showSheet = false
    @State private var isSaving = false
    
    @State private var selectedUnit: String = "g"

    
    // Search Mangager Object to handle queries
    @StateObject private var searchManager = SearchManager()
    
    // let now = Date()
    
    var body: some View {
            VStack{
                HStack {
                    // Display search field
                    TextField("Search", text: $searchText)
                        .padding()
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                    
                    // The manager debounces typing and cancels stale results.
                        .onChange(of: searchText) { _, newValue in
                            searchManager.fetchItems(searchQuery: newValue)
                        }
                    if !searchText.isEmpty {
                        Button(action: {
                            searchText = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.gray)
                        }
                        .padding(.trailing, 8)
                    }
                }
                if searchManager.isSearching {
                    ProgressView("Searching foods…")
                        .padding(.vertical, 8)
                } else if let error = searchManager.searchError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button("Retry") {
                        searchManager.fetchItems(searchQuery: searchText)
                    }
                } else if searchText.trimmingCharacters(in: .whitespacesAndNewlines).count == 1 {
                    Text("Enter at least 2 characters")
                        .foregroundStyle(.secondary)
                } else if searchText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 && searchManager.items.isEmpty {
                    Text("No matching foods")
                        .foregroundStyle(.secondary)
                }
                // Display search results
                List {
                    ForEach(searchManager.items, id: \.id) { item in
                    
                        // Show search results as buttons
                        Button(action: {
                        
                            // Preform the function when item is pressed
                            selectFood(item)
                        }) {
                        
                            // Display search results
                            HStack {
                                Text(item.name)
                                    .foregroundColor(.black)
                            }
                            .padding()
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.blue))
                        }
                    }
                    if searchManager.hasMoreResults {
                        Button {
                            searchManager.showMoreResults()
                        } label: {
                            VStack(spacing: 4) {
                                Text("Show more results")
                                    .fontWeight(.semibold)
                                Text("Showing \(searchManager.items.count) of \(searchManager.totalResultCount)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
            .padding()
            .foregroundColor(.black)
            
            // Sheet to prompt user for the amount of food they have
            // when item is selected
            .sheet(isPresented: $showSheet) {
                VStack {
                    Text(selectedItem?.name ?? "Amount eaten")
                            .font(.headline)
                            .padding(.bottom)

                        HStack {
                            // Quantity Input
                            TextField("Quantity", text: $amountStr)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .keyboardType(.decimalPad)
                                .frame(maxWidth: .infinity)

                            // Unit Picker
                            FoodUnitPicker(selection: $selectedUnit)
                                .onChange(of: selectedUnit) { _, newUnit in
                                    amountStr = UnitConverter.countUnits.contains(newUnit) ? "1" : ""
                                    portionGramsStr = ""
                                    errorMessage = nil
                                }
                        }
                        .padding(.horizontal)

                    if !UnitConverter.isWeight(selectedUnit) {
                        TextField("Total weight eaten (g)", text: $portionGramsStr)
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .padding(.horizontal)
                        Text("Use the total weight from a scale or the package label. Portion weights vary by food.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)
                    }

                    if let errorMessage = errorMessage {
                        Text(errorMessage)
                            .foregroundColor(.red)
                            .padding()
                    }
                    
                    // Show buttons at bottom
                    HStack {
                        // Submit Button
                        Button(isSaving ? "Saving…" : "Log food") {
                            submitAmount()
                        }
                        .disabled(isSaving)
                        .padding()
                        .foregroundColor(.blue)
                        
                        Spacer()
                        
                        //Cancel Button
                        Button("Cancel") {
                            
                            // Get rid of popup without commiting changes
                            showSheet = false
                        }
                        .disabled(isSaving)
                        .padding()
                    }
                    .padding()
                }
                .padding()
                .foregroundColor(.black)
                .interactiveDismissDisabled(isSaving)
            } // End .sheet popup entry
            
        }

    private func selectFood(_ item: Food) {
        selectedItem = item
        selectedUnit = UnitConverter.suggestedUnit(for: item.name)
        amountStr = UnitConverter.countUnits.contains(selectedUnit) ? "1" : ""
        portionGramsStr = ""
        errorMessage = nil
        showSheet = true
    }

    private func submitAmount() {
        guard !isSaving, let item = selectedItem else { return }
        guard let amount = UnitConverter.quantity(from: amountStr) else {
            errorMessage = "Enter a quantity greater than zero."
            return
        }
        guard let grams = UnitConverter.consumedGrams(
            amount: amount, unit: selectedUnit,
            portionGrams: UnitConverter.quantity(from: portionGramsStr)
        ) else {
            errorMessage = "Enter the total weight eaten in grams."
            return
        }
        addFood(item: item, value: amount, grams: grams, mealName: mealName)
    }

    // Add Food to the food Log and have it displayed in the Journal
    private func addFood(item: Food, value: Double, grams: Double, mealName: String) {
        guard let userID = Auth.auth().currentUser?.uid else {
            self.errorMessage = "User not authenticated"
            return
        }

        // Format current date for document ID
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let formattedDate = dateFormatter.string(from: selectedDate)

        // Reference to the meal document
        let docRef = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("mealLogs")
            .document(formattedDate)

        // Create the new food entry
        let newEntry: [String: Any] = [
            "foodID": String(item.food_id),
            "amount": value,
            "name": item.name,
            "consumed_unit": selectedUnit,
            "consumed_grams": grams,
            "foodDocID": item.id,
            "calories": item.calories,
            "protein": item.protein,
            "carbs": item.carbohydrates,
            "fat": item.fat
        ]

        isSaving = true
        errorMessage = nil
        docRef.getDocument { snapshot, error in
            if let error = error {
                DispatchQueue.main.async {
                    isSaving = false
                    errorMessage = "Couldn't read the meal log: \(error.localizedDescription)"
                }
                return
            }
            var mealArray = [[String: Any]]()

            if let snapshot = snapshot, snapshot.exists {
                // If the document exists, read current meal array if it exists
                if let data = snapshot.data(), let existingArray = data[mealName] as? [[String: Any]] {
                    mealArray = existingArray
                }
            }

            // Append the new entry
            mealArray.append(newEntry)

            // Use setData with merge to create or update the mealName field
            docRef.setData([mealName: mealArray], merge: true) { error in
                DispatchQueue.main.async {
                    isSaving = false
                    if let error = error {
                        errorMessage = "Couldn't log food: \(error.localizedDescription)"
                    } else {
                        showSheet = false
                        viewModel.fetchFoodEntries(mealName: mealName, for: selectedDate)
                    }
                }
            }
        }
    }
}
    


//#Preview {
//    FoodJournalAddItemView(mealName: "breakfast")
//}
