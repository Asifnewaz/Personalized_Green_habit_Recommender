import Foundation

/// Sends the questionnaire to the backend, which ranks the habits with the R service.
@MainActor
final class RemotePlanRecommender: PlanRecommending {
    private let client: APIClient
    private let homeHours: HomeHoursStore

    init(client: APIClient, homeHours: HomeHoursStore) {
        self.client = client
        self.homeHours = homeHours
    }

    func makePlan(from draft: PlanSetupDraft) async throws -> PlanSummary {
        guard let request = ProfileRequestDTO(draft: draft) else {
            throw APIError.problem(status: 422, code: "validation_failed")
        }
        let summary: PlanSummaryDTO = try await client.send(.put, "me/profile", body: request)
        if let userID = client.sessionStore.session?.userID {
            homeHours.save(draft.homeSlots, for: userID)
        }
        client.sessionStore.markProfileSaved()
        return PlanSummary(dto: summary)
    }
}
