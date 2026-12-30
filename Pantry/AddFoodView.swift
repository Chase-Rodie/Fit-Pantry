//
//  AddFoodView.swift
//  Fit Pantry
//
//  Created by Zach Greenhill on 11/29/24.
//

import Foundation
import SwiftUI

// Move these dependencies to another file
import FirebaseAuth
import FirebaseFirestore

struct AddFoodView: View {
    // Search bar text
    @State private var searchText: String = ""
    // Track selected item
    @State private var selectedItem: Food? = nil
    // Temp variable - is later converted to numerical value
    @State private var amountStr: String = ""
    // The amount the of the food the user has on hand
    // Error message for invalid queries
    @State private var errorMessage: String? = nil
    
    // Variables to control popups
    @State private var showSheet = false
    @State private var isSaving = false
    @State private var selectedUnit: String = "g"
    
    // Search Mangager Object to handle queries
    @StateObject private var searchManager = SearchManager()
    // Search view, contians:
    // - Search bar
    // - Results from search
    // - Popup to prompt user when entering food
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
        
        // Sheet to prompt user for the amount of food they have
        // when item is selected
        .sheet(isPresented: $showSheet) {
            VStack {
                // Text to display
                Text(selectedItem?.name ?? "Amount on hand")
                    .font(.headline)
                    .padding()
                
//                TextField("Quantity", text: $amountStr)
//                    .textFieldStyle(RoundedBorderTextFieldStyle())
//                    // Displays keypad
//                    .keyboardType(.decimalPad)
//                    .padding()
                
                HStack {
                    TextField("Quantity", text: $amountStr)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .keyboardType(.decimalPad)

                    FoodUnitPicker(selection: $selectedUnit, foodName: selectedItem?.name ?? "")
                        .onChange(of: selectedUnit) { _, newUnit in
                            amountStr = UnitConverter.countUnits.contains(newUnit) ? "1" : ""
                            errorMessage = nil
                        }
                }
                .padding()
                
                if let errorMessage = errorMessage {
                    Text(errorMessage)
                        .foregroundColor(.red)
                        .padding()
                }
                
                // Show buttons at bottom
                HStack {
                    // Submit Button
                    Button(isSaving ? "Saving…" : "Add to pantry") {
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
            .interactiveDismissDisabled(isSaving)
        } // End .sheet popup entry
        
        /*.toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink { SettingsView(showSignInView: $showSignInView)
                } label: {
                    Image(systemName: "gear")
                        .font(.headline)
                }
            }
        }*/
    }
    
    // Function for what happens when a food is selected
    private func selectFood(_ item: Food) {
        // Debug message
        //print("Item tapped: \(item.id)")
        
        // Get Food that was selected
        selectedItem = item
        
        // Reset Values
        selectedUnit = UnitConverter.suggestedUnit(for: item.name)
        amountStr = UnitConverter.countUnits.contains(selectedUnit) ? "1" : ""
        errorMessage = nil
        
        // Display popup menu
        showSheet = true
    }
    
    private func submitAmount() {
        guard !isSaving, let item = selectedItem else { return }
        guard let quantity = UnitConverter.quantity(from: amountStr),
              UnitConverter.isSupported(selectedUnit) else {
            errorMessage = "Enter a quantity greater than zero."
            return
        }

        let pantryItem = PantryItem(
            id: item.id,
            food_id: Int(item.food_id),
            name: item.name,
            quantity: quantity,
            unit: selectedUnit
        )

        isSaving = true
        errorMessage = nil
        PantryManager.shared.saveFoodToFirestore(pantryItem: pantryItem, foodData: item) { error in
            DispatchQueue.main.async {
                isSaving = false
                if let error = error {
                    errorMessage = "Couldn't save food: \(error.localizedDescription)"
                } else {
                    showSheet = false
                }
            }
        }
    }
}

// Shared grouped picker used for inventory and consumption forms.
// Legacy units remain selectable when editing an older item.
struct FoodUnitPicker: View {
    @Binding var selection: String
    var foodName: String = ""

    var body: some View {
        Picker("Unit", selection: $selection) {
            Section("Weight") {
                ForEach(UnitConverter.weightUnits, id: \.self) { Text($0).tag($0) }
            }
            Section("Count") {
                ForEach(UnitConverter.countOptions(for: foodName, including: selection), id: \.self) { Text($0).tag($0) }
            }
            Section("Volume") {
                ForEach(UnitConverter.volumeUnits, id: \.self) { Text($0).tag($0) }
            }
            if !(UnitConverter.weightUnits + UnitConverter.countUnits + UnitConverter.volumeUnits).contains(selection) {
                Text(selection).tag(selection)
            }
        }
        .pickerStyle(.menu)
        .frame(minWidth: 100)
    }
}

#Preview {
    AddFoodView()
}

