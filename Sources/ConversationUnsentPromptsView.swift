import AttentionDomain
import SwiftUI

struct ConversationUnsentPromptsView: View {
    let prompts: [UnsentConversationPrompt]
    let titleForRequest: (RequestKey) -> String
    let select: (UnsentConversationPrompt) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(prompts, id: \.self) { prompt in
                Button { select(prompt) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(titleForRequest(prompt.binding.request)).font(.headline)
                        if let timestamp = prompt.timestamp {
                            Text(timestamp, format: .dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(prompt.text.rawValue)
                    }
                }
                .accessibilityIdentifier("unsent-prompt-row")
            }
            .navigationTitle("Unsent prompts")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
