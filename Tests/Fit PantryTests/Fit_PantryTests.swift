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

}
