//
//  MealGenAPI.swift
//  Fit Pantry
//
//  Created by Zachary Greenhill on 3/2/25.
//

import Foundation

struct RecipeGenerationRequest: Codable {
    let ingredients: [String]
}

struct RecipeGenerationResponse: Codable {
    let recipe: String
}

enum MealGenAPIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case serverError(statusCode: Int)
    case emptyIngredients
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The recipe service URL is invalid."

        case .invalidResponse:
            return "The recipe service returned an invalid response."

        case .serverError(let statusCode):
            return "The recipe service failed with status code \(statusCode)."

        case .emptyIngredients:
            return "Add at least one ingredient before generating a recipe."

        case .decodingFailed:
            return "The recipe response could not be read."
        }
    }
}

final class MealGenAPI {

    private let session: URLSession
    private let baseURL: URL

    init(
        session: URLSession = .shared,
        baseURL: URL = URL(string: "http://localhost:42647")!
    ) {
        self.session = session
        self.baseURL = baseURL
    }

    func generateRecipe(ingredients: [String]) async throws -> String {
        let cleanedIngredients = ingredients
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !cleanedIngredients.isEmpty else {
            throw MealGenAPIError.emptyIngredients
        }

        let url = baseURL.appendingPathComponent("generate-recipe")

        var request = URLRequest(url: url)

        request.httpMethod = "POST"
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Content-Type"
        )

        let requestBody = RecipeGenerationRequest(
            ingredients: cleanedIngredients
        )

        request.httpBody = try JSONEncoder().encode(requestBody)

        let (data, response) = try await session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw MealGenAPIError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw MealGenAPIError.serverError(
                statusCode: httpResponse.statusCode
            )
        }

        guard let decodedResponse = try? JSONDecoder().decode(
            RecipeGenerationResponse.self,
            from: data
        ) else {
            throw MealGenAPIError.decodingFailed
        }

        return decodedResponse.recipe
    }
}
