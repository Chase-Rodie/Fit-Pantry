//
//  SearchManager.swift
//  Fit Pantry
//
//  Created by Zach Greenhill on 11/29/24.
//
   
import Foundation
import FirebaseFirestore
import Combine

@MainActor
class SearchManager: ObservableObject {
    
    private var db = Firestore.firestore()
    let dbName = "Food" // Change later for production
    
    @Published private(set) var items: [Food] = []
    @Published private(set) var isSearching = false
    @Published private(set) var searchError: String?

    private var pendingSearch: DispatchWorkItem?
    private var searchID = UUID()

    // The shared Food collection is reused by both food-entry screens.
    // Keep the catalog only in memory and refresh after five minutes.
    private static var cachedCatalog: [Food]?
    private static var catalogFetchedAt: Date?
    private static let catalogLifetime: TimeInterval = 5 * 60
    private static var catalogWaiters: [(Result<[Food], Error>) -> Void] = []
    
    // Reserved keywords
    let CAL_KEY = "CALORIES"
    let FAT_KEY = "FAT"
    let CARB_KEY = "CARBS"
    let PROT_KEY = "PROTEIN"
    
    // Debounce typing and invalidate older requests (including when cleared).
    func fetchItems(searchQuery: String) {
        pendingSearch?.cancel()
        pendingSearch = nil

        let requestID = UUID()
        searchID = requestID
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        items = []
        searchError = nil
        isSearching = !query.isEmpty
        guard !query.isEmpty else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.searchID == requestID else { return }
            self.pendingSearch = nil
            self.performSearch(query, requestID: requestID)
        }
        pendingSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func performSearch(_ searchQuery: String, requestID: UUID) {
        let finish: (Result<[Food], Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.searchID == requestID else { return }
                self.isSearching = false
                switch result {
                case .success(let foods):
                    self.items = foods
                case .failure(let error):
                    self.searchError = "Couldn't search for food. Please try again."
                    print("Error fetching foods: \(error.localizedDescription)")
                }
            }
        }

        // Preserve the existing nutrient comparisons (e.g. PROTEIN=>20).
        let query = processSearchTerm(searchQuery)
        if let before = query.before, let after = query.after {
            let fields = [
                CAL_KEY: "Calories",
                FAT_KEY: "Fat (g)",
                CARB_KEY: "Carbohydrate (g)",
                PROT_KEY: "Protein (g)"
            ]
            let operand = parseFirstCharacter(from: after)
            let isComparison = operand.firstCharacter == "<" || operand.firstCharacter == ">"
            let number = isComparison ? operand.remainingString : after

            if let field = fields[before.uppercased()],
               let value = Double(number), value >= 0 {
                if operand.firstCharacter == ">" {
                    getItemGreater(field: field, searchQuery: value, completion: finish)
                } else if operand.firstCharacter == "<" {
                    getItemLess(field: field, searchQuery: value, completion: finish)
                } else {
                    getItemByValue(field: field, searchQuery: value, completion: finish)
                }
                return
            }
        }

        getItemByName(searchQuery: searchQuery) { [weak self] result in
            guard let self = self, self.searchID == requestID else { return }
            finish(result.map { self.filterItems($0, withQuery: searchQuery) })
        }
    }

    // Function to filter items based on the search query (case-insensitive partial matching)
    func filterItems(_ items: [Food], withQuery query: String) -> [Food] {
        // Make the query case-insensitive
        let lowercasedQuery = query.lowercased()
        return items.filter { food in
            food.name.lowercased().contains(lowercasedQuery) ||
            food.foodGroup.lowercased().contains(lowercasedQuery) ||
            String(food.calories).contains(lowercasedQuery) ||
            String(food.fat).contains(lowercasedQuery) ||
            String(food.carbohydrates).contains(lowercasedQuery) ||
            String(food.protein).contains(lowercasedQuery)
        }
    }

    func getItemByName(searchQuery: String, completion: @escaping (Result<[Food], Error>) -> Void) {
        if let catalog = Self.cachedCatalog,
           let fetchedAt = Self.catalogFetchedAt,
           Date().timeIntervalSince(fetchedAt) < Self.catalogLifetime {
            completion(.success(catalog))
            return
        }

        // If another search is already downloading the catalog, join that
        // request rather than starting another full collection read.
        Self.catalogWaiters.append(completion)
        guard Self.catalogWaiters.count == 1 else { return }

        db.collection(dbName)
            .getDocuments { snapshot, error in
                let result: Result<[Food], Error>
                if let error = error {
                    result = .failure(error)
                } else if let snapshot = snapshot {
                    let fetchedItems: [Food] = snapshot.documents.compactMap { d in
                        let calories = (d["Calories"] as? Double ?? 0.0)
                        let fat = (d["Fat (g)"] as? Double ?? 0.0)
                        let carbohydrates = (d["Carbohydrate (g)"] as? Double ?? 0.0)
                        let protein = (d["Protein (g)"] as? Double ?? 0.0)
                        
                        let food = Food(
                            id: d.documentID,
                            name: d["name"] as? String ?? "",
                            foodGroup: d["Food Group"] as? String ?? "",
                            food_id: d["ID"] as? Int32 ?? 0,
                            calories: calories,
                            fat: fat,
                            carbohydrates: carbohydrates,
                            protein: protein,
                            suitableFor: d["suitableFor"] as? [String] ?? []
                        )
                        return food
                    }
                    result = .success(fetchedItems)
                } else {
                    result = .success([])
                }

                DispatchQueue.main.async {
                    if case .success(let catalog) = result {
                        Self.cachedCatalog = catalog
                        Self.catalogFetchedAt = Date()
                    }

                    let waiters = Self.catalogWaiters
                    Self.catalogWaiters.removeAll()
                    waiters.forEach { $0(result) }
                }
            }
    }

    func getItemGreater(field: String, searchQuery: Double, completion: @escaping (Result<[Food], Error>) -> Void) {
        db.collection(dbName)
            .whereField(field, isGreaterThan: searchQuery)
            .getDocuments { snapshot, error in
                if let error = error {
                    completion(.failure(error))
                    return
                }
                
                guard let snapshot = snapshot else {
                    completion(.success([]))
                    return
                }

                let fetchedItems: [Food] = snapshot.documents.compactMap { d in
                    return Food(
                        id: d.documentID,
                        name: d["name"] as? String ?? "",
                        foodGroup: d["Food Group"] as? String ?? "",
                        food_id: d["ID"] as? Int32 ?? 0,
                        calories: d["Calories"] as? Double ?? 0.0,
                        fat: d["Fat (g)"] as? Double ?? 0.0,
                        carbohydrates: d["Carbohydrate (g)"] as? Double ?? 0.0,
                        protein: d["Protein (g)"] as? Double ?? 0.0,
                        suitableFor: d["suitableFor"] as? [String] ?? []
                    )
                }
                
                completion(.success(fetchedItems))
            }
    }
    
    func getItemLess(field: String, searchQuery: Double, completion: @escaping (Result<[Food], Error>) -> Void) {
        db.collection(dbName)
            .whereField(field, isLessThan: searchQuery)
            .getDocuments { snapshot, error in
                if let error = error {
                    completion(.failure(error))
                    return
                }
                
                guard let snapshot = snapshot else {
                    completion(.success([]))
                    return
                }

                let fetchedItems: [Food] = snapshot.documents.compactMap { d in
                    return Food(
                        id: d.documentID,
                        name: d["name"] as? String ?? "",
                        foodGroup: d["Food Group"] as? String ?? "",
                        food_id: d["ID"] as? Int32 ?? 0,
                        calories: d["Calories"] as? Double ?? 0.0,
                        fat: d["Fat (g)"] as? Double ?? 0.0,
                        carbohydrates: d["Carbohydrate (g)"] as? Double ?? 0.0,
                        protein: d["Protein (g)"] as? Double ?? 0.0,
                        suitableFor: d["suitableFor"] as? [String] ?? []
                    )
                }
                
                completion(.success(fetchedItems))
            }
    }

    func getItemByValue(field: String, searchQuery: Double, completion: @escaping (Result<[Food], Error>) -> Void) {
        db.collection(dbName)
            .whereField(field, isEqualTo: searchQuery)
            .getDocuments { snapshot, error in
                if let error = error {
                    completion(.failure(error))
                    return
                }
                
                guard let snapshot = snapshot else {
                    completion(.success([]))
                    return
                }

                let fetchedItems: [Food] = snapshot.documents.compactMap { d in
                    return Food(
                        id: d.documentID,
                        name: d["name"] as? String ?? "",
                        foodGroup: d["Food Group"] as? String ?? "",
                        food_id: d["ID"] as? Int32 ?? 0,
                        calories: d["Calories"] as? Double ?? 0.0,
                        fat: d["Fat (g)"] as? Double ?? 0.0,
                        carbohydrates: d["Carbohydrate (g)"] as? Double ?? 0.0,
                        protein: d["Protein (g)"] as? Double ?? 0.0,
                        suitableFor: d["suitableFor"] as? [String] ?? []
                    )
                }
                
                completion(.success(fetchedItems))
            }
    }
    
    // Helper function to process search term (split by '=')
    func processSearchTerm(_ searchTerm: String) -> (before: String?, after: String?) {
        let components = searchTerm.split(separator: "=").map { String($0).trimmingCharacters(in: .whitespaces) }
        if components.count == 2 {
            return (before: components[0], after: components[1])
        }
        return (before: nil, after: nil)
    }
    
    // Helper function to parse first character (for operands like < or >)
    func parseFirstCharacter(from string: String) -> (firstCharacter: String, remainingString: String) {
        let firstCharacter = String(string.prefix(1))
        let remainingString = String(string.dropFirst())
        return (firstCharacter, remainingString)
    }
}
