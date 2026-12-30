//
//  FirestoreManager.swift
//  Fit Pantry
//
//  Created by Heather Amistani on 02/28/2025
//

import Firebase
import FirebaseAuth
import Foundation
import FirebaseFirestore

// Flag to distinguish between Preview mode and real app usage
#if DEBUG
let isPreview = true
#else
let isPreview = false
#endif

// Handles Firestore read operations related to food and meals
class FirestoreManager {
    private let db: Firestore = {
        if isPreview {
            print("Running in preview mode - skipping Firestore setup.")
            return Firestore.firestore()
        } else {
            print("Running in production mode - Firestore configured.")
            return Firestore.firestore()
        }
    }()
    
    // Fetches all meals from the "Food" collection
    func fetchMeals(completion: @escaping ([MealPlanner]) -> Void) {
        db.collection("Food").getDocuments { (snapshot, error) in
            if let error = error {
                print("Failed to fetch meals: \(error.localizedDescription)")
                completion([])
                return
            }

            var meals = [MealPlanner]()
            // Parse each document into a MealPlanner object
            snapshot?.documents.forEach { document in
                let data = document.data()
                let docID = document.documentID
                if let name = data["name"] as? String {
                    let rawID = document.documentID
                    let foodID = "[\(rawID)]"
                    let imageURL = data["imageURL"] as? String

                    let categoryString = data["category"] as? String
                    let category = MealCategory(rawValue: categoryString ?? "Prepared") ?? .prepared

                    let meal = MealPlanner(pantryDocID: docID, name: name, foodID: foodID, imageURL: imageURL, category: category, quantity: 1.0)
                    meals.append(meal)
                } else {
                    print("Skipping \(document.documentID) — missing name.")
                }
            }

            print("Fetched \(meals.count) meals.")
            completion(meals)
        }
    }

    // Fetches a specific food document from Firestore by foodID with timeout handling
    func fetchFoodDetails(for foodID: String, completion: @escaping ([String: Any]?) -> Void) {
        let timeoutSeconds = 5.0
        var isCompleted = false

        db.collection("Food").document(foodID).getDocument { (document, error) in
            if isCompleted { return }
            isCompleted = true

            if let error = error {
                print("Firestore error: \(error.localizedDescription)")
                completion(nil)
                return
            }

            if let document = document, document.exists {
                print("Successfully fetched data for foodID \(foodID): \(document.data() ?? [:])")
                completion(document.data())
            } else {
                print("Document does not exist or data is nil.")
                completion(nil)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds) {
            if !isCompleted {
                isCompleted = true
                print("Request timed out for foodID \(foodID).")
                completion(nil)
            }
        }
    }
}

// Shared persistence for the meal history used by both the journal and the
// meal planner. IDs distinguish repeated entries; pantry-linked operations
// commit the log and stock change together.
enum MealLogStore {
    static func dayKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "FitPantry.MealLog", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func delete(_ reference: MealLogEntryReference, completion: @escaping (Error?) -> Void) {
        guard let userID = Auth.auth().currentUser?.uid else {
            completion(failure("User not authenticated."))
            return
        }
        let db = Firestore.firestore()
        let user = db.collection("users").document(userID)
        let log = user.collection("mealLogs").document(reference.dayKey)

        db.runTransaction({ transaction, errorPointer -> Any? in
            do {
                let snapshot = try transaction.getDocument(log)
                guard var entries = snapshot.data()?[reference.mealKey] as? [[String: Any]],
                      let index = reference.index(in: entries) else {
                    throw failure("This meal has changed. Refresh it before deleting an entry.")
                }
                let entry = entries[index]

                // A journal-only entry never changes pantry stock.
                // A pantry-linked entry restores exactly its recorded debit.
                var restoration: (document: DocumentReference, quantity: Double)?
                if let pantryID = entry["pantryDocID"] as? String, !pantryID.isEmpty {
                    guard let debit = entry["actual_consumed_pantry_amount"] as? Double,
                          debit.isFinite, debit > 0,
                          let originalUnit = entry["pantry_unit"] as? String else {
                        throw failure("This older pantry entry has no reliable saved quantity or unit. It cannot be safely restored automatically.")
                    }
                    let pantry = user.collection("pantry").document(pantryID)
                    let pantrySnapshot = try transaction.getDocument(pantry)
                    guard let data = pantrySnapshot.data(),
                          let current = data["quantity"] as? Double,
                          current.isFinite, current >= 0,
                          let converted = UnitConverter.convert(
                            amount: debit, from: originalUnit, to: data["unit"] as? String ?? "g"
                          ), (current + converted).isFinite else {
                        throw failure("The pantry item is missing or its unit changed. Restore a compatible pantry item before deleting this meal.")
                    }
                    restoration = (pantry, current + converted)
                }

                // All transaction reads precede writes. Remove exactly one row.
                entries.remove(at: index)
                if let restoration = restoration {
                    transaction.updateData(["quantity": restoration.quantity],
                                           forDocument: restoration.document)
                }
                transaction.updateData([reference.mealKey: entries], forDocument: log)
                return nil
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }, completion: { _, error in
            DispatchQueue.main.async { completion(error) }
        })
    }

    static func savePlannedMeals(_ meals: [MealPlanner], dayKey: String, mealKey: String,
                                 completion: @escaping (Error?) -> Void) {
        guard let userID = Auth.auth().currentUser?.uid else {
            completion(failure("User not authenticated."))
            return
        }
        guard !meals.isEmpty, Set(meals.map(\.pantryDocID)).count == meals.count else {
            completion(failure("Select valid, distinct pantry items."))
            return
        }

        // Generate IDs before the transaction so automatic retries do not
        // create new logged occurrences.
        var entries: [[String: Any]] = []
        for meal in meals {
            guard let reference = meal.logReference,
                  reference.dayKey == dayKey, reference.mealKey == mealKey,
                  let entryID = reference.entryID,
                  let grams = meal.consumedGrams, grams.isFinite, grams > 0,
                  let amount = meal.consumedAmount, amount.isFinite, amount > 0,
                  let debit = meal.actualConsumedPantryAmount, debit.isFinite, debit > 0,
                  !meal.pantryDocID.isEmpty else {
                completion(failure("A selected meal has an invalid quantity or missing identity."))
                return
            }
            entries.append([
                "entryID": entryID,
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
                "actual_consumed_pantry_amount": debit
            ])
        }

        let db = Firestore.firestore()
        let user = db.collection("users").document(userID)
        let log = user.collection("mealLogs").document(dayKey)
        let logEntries = entries

        db.runTransaction({ transaction, errorPointer -> Any? in
            do {
                let logSnapshot = try transaction.getDocument(log)
                let existingEntries = logSnapshot.data()?[mealKey] as? [[String: Any]] ?? []
                let newIDs = Set(logEntries.compactMap { $0["entryID"] as? String })
                let existingIDs = Set(existingEntries.compactMap { $0["entryID"] as? String })
                // Retrying a submission that was already committed should not
                // subtract pantry stock a second time.
                if newIDs.isSubset(of: existingIDs) { return nil }
                guard newIDs.isDisjoint(with: existingIDs) else {
                    throw failure("Some entries were already logged. Refresh the meal before trying again.")
                }

                var adjustments: [(document: DocumentReference, quantity: Double)] = []
                for meal in meals {
                    let pantry = user.collection("pantry").document(meal.pantryDocID)
                    let snapshot = try transaction.getDocument(pantry)
                    guard let data = snapshot.data(),
                          let current = data["quantity"] as? Double,
                          current.isFinite, current >= 0,
                          let debit = meal.actualConsumedPantryAmount,
                          let converted = UnitConverter.convert(
                            amount: debit, from: meal.unit ?? "g", to: data["unit"] as? String ?? "g"
                          ), converted > 0, converted <= current + 0.000000001 else {
                        throw failure("Not enough compatible pantry stock for \(meal.name). Refresh your pantry and try again.")
                    }
                    adjustments.append((pantry, max(0, current - converted)))
                }

                for adjustment in adjustments {
                    transaction.updateData(["quantity": adjustment.quantity], forDocument: adjustment.document)
                }
                transaction.setData([mealKey: FieldValue.arrayUnion(logEntries)],
                                    forDocument: log, merge: true)
                return nil
            } catch {
                errorPointer?.pointee = error as NSError
                return nil
            }
        }, completion: { _, error in
            DispatchQueue.main.async { completion(error) }
        })
    }
}
