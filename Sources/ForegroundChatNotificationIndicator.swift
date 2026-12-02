import SwiftUI

@MainActor
struct ForegroundChatNotificationIndicatorView: View {
    let title: String
    let message: String
    let maximumContentHeight: CGFloat
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ViewThatFits(in: .vertical) {
                ForegroundChatNotificationOpenButton(title: title, message: message, open: open)
                    .modifier(NotificationSwipeDismiss(dismiss: dismiss))
                ScrollView {
                    ForegroundChatNotificationOpenButton(title: title, message: message, open: open)
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("foreground-chat-notification-scroll")
            }
            .frame(maxHeight: maximumContentHeight)
            .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Dismiss notification")
            .accessibilityIdentifier("foreground-chat-notification-dismiss")
            .modifier(NotificationSwipeDismiss(dismiss: dismiss))
        }
        .buttonStyle(.plain)
        .padding(12)
        .foregroundStyle(.hkText)
        .background(.hkPanel, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.hkLine, lineWidth: 1))
        .accessibilityAction(.escape) { dismiss() }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("foreground-chat-notification-banner")
    }
}

private struct ForegroundChatNotificationOpenButton: View {
    let title: String
    let message: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            ForegroundChatNotificationContent(title: title, message: message)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Chat reply. \(title). \(message)")
        .accessibilityIdentifier("foreground-chat-notification")
    }
}

private struct NotificationSwipeDismiss: ViewModifier {
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.translation.height < -30,
               abs(value.translation.height) > abs(value.translation.width) { dismiss() }
        })
    }
}

private struct ForegroundChatNotificationContent: View {
    let title: String
    let message: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.headline)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title.isEmpty ? "New chat reply" : title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("foreground-chat-notification-title")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !message.isEmpty {
                    Text(message)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Places the banner above the current presentation, including its navigation
/// bar. Every sheet root uses this same layer so a sheet cannot cover it.
@MainActor
struct ForegroundChatNotificationLayer: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(NativeAppLaunch.self) private var launch: NativeAppLaunch?

    var includeAppLaunch = true
    var testRouter: NativeNotificationRouter? = nil
    var testOpen: (() -> Void)? = nil

    func body(content: Content) -> some View {
        let router = testRouter ?? (includeAppLaunch ? launch?.notificationRouter : nil)
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if scenePhase == .active,
                   let indicator = router?.foregroundChatIndicator {
                    ForegroundChatNotificationIndicatorView(title: indicator.title, message: indicator.body,
                        // Keep at least half the presentation available below the banner.
                        maximumContentHeight: max(44, geometry.size.height / 2 - 34),
                        open: {
                            if let testOpen {
                                testOpen()
                            } else if includeAppLaunch, let launch {
                                Task { await launch.openForegroundChatIndicator(id: indicator.id) }
                            }
                        }, dismiss: { router?.dismissForegroundChatIndicator(id: indicator.id) })
                    // A replacement notification starts at its title, without resetting the presentation.
                    .id(indicator.id)
                }
                content
            }
        }
    }
}

extension View {
    @MainActor
    func foregroundChatNotificationLayer(
        includeAppLaunch: Bool = true,
        testRouter: NativeNotificationRouter? = nil,
        testOpen: (() -> Void)? = nil
    ) -> some View {
        modifier(ForegroundChatNotificationLayer(includeAppLaunch: includeAppLaunch,
                                                 testRouter: testRouter, testOpen: testOpen))
    }
}
