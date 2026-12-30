//
//  SearchManager.swift
//  Fit Pantry
//
//  Created by Zach Greenhill on 11/29/24.
//
   
import Foundation
import FirebaseFirestore
import FirebaseCore
import FirebaseAuth
import CryptoKit
import Combine

@MainActor
class SearchManager: ObservableObject {
    
    private var db = Firestore.firestore()
    let dbName = "Food" // Change later for production
    
    @Published private var results = FoodSearchResults()
    var items: [Food] { results.visibleFoods }
    var totalResultCount: Int { results.totalCount }
    var hasMoreResults: Bool { results.hasMore }

    @Published private(set) var isSearching = false
    @Published private(set) var searchError: String?

    func showMoreResults() {
        results.showMore()
    }

    private var pendingSearch: DispatchWorkItem?
    private var searchID = UUID()

    // A full reference catalog is expensive to download. Reuse memory and
    // a versioned 24-hour disk snapshot across launches and both entry views.
    private typealias CatalogCompletion = (Result<[Food], Error>) -> Void
    private static var cachedCatalog: FoodCatalogSnapshot?
    private static var catalogWaiters: [String: [CatalogCompletion]] = [:]
    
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

        results = FoodSearchResults()
        searchError = nil
        isSearching = query.count >= 2
        guard query.count >= 2 else { return }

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
                    self.results = FoodSearchResults(foods: foods)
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
            switch result {
            case .failure(let error):
                finish(.failure(error))
            case .success(let foods):
                // Sorting a large cached catalog should not block the UI.
                Task { @MainActor in
                    let ranked = await Task.detached(priority: .userInitiated) {
                        FoodSearchRanking.ranked(foods, query: searchQuery)
                    }.value
                    finish(.success(ranked))
                }
            }
        }
    }

    // Keep all matching records, ranked for the first page and subsequent pages.
    func filterItems(_ items: [Food], withQuery query: String) -> [Food] {
        FoodSearchRanking.ranked(items, query: query)
    }

    private static func catalogScope() -> String? {
        guard let appID = FirebaseApp.app()?.options.googleAppID,
              let userID = Auth.auth().currentUser?.uid else { return nil }
        return FoodCatalogDiskCache.scope(appID: appID, userID: userID)
    }

    private static func catalogError(_ message: String) -> NSError {
        NSError(domain: "FitPantry.FoodCatalog", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func logCatalog(_ source: String, count: Int) {
        #if DEBUG
        print("Fit Pantry food catalog: \(source) (\(count) foods)")
        #endif
    }

    private static func finishCatalogLoad(
        scope: String,
        result: Result<FoodCatalogSnapshot, Error>,
        source: String
    ) {
        let waiters = catalogWaiters.removeValue(forKey: scope) ?? []
        // An account change during a download must not surface the old
        // account's catalog in the newly authenticated account.
        guard catalogScope() == scope else {
            let error = catalogError("Sign in again to search for food.")
            waiters.forEach { $0(.failure(error)) }
            return
        }

        switch result {
        case .success(let snapshot):
            cachedCatalog = snapshot
            logCatalog(source, count: snapshot.foods.count)
            waiters.forEach { $0(.success(snapshot.foods)) }
        case .failure(let error):
            waiters.forEach { $0(.failure(error)) }
        }
    }

    func getItemByName(searchQuery: String, completion: @escaping (Result<[Food], Error>) -> Void) {
        guard let scope = Self.catalogScope() else {
            completion(.failure(Self.catalogError("Sign in before searching for food.")))
            return
        }
        if let snapshot = Self.cachedCatalog, snapshot.isFresh(for: scope) {
            Self.logCatalog("memory cache hit", count: snapshot.foods.count)
            completion(.success(snapshot.foods))
            return
        }

        // Coalesce disk loads and server downloads independently for each
        // account so simultaneous pantry and journal searches share one load.
        Self.catalogWaiters[scope, default: []].append(completion)
        guard Self.catalogWaiters[scope]?.count == 1 else { return }

        let diskCache = FoodCatalogDiskCache.standard
        Task { @MainActor in
            if let diskCache {
                let diskSnapshot = await Task.detached(priority: .utility) {
                    diskCache.loadFresh(scope: scope)
                }.value
                if let diskSnapshot {
                    Self.finishCatalogLoad(scope: scope, result: .success(diskSnapshot), source: "disk cache hit")
                    return
                }
            }
            guard Self.catalogScope() == scope else {
                Self.finishCatalogLoad(scope: scope, result: .failure(Self.catalogError("Sign in again to search for food.")), source: "account changed")
                return
            }
            do {
                // Source.server is intentional: an SDK offline cache can
                // contain only a subset of the collection. Never stamp a
                // potentially incomplete cached query as a fresh catalog.
                let response = try await db.collection(dbName).getDocuments(source: .server)
                let foods = response.documents.map { document -> Food in
                    func number(_ field: String) -> Double {
                        let value = document[field] as? Double ?? 0
                        return value.isFinite ? value : 0
                    }
                    return Food(
                        id: document.documentID,
                        name: document["name"] as? String ?? "",
                        foodGroup: document["Food Group"] as? String ?? "",
                        food_id: document["ID"] as? Int32 ?? 0,
                        calories: number("Calories"),
                        fat: number("Fat (g)"),
                        carbohydrates: number("Carbohydrate (g)"),
                        protein: number("Protein (g)"),
                        suitableFor: document["suitableFor"] as? [String] ?? []
                    )
                }
                guard Self.catalogScope() == scope else {
                    Self.finishCatalogLoad(scope: scope, result: .failure(Self.catalogError("Sign in again to search for food.")), source: "account changed")
                    return
                }
                let snapshot = FoodCatalogSnapshot(scope: scope, fetchedAt: Date(), foods: foods)
                if let diskCache {
                    let saved = await Task.detached(priority: .utility) {
                        do {
                            try diskCache.save(snapshot)
                            return true
                        } catch {
                            return false
                        }
                    }.value
                    if !saved {
                        #if DEBUG
                        print("Fit Pantry food catalog: disk save failed; using memory cache")
                        #endif
                    }
                }
                Self.finishCatalogLoad(scope: scope, result: .success(snapshot), source: "server download")
            } catch {
                Self.finishCatalogLoad(scope: scope, result: .failure(error), source: "server error")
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

// The reference catalog is shared between the two entry screens. Store a
// versioned, complete server snapshot, never user inventory or meal records.
struct FoodCatalogSnapshot: Codable, Sendable {
    static let schemaVersion = 1
    static let lifetime: TimeInterval = 24 * 60 * 60

    let version: Int
    let scope: String
    let fetchedAt: Date
    let foods: [Food]

    init(scope: String, fetchedAt: Date, foods: [Food], version: Int = FoodCatalogSnapshot.schemaVersion) {
        self.version = version
        self.scope = scope
        self.fetchedAt = fetchedAt
        self.foods = foods
    }

    func isFresh(for scope: String, now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        // An intentionally empty catalog should not hide newly imported food
        // for a full day. Never treat a future timestamp as fresh.
        let maxAge = foods.isEmpty ? 60 : Self.lifetime
        return version == Self.schemaVersion && self.scope == scope &&
            age >= 0 && age < maxAge
    }
}

struct FoodCatalogDiskCache: Sendable {
    let directory: URL

    static var standard: FoodCatalogDiskCache? {
        guard let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return FoodCatalogDiskCache(directory: root.appendingPathComponent("FitPantryFoodCatalog", isDirectory: true))
    }

    // Isolate caches across Firebase apps/accounts without storing an email or
    // raw Firebase UID. Only the hash and reference food records go on disk.
    static func scope(appID: String, userID: String) -> String {
        let identity = Data("\(appID.utf8.count):\(appID)\(userID)".utf8)
        return SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    }

    func fileURL(for scope: String) -> URL? {
        guard scope.count == 64, scope.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            return nil
        }
        return directory.appendingPathComponent("catalog-\(scope).json")
    }

    func loadFresh(scope: String, now: Date = Date()) -> FoodCatalogSnapshot? {
        guard let url = fileURL(for: scope),
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(FoodCatalogSnapshot.self, from: data),
              snapshot.isFresh(for: scope, now: now) else {
            return nil
        }
        return snapshot
    }

    func save(_ snapshot: FoodCatalogSnapshot) throws {
        guard let url = fileURL(for: snapshot.scope) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: url, options: [.atomic])
    }
}

// Local pagination applies to both ordinary and nutrient searches.
// Exposing more results never triggers a second Firestore request.
struct FoodSearchResults {
    static let pageSize = 15

    private let foods: [Food]
    private var visibleCount: Int

    init(foods: [Food] = []) {
        self.foods = foods
        visibleCount = min(foods.count, Self.pageSize)
    }

    var visibleFoods: [Food] { Array(foods.prefix(visibleCount)) }
    var totalCount: Int { foods.count }
    var hasMore: Bool { visibleCount < foods.count }

    mutating func showMore() {
        visibleCount = min(visibleCount + Self.pageSize, foods.count)
    }
}

// Pure ranking, independent of Firebase and user data. Shorter descriptions
// break ties as a simple relevance heuristic, not a claim of popularity.
enum FoodSearchRanking {
    static func ranked(_ foods: [Food], query: String) -> [Food] {
        let rawQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !rawQuery.isEmpty else { return [] }

        let queryWords = words(in: rawQuery)
        let normalizedQuery = queryWords.joined(separator: " ")

        let matches: [(food: Food, score: Int, name: String)] = foods.compactMap { food in
            let nameWords = words(in: food.name)
            let name = nameWords.joined(separator: " ")

            if !queryWords.isEmpty {
                if name == normalizedQuery {
                    return (food, 0, name)
                }
                if name.hasPrefix(normalizedQuery + " ") {
                    return (food, 1, name)
                }
                // Handles catalog names such as "Chicken, roasted, breast".
                if queryWords.allSatisfy({ nameWords.contains($0) }) {
                    return (food, 2, name)
                }
                if name.hasPrefix(normalizedQuery) {
                    return (food, 3, name)
                }
                if queryWords.allSatisfy({ queryWord in
                    nameWords.contains { $0.hasPrefix(queryWord) }
                }) {
                    return (food, 4, name)
                }
                if name.contains(normalizedQuery) {
                    return (food, 5, name)
                }
            }

            // Preserve the existing substring, food-group and numeric matches
            // without letting them bury more relevant food names.
            if food.name.lowercased().contains(rawQuery) {
                return (food, 5, name)
            }
            if food.foodGroup.lowercased().contains(rawQuery) {
                return (food, 6, name)
            }
            if String(food.calories).contains(rawQuery) ||
                String(food.fat).contains(rawQuery) ||
                String(food.carbohydrates).contains(rawQuery) ||
                String(food.protein).contains(rawQuery) {
                return (food, 7, name)
            }
            return nil
        }

        return matches.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            if lhs.name.count != rhs.name.count { return lhs.name.count < rhs.name.count }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.food.id < rhs.food.id
        }.map { $0.food }
    }

    private static func words(in value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
