// PantryManager.swift
// Fit Pantry
//
// Created by Chase Rodie on 3/15/25.
//

import Foundation
import FirebaseFirestore
import FirebaseAuth
import Foundation

// Handles saving pantry items to Firestore for the authenticated user
class PantryManager {
    static let shared = PantryManager()
    // Saves a pantry item to Firestore, merging with existing data if necessary
    func saveFoodToFirestore(pantryItem: PantryItem, foodData: Food,
                             completion: @escaping (Error?) -> Void = { _ in }) {
        guard let userID = Auth.auth().currentUser?.uid else {
            completion(NSError(domain: "FitPantry", code: 1,
                               userInfo: [NSLocalizedDescriptionKey: "User not authenticated"]))
            return
        }

        let db = Firestore.firestore()
            .collection("users")
            .document(userID)
            .collection("pantry")
            .document(pantryItem.id)

        let carbs = foodData.carbohydrates
        let fat = foodData.fat
        let protein = foodData.protein

        let data: [String: Any] = [
            "ID": pantryItem.food_id,
            "name": pantryItem.name,
            "Food Group": foodData.foodGroup,
            "Calories": foodData.calories,
            "Carbohydrate (g)": carbs,
            "Fat (g)": fat,
            "Protein (g)": protein,
            "quantity": pantryItem.quantity,
            "unit": pantryItem.unit,
            // Preserve both existing schema variants used by the app.
            "id": pantryItem.food_id,
            "calories": foodData.calories,
            "carbohydrates": carbs,
            "fat": fat,
            "protein": protein
        ]

        db.setData(data, merge: true, completion: completion)
    }
}


