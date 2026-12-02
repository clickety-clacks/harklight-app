import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

extension ConversationThread {
    var sharedAnswerStatusText: String? {
        guard shared != nil, let answerSpeaker else { return nil }
        let name = answerSpeaker.displayName.rawValue
        return String(localized: "Answered by \(name)")
    }
}

struct LiveLifecycleTitle {
    let label: LocalizedStringResource

    init(_ status: AppLifecycleStatus) {
        switch status {
        case .open: label = "Open"
        case .pending: label = "Pending"
        case .answered: label = "Answered"
        case .noComment: label = "No comment"
        case .cleared: label = "Cleared"
        case .expired: label = "Expired"
        case .superseded: label = "Superseded"
        }
    }
}

@MainActor
struct NativeSignedInDevicesView: View {
    let launch: NativeAppLaunch
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [NativeSignInAPI.Device] = []
    @State private var failed = false
    @State private var pendingRemoval: NativeSignInAPI.Device?

    var body: some View {
        NavigationStack {
            List {
                ForEach(devices) { device in
                    HStack {
                        Text(device.label)
                        Spacer()
                        if device.current {
                            Text("This device").foregroundStyle(.secondary)
                        } else {
                            Button("Remove", role: .destructive) { pendingRemoval = device }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                if failed { Button("Couldn’t load devices. Retry") { Task { await reload() } } }
            }
            .navigationTitle("Devices")
            .toolbar { Button("Done") { dismiss() } }
            .task { await reload() }
            .alert("Remove device?", isPresented: Binding(
                get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                presenting: pendingRemoval) { device in
                    Button("Remove", role: .destructive) {
                        Task { await remove(device) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { device in Text(device.label) }
        }
    }

    private func remove(_ device: NativeSignInAPI.Device) async {
        do {
            try await launch.removeSignedInDevice(device.id)
            await reload()
        } catch { failed = true }
    }

    private func reload() async {
        do {
            devices = try await launch.signedInDevices()
            failed = false
        } catch { failed = true }
    }
}
