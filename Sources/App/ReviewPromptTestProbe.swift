#if DEBUG
import AttentionDomain
import Foundation
import Observation
import SwiftUI

/// E2E-only stand-in for the App Store review sheet, which a simulator does
/// not reliably draw. With `--harklight-test-real-sign-in` and
/// `HARKLIGHT_TEST_REVIEW_PROMPT_PROBE=1`, each launch starts with no answers
/// counted and no version prompted, and the point where the app would call
/// `requestReview()` is counted instead. Everything that decides whether to
/// ask stays the shipping code.
@MainActor @Observable
final class ReviewPromptTestProbe {
    static let shared = ReviewPromptTestProbe()
    static let answeredRequestsKey = "appReview.answeredRequests"
    static let lastPromptedVersionKey = "appReview.lastPromptedVersion"

    @ObservationIgnored let enabled = ProcessInfo.processInfo.arguments.contains("--harklight-test-real-sign-in") &&
        ProcessInfo.processInfo.environment["HARKLIGHT_TEST_REVIEW_PROMPT_PROBE"] == "1"
    private(set) var requests = 0
    private(set) var answers = 0

    /// Called once at launch, before any answer can be counted.
    func resetIfEnabled() {
        guard enabled else { return }
        UserDefaults.standard.removeObject(forKey: Self.answeredRequestsKey)
        UserDefaults.standard.removeObject(forKey: Self.lastPromptedVersionKey)
        requests = 0
        answers = 0
    }

    /// Returns true when the probe took the place of the system prompt.
    func recordRequest() -> Bool {
        guard enabled else { return false }
        requests += 1
        return true
    }

    func refreshAnswers() {
        guard enabled else { return }
        answers = (UserDefaults.standard.data(forKey: Self.answeredRequestsKey).flatMap {
            try? PropertyListDecoder().decode(Set<RequestKey>.self, from: $0)
        })?.count ?? 0
    }
}

extension View {
    @ViewBuilder
    func reviewPromptTestProbe() -> some View {
        if ReviewPromptTestProbe.shared.enabled {
            overlay(alignment: .topLeading) {
                UIDiagnosticsProbe(identifier: "review-prompt-probe",
                    summary: "answers=\(ReviewPromptTestProbe.shared.answers);requests=\(ReviewPromptTestProbe.shared.requests)")
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                ReviewPromptTestProbe.shared.refreshAnswers()
            }
        } else {
            self
        }
    }
}
#endif
