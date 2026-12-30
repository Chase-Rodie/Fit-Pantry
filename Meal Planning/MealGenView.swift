//
//  MealGenView.swift
//  Fit Pantry
//
//  Created by Zachary Greenhill on 3/2/25.
//

import SwiftUI

struct RecipeGeneratorView: View {
    @State private var ingredients: String = ""
    @State private var recipe: String = "Your recipe will appear here..."
    @State private var isLoading = false
    
    private let mealGenAPI = MealGenAPI()
    
    var body: some View {
        VStack(spacing: 20) {
            Text("AI Recipe Generator")
                .font(.largeTitle)
                .bold()
            
            TextField("Enter ingredients (comma-separated)", text: $ingredients)
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .padding()
            
            Text("Only the ingredients you enter are sent to the recipe service.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button(action: fetchRecipe) {
                Text(isLoading ? "Generating..." : "Generate Recipe")
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(isLoading ? Color.gray : Color.green)
                    .foregroundColor(.white)
                    .cornerRadius(10)
            }
            .disabled(isLoading || ingredients.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding()
            
            ScrollView {
                Text(recipe)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .border(Color.gray, width: 1)
            .padding()
        }
        .padding()
    }
    
    private func fetchRecipe() {
        let ingredientList = ingredients
            .split(separator: ",")
            .map {
                $0.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
            }
            .filter { !$0.isEmpty }
        
        guard !ingredientList.isEmpty else {
            recipe = "Please enter at least one ingredient."
            return
        }
        
        isLoading = true
        
        Task   {
            do {
                let result = try await mealGenAPI.generateRecipe(
                    ingredients: ingredientList
                )
                await MainActor.run {
                    recipe = result
                    isLoading = false
                }
                
            } catch {
                await MainActor.run {
                    recipe =
                    "Failed to generate recipe: \(error.localizedDescription)"
                    isLoading = false
                }
            }
        }
    }
}

#Preview {
    RecipeGeneratorView()
}
