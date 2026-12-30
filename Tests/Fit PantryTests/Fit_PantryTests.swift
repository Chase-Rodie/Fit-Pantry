//
//  Capstone_ProjectTests.swift
//  Capstone ProjectTests
//
//  Created by Chase Rodie on 9/26/24.
//

import XCTest
@testable import Fit_Pantry

final class Capstone_ProjectTests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        // This is an example of a functional test case.
        // Use XCTAssert and related functions to verify your tests produce the correct results.
        // Any test you write for XCTest can be annotated as throws and async.
        // Mark your test throws to produce an unexpected failure when your test encounters an uncaught error.
        // Mark your test async to allow awaiting for asynchronous code to complete. Check the results with assertions afterwards.
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }


    // Pure search tests use synthetic records and do not read Firestore.
    func testFoodSearchRanksNameMatchesBeforeFoodGroups() {
        let foods = [
            searchFood("group", "Turkey", group: "Chicken and poultry"),
            searchFood("related", "Roasted chicken"),
            searchFood("prefix", "Chicken breast"),
            searchFood("exact", "Chicken"),
            searchFood("unrelated", "Rice")
        ]

        let matches = FoodSearchRanking.ranked(foods, query: " CHICKEN ")
        XCTAssertEqual(matches.map(\.id), ["exact", "prefix", "related", "group"])
    }

    func testFoodSearchMatchesMultipleWordsAndPunctuation() {
        let foods = [
            searchFood("partial", "Chicken breasts"),
            searchFood("reordered", "Chicken, roasted, breast"),
            searchFood("prefix", "Chicken breast, raw"),
            searchFood("other", "Chicken wings")
        ]

        let matches = FoodSearchRanking.ranked(foods, query: "chicken breast")
        XCTAssertEqual(matches.map(\.id), ["prefix", "reordered", "partial"])
        XCTAssertTrue(FoodSearchRanking.ranked(foods, query: " ").isEmpty)
    }

    func testFoodSearchKeepsDistinctFoodsAndLoadsFifteenAtATime() {
        let foods = (0..<32).map { searchFood("food-\($0)", "Chicken") }
        var results = FoodSearchResults(foods: foods)

        XCTAssertEqual(results.totalCount, 32)
        XCTAssertEqual(results.visibleFoods.count, 15)
        XCTAssertTrue(results.hasMore)
        results.showMore()
        XCTAssertEqual(results.visibleFoods.count, 30)
        XCTAssertTrue(results.hasMore)
        results.showMore()
        XCTAssertEqual(results.visibleFoods.map(\.id), foods.map(\.id))
        XCTAssertFalse(results.hasMore)
        results.showMore()
        XCTAssertEqual(results.visibleFoods.count, 32)
    }

    func testFoodSearchEmptyAndShortResultPages() {
        var empty = FoodSearchResults()
        empty.showMore()
        XCTAssertEqual(empty.totalCount, 0)
        XCTAssertFalse(empty.hasMore)

        let short = FoodSearchResults(foods: [searchFood("1", "Chicken")])
        XCTAssertEqual(short.visibleFoods.count, 1)
        XCTAssertFalse(short.hasMore)
    }

    private func searchFood(_ id: String, _ name: String, group: String = "") -> Food {
        Food(id: id, name: name, foodGroup: group, food_id: 0,
             calories: 100, fat: 0, carbohydrates: 0, protein: 20, suitableFor: [])
    }


    func testFoodCatalogDiskCacheSurvivesNewInstance() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = FoodCatalogDiskCache.scope(appID: "test-app", userID: "test-user")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let foods = [searchFood("first", "Chicken"), searchFood("second", "Rice")]
        try FoodCatalogDiskCache(directory: directory).save(
            FoodCatalogSnapshot(scope: scope, fetchedAt: now, foods: foods)
        )
        // A new cache instance models a cold app launch.
        let reopened = FoodCatalogDiskCache(directory: directory)
        let snapshot = try XCTUnwrap(reopened.loadFresh(scope: scope, now: now.addingTimeInterval(3600)))
        XCTAssertEqual(snapshot.foods.map(\.id), ["first", "second"])
        XCTAssertEqual(snapshot.foods.map(\.name), ["Chicken", "Rice"])
        XCTAssertEqual(snapshot.foods[0].protein, 20)
        XCTAssertNil(reopened.loadFresh(scope: scope, now: now.addingTimeInterval(24 * 60 * 60)))
        XCTAssertNil(reopened.loadFresh(scope: scope, now: now.addingTimeInterval(-1)))
    }

    func testFoodCatalogCacheIsScopedAndRejectsCorruption() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FoodCatalogDiskCache(directory: directory)
        let owner = FoodCatalogDiskCache.scope(appID: "app-a", userID: "user-a")
        let otherUser = FoodCatalogDiskCache.scope(appID: "app-a", userID: "user-b")
        let otherApp = FoodCatalogDiskCache.scope(appID: "app-b", userID: "user-a")
        let now = Date()
        let foods = [searchFood("1", "Chicken")]
        try cache.save(FoodCatalogSnapshot(scope: owner, fetchedAt: now, foods: foods))
        XCTAssertNotNil(cache.loadFresh(scope: owner, now: now))
        XCTAssertNil(cache.loadFresh(scope: otherUser, now: now))
        XCTAssertNil(cache.loadFresh(scope: otherApp, now: now))
        XCTAssertNil(cache.fileURL(for: "../outside"))
        try cache.save(FoodCatalogSnapshot(scope: owner, fetchedAt: now, foods: foods, version: 99))
        XCTAssertNil(cache.loadFresh(scope: owner, now: now))
        let file = try XCTUnwrap(cache.fileURL(for: owner))
        try Data("corrupt snapshot".utf8).write(to: file, options: [.atomic])
        XCTAssertNil(cache.loadFresh(scope: owner, now: now))
    }

    func testEmptyFoodCatalogExpiresQuickly() {
        let snapshot = FoodCatalogSnapshot(scope: "test", fetchedAt: Date(timeIntervalSince1970: 100), foods: [])
        XCTAssertTrue(snapshot.isFresh(for: "test", now: Date(timeIntervalSince1970: 159)))
        XCTAssertFalse(snapshot.isFresh(for: "test", now: Date(timeIntervalSince1970: 160)))
    }

    func testNutritionDetailsDisplayWithoutTrailingZeros() {
        let locale = Locale(identifier: "en_US_POSIX")
        XCTAssertEqual(NutritionDetailDisplay.amount(79.0, unit: "kcal", locale: locale), "79 kcal")
        XCTAssertEqual(NutritionDetailDisplay.amount(16.79, unit: "g", locale: locale), "16.79 g")
        XCTAssertEqual(NutritionDetailDisplay.amount(0.39, unit: "g", locale: locale), "0.39 g")
        XCTAssertEqual(NutritionDetailDisplay.amount(0.10, unit: "g", locale: locale), "0.1 g")
        XCTAssertEqual(NutritionDetailDisplay.amount(0, unit: "g", locale: locale), "0 g")
        XCTAssertEqual(NutritionDetailDisplay.amount(0.002, unit: "g", locale: locale), "<0.01 g")
        XCTAssertEqual(NutritionDetailDisplay.amount(nil, unit: "g", locale: locale), "—")
        XCTAssertEqual(NutritionDetailDisplay.amount(-1, unit: "g", locale: locale), "—")
        XCTAssertEqual(NutritionDetailDisplay.amount(.nan, unit: "g", locale: locale), "—")
    }

    func testWeightConversions() throws {
        XCTAssertEqual(try XCTUnwrap(UnitConverter.convert(amount: 1, from: "kg", to: "g")), 1000, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(UnitConverter.convert(amount: 1, from: "oz", to: "g")), 28.349523125, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(UnitConverter.convert(amount: 1, from: "lbs", to: "oz")), 16, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(UnitConverter.convert(amount: 1000, from: "mg", to: "g")), 1, accuracy: 0.000001)
    }

    func testVolumeAndCountConversions() throws {
        XCTAssertEqual(try XCTUnwrap(UnitConverter.convert(amount: 1, from: "cup", to: "tbsp")), 16, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(UnitConverter.convert(amount: 1, from: "L", to: "ml")), 1000, accuracy: 0.000001)
        XCTAssertEqual(UnitConverter.convert(amount: 2, from: "slice", to: "slice"), 2)
        XCTAssertNil(UnitConverter.convert(amount: 1, from: "slice", to: "g"))
        XCTAssertNil(UnitConverter.convert(amount: 1, from: "cup", to: "g"))
        XCTAssertNil(UnitConverter.convert(amount: 1, from: "can", to: "slice"))
        XCTAssertEqual(UnitConverter.compatibleUnits(with: "piece"), ["piece"])
    }

    func testActualPortionWeightNotUniversalServingWeight() throws {
        XCTAssertNil(UnitConverter.consumedGrams(amount: 2, unit: "slice", portionGrams: nil))
        XCTAssertEqual(UnitConverter.consumedGrams(amount: 2, unit: "slice", portionGrams: 64), 64)
        XCTAssertEqual(UnitConverter.consumedGrams(amount: 1, unit: "cup", portionGrams: 150), 150)
        XCTAssertEqual(try XCTUnwrap(UnitConverter.consumedGrams(amount: 2, unit: "oz", portionGrams: nil)), 56.69904625, accuracy: 0.000001)
        XCTAssertNil(UnitConverter.consumedGrams(amount: 1, unit: "piece", portionGrams: 0))
        XCTAssertEqual(UnitConverter.legacyEstimatedGrams(amount: 2, unit: "slice"), 70)
    }

    func testInvalidQuantitiesAndSuggestedUnits() {
        for value in ["", "0", "-1", "NaN", "infinity", "abc"] {
            XCTAssertNil(UnitConverter.quantity(from: value))
        }
        XCTAssertEqual(UnitConverter.quantity(from: "0.5"), 0.5)
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Bread slice"), "slice")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Waffle"), "piece")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Chicken breast"), "g")
    }


    func testIngredientSpecificCountUnits() {
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Eggs (Raw)"), "egg")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Garlic"), "clove")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Garlic powder"), "g")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Egg whites"), "g")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Waffle"), "piece")
        XCTAssertTrue(UnitConverter.countOptions(for: "Eggs (Raw)", including: "piece").contains("egg"))
        XCTAssertTrue(UnitConverter.countOptions(for: "Garlic", including: "piece").contains("clove"))
        XCTAssertFalse(UnitConverter.countOptions(for: "Rice", including: "g").contains("clove"))
        XCTAssertFalse(UnitConverter.countOptions(for: "Rice", including: "g").contains("egg"))
        XCTAssertTrue(UnitConverter.countOptions(for: "Unknown food", including: "clove").contains("clove"))
        XCTAssertEqual(UnitConverter.displayAmount(2, unit: "egg"), "2 eggs")
        XCTAssertEqual(UnitConverter.displayAmount(1, unit: "egg"), "1 egg")
        XCTAssertEqual(UnitConverter.displayAmount(2, unit: "clove"), "2 cloves")
        XCTAssertEqual(UnitConverter.displayAmount(1, unit: "clove"), "1 clove")
        XCTAssertEqual(UnitConverter.displayAmount(2, unit: "piece"), "2 pieces")
        XCTAssertEqual(UnitConverter.displayAmount(0.001, unit: "kg"), "0.001 kg")
        XCTAssertEqual(UnitConverter.compatibleUnits(with: "egg"), ["egg"])
        XCTAssertEqual(UnitConverter.compatibleUnits(with: "clove"), ["clove"])
        XCTAssertEqual(UnitConverter.convert(amount: 2, from: "egg", to: "egg"), 2)
        XCTAssertEqual(UnitConverter.convert(amount: 1, from: "clove", to: "clove"), 1)
        XCTAssertNil(UnitConverter.convert(amount: 1, from: "piece", to: "clove"))
        XCTAssertNil(UnitConverter.convert(amount: 1, from: "egg", to: "g"))
        XCTAssertNil(UnitConverter.consumedGrams(amount: 2, unit: "egg", portionGrams: nil))
        XCTAssertEqual(UnitConverter.consumedGrams(amount: 2, unit: "egg", portionGrams: 100), 100)
        XCTAssertNil(UnitConverter.legacyEstimatedGrams(amount: 2, unit: "clove"))
    }

    func testSmallQuantitiesStayVisible() throws {
        let kilograms = try XCTUnwrap(UnitConverter.convert(amount: 1, from: "g", to: "kg"))
        XCTAssertEqual(UnitConverter.displayQuantity(kilograms), "0.001")
        XCTAssertEqual(UnitConverter.displayQuantity(2), "2")
        XCTAssertEqual(UnitConverter.displayQuantity(0), "0")
        XCTAssertEqual(try XCTUnwrap(Double(UnitConverter.displayQuantity(0.00000001))),
                       0.00000001, accuracy: 0.000000000001)
    }

    func testOrdinaryBreadSuggestsSliceWithoutInventingAWeight() {
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "White Bread"), "slice")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Bread, white"), "slice")
        XCTAssertEqual(UnitConverter.suggestedUnit(for: "Bread pudding"), "g")
        XCTAssertNil(UnitConverter.consumedGrams(amount: 1, unit: "slice", portionGrams: nil))
    }

    func testInventorySelectionUsesDocumentIDAcrossRefreshes() {
        let original = selectionFood("waffle-a", quantity: 3)
        let refreshed = selectionFood("waffle-a", quantity: 2)
        let distinct = selectionFood("waffle-b", quantity: 1)

        XCTAssertNotEqual(original.id, refreshed.id)
        let selected = MealPlanner.selectedInventoryItems(
            from: [refreshed, original, distinct],
            ids: ["waffle-a"], category: .prepared
        )
        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first?.id, refreshed.id)
        XCTAssertEqual(selected.first?.quantity, 2)

        let both = MealPlanner.selectedInventoryItems(
            from: [refreshed, distinct],
            ids: ["waffle-a", "waffle-b"], category: .prepared
        )
        XCTAssertEqual(both.map(\.pantryDocID), ["waffle-a", "waffle-b"])
    }

    func testInventorySelectionIgnoresUnavailableAndOtherCategory() {
        let empty = selectionFood("empty", quantity: 0)
        let ingredient = selectionFood("ingredient", quantity: 1, category: .ingredient)
        let selected = MealPlanner.selectedInventoryItems(
            from: [empty, ingredient], ids: ["empty", "ingredient"], category: .prepared
        )
        XCTAssertTrue(selected.isEmpty)
    }

    private func selectionFood(_ id: String, quantity: Double, category: MealCategory = .prepared) -> MealPlanner {
        MealPlanner(pantryDocID: id, name: "Waffle Plain", foodID: id,
                    imageURL: nil, category: category, quantity: quantity, unit: "piece")
    }


    func testRepeatedFoodLogsHaveDistinctIdentities() {
        let day = "2026-12-30"
        let first = MealLogEntryReference.new(dayKey: day, mealKey: "breakfast")
        let second = MealLogEntryReference.new(dayKey: day, mealKey: "breakfast")
        XCTAssertNotEqual(first.rowID, second.rowID)
        var entries: [[String: Any]] = [
            ["entryID": first.rowID, "foodID": "waffle", "name": "Waffle", "amount": 1.0],
            ["entryID": second.rowID, "foodID": "waffle", "name": "Waffle", "amount": 1.0]
        ]
        guard let index = second.index(in: entries) else {
            XCTFail("Expected a unique entry index")
            return
        }
        entries.remove(at: index)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?["entryID"] as? String, first.rowID)
        XCTAssertNil(second.index(in: entries))
    }

    func testSavedIdentitySurvivesReordering() {
        let first = MealLogEntryReference.new(dayKey: "2026-12-30", mealKey: "lunch")
        let second = MealLogEntryReference.new(dayKey: "2026-12-30", mealKey: "lunch")
        let entries: [[String: Any]] = [
            ["entryID": second.rowID, "foodID": "waffle"],
            ["entryID": first.rowID, "foodID": "waffle"]
        ]
        XCTAssertEqual(first.index(in: entries), 1)
        XCTAssertEqual(second.index(in: entries), 0)
        XCTAssertNil(first.index(in: [entries[1], entries[1]]))
    }

    func testLegacyIdenticalEntriesRemoveOnlySelectedOccurrence() {
        let old: [String: Any] = ["foodID": "waffle", "name": "Waffle", "amount": 1.0, "consumed_unit": "piece"]
        var entries = [old, old]
        let references = MealLogEntryReference.references(in: entries, dayKey: "2026-12-30", mealKey: "breakfast")
        XCTAssertNotEqual(references[0].rowID, references[1].rowID)
        XCTAssertEqual(references[1].index(in: entries), 1)
        if let index = references[1].index(in: entries) { entries.remove(at: index) }
        XCTAssertEqual(entries.count, 1)
        // A stale legacy selection cannot delete a shifted row.
        XCTAssertNil(references[0].index(in: entries))
        let refreshed = MealLogEntryReference.references(in: entries, dayKey: "2026-12-30", mealKey: "breakfast")
        XCTAssertEqual(refreshed[0].index(in: entries), 0)
    }

    func testLegacySelectionRejectsChangedSnapshot() {
        let entries: [[String: Any]] = [
            ["foodID": "waffle", "name": "Waffle", "amount": 1.0],
            ["foodID": "waffle", "name": "Waffle", "amount": 2.0]
        ]
        let refs = MealLogEntryReference.references(in: entries, dayKey: "2026-12-30", mealKey: "dinner")
        XCTAssertEqual(refs[0].index(in: entries), 0)
        XCTAssertNil(refs[0].index(in: Array(entries.reversed())))
        XCTAssertNil(refs[0].index(in: entries + [entries[0]]))
    }

}
