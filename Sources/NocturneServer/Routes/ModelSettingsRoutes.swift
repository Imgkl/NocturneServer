import Foundation
import Hummingbird

/// What the AI may spend, and how much is known about each film.
struct ModelSettingsRoutes: Sendable {
    let settings: SettingsStore
    let budget: BudgetGuard
    let coverage: EnrichCoverageJob

    struct Spending: Codable {
        let monthly_budget_usd: Double?
        let budget_spent_usd: Double
        /// Let the AI search the web for films without a story on Wikipedia.
        let model_fallback: Bool
        /// Films by where their story comes from.
        let enrichment: [String: Int]
    }
    struct UpdateBody: Codable {
        let monthly_budget_usd: Double?
        let model_fallback: Bool?
    }

    func addRoutes(to api: RouterGroup<BasicRequestContext>) {
        let group = api.group("settings")
        group.get("models") { _, _ in try jsonResponse(try await self.current()) }
        group.post("models") { request, context in
            let body = try await request.decode(as: UpdateBody.self, context: context)
            if let cap = body.monthly_budget_usd {
                guard cap >= 0 else { throw HTTPError(.badRequest, message: "The monthly limit cannot be negative") }
                try await self.settings.set(BudgetGuard.settingKey, String(cap))
            }
            if let fallback = body.model_fallback {
                try await self.settings.set(FallbackSynopsisService.enabledSetting, fallback ? "on" : "off")
            }
            return try jsonResponse(try await self.current())
        }
    }

    private func current() async throws -> Spending {
        Spending(
            monthly_budget_usd: try await budget.cap(), budget_spent_usd: try await budget.monthToDateSpend(),
            model_fallback: (try await settings.get(FallbackSynopsisService.enabledSetting))?.lowercased() == "on",
            enrichment: try await coverage.summary())
    }
}
