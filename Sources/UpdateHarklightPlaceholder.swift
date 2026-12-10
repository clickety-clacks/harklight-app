import StoreKit
import SwiftUI

/// What the app shows in place of a message type, answer format or
/// conversation entry that came after this build, with a link to where the
/// build was installed from.
enum UpdateHarklight {
    static let message = String(localized: "Can't show this message. Please update Harklight.")
    static let appStoreURL = URL(string: "https://apps.apple.com/app/id6824601996")!
    /// The Harklight Public Beta group's join link; it opens TestFlight.
    static let testFlightURL = URL(string: "https://testflight.apple.com/join/3Wqg8g11")!

    /// A TestFlight build's App Store transaction is in the sandbox.
    static let installedFromTestFlight = Task<Bool, Never> {
        guard let result = try? await AppTransaction.shared else { return false }
        switch result {
        case let .verified(transaction), let .unverified(transaction, _):
            return transaction.environment == .sandbox
        }
    }
}

struct UpdateHarklightPlaceholder<Secondary: ShapeStyle>: View {
    let secondaryTextColor: Secondary
    @State private var fromTestFlight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(UpdateHarklight.message)
                .font(.callout)
                .foregroundStyle(secondaryTextColor)
                .accessibilityIdentifier("update-harklight-placeholder")
            Link(fromTestFlight ? "Open TestFlight" : "Open the App Store",
                 destination: fromTestFlight ? UpdateHarklight.testFlightURL : UpdateHarklight.appStoreURL)
                .font(.callout)
                .accessibilityIdentifier("update-harklight-link")
        }
        .task { fromTestFlight = await UpdateHarklight.installedFromTestFlight.value }
    }
}
