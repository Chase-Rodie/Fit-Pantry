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

private struct RecipeServiceErrorResponse: Decodable {
    let error: String
}

enum MealGenAPIError: LocalizedError {
    case localBackendRequiresSimulator
    case invalidResponse
    case serverError(statusCode: Int, message: String?)
    case emptyIngredients
    case decodingFailed
    case connectionUnavailable
    case requestTimedOut

    var errorDescription: String? {
        switch self {
        case .localBackendRequiresSimulator:
            return "The local recipe backend is available in the iOS simulator only. Physical-device support will require a hosted service."
        case .invalidResponse:
            return "The recipe service returned an invalid response."
        case .serverError(let statusCode, let message):
            return message ?? "The recipe service failed with status code \(statusCode)."
        case .emptyIngredients:
            return "Add at least one ingredient before generating a recipe."
        case .decodingFailed:
            return "The recipe response could not be read."
        case .connectionUnavailable:
            return "Could not reach the recipe backend. Run python3 backend/server.py --mock from the Fit Pantry folder on your Mac to test the connection."
        case .requestTimedOut:
            return "Recipe generation timed out. Please try again."
        }
    }
}

final class MealGenAPI {
    private let session: URLSession
    private let baseURL: URL?

    init(session: URLSession = .shared, baseURL: URL? = nil) {
        self.session = session
        #if targetEnvironment(simulator)
        self.baseURL = baseURL ?? URL(string: "http://127.0.0.1:42647")
        #else
        self.baseURL = baseURL
        #endif
    }

    func generateRecipe(ingredients: [String]) async throws -> String {
        let cleanedIngredients = ingredients
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !cleanedIngredients.isEmpty else {
            throw MealGenAPIError.emptyIngredients
        }

        guard let baseURL else {
            throw MealGenAPIError.localBackendRequiresSimulator
        }

        let url = baseURL.appendingPathComponent("generate-recipe")
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(
            RecipeGenerationRequest(ingredients: cleanedIngredients)
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
                throw MealGenAPIError.connectionUnavailable
            case .timedOut:
                throw MealGenAPIError.requestTimedOut
            default:
                throw error
            }
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw MealGenAPIError.invalidResponse
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let message = try? JSONDecoder().decode(RecipeServiceErrorResponse.self, from: data).error
            throw MealGenAPIError.serverError(statusCode: httpResponse.statusCode, message: message)
        }

        guard let decodedResponse = try? JSONDecoder().decode(
            RecipeGenerationResponse.self, from: data
        ) else {
            throw MealGenAPIError.decodingFailed
        }

        let recipe = decodedResponse.recipe.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recipe.isEmpty else {
            throw MealGenAPIError.decodingFailed
        }
        return recipe
    }
}
