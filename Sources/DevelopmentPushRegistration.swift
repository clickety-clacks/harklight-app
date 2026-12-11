import Foundation
import UIKit
import UserNotifications
import AttentionDomain

// The same receiver handles development and distribution builds; the signed app
// target selects the APNs environment. A simulator has no APNs address to hand off.
@MainActor
final class DevelopmentPushRegistration: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let expectedBundleID = "co.clicketyclacks.Harklight"
    private static let statusKey = "harklight.apns.registration.status"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    #if DEBUG && targetEnvironment(simulator)
    /// UI tests on a simulator, which gets no push address from Apple:
    /// `--harklight-test-apns-token <hex>` is handed to the app as if Apple had
    /// issued it, so the app registers it with its Server like a phone does.
    static func registerTestToken() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--harklight-test-apns-token"),
              arguments.indices.contains(index + 1),
              let token = Data(hexString: arguments[index + 1]) else { return }
        storePushAddress(token)
    }
    #endif

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        guard Bundle.main.bundleIdentifier == Self.expectedBundleID else {
            NativeRelayLifecycle.shared.recordPushRegistrationFailure(
                causeCode: "notification_bundle_mismatch")
            clearAddressAndSetStatus("refused")
            return
        }
        Self.storePushAddress(deviceToken)
    }

    private static func storePushAddress(_ deviceToken: Data) {
        do {
            try NativeEnrollmentStore().storeV2APNsToken(deviceToken)
            UserDefaults.standard.set("registered", forKey: Self.statusKey)
            Task { await NativeRelayLifecycle.shared.refreshAfterPushAddressStored() }
        } catch NativeEnrollmentError.emptyAPNsToken {
            NativeRelayLifecycle.shared.recordPushRegistrationFailure(
                causeCode: "notification_empty_token")
            UserDefaults.standard.set("refused", forKey: Self.statusKey)
        } catch {
            NativeRelayLifecycle.shared.recordPushRegistrationFailure(error)
            UserDefaults.standard.set("storage-failed", forKey: Self.statusKey)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        NativeRelayLifecycle.shared.recordPushRegistrationFailure(error)
        clearAddressAndSetStatus("registration-failed")
    }

    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let payload = Self.notificationNavigationPayload(
            actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: userInfo)
        Task { @MainActor in
            let refreshed = await NativeRelayLifecycle.shared.refreshForRemotePush(payload)
            completionHandler(refreshed ? .newData : .noData)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let actionIdentifier = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let navigationPayload = Self.notificationNavigationPayload(
            actionIdentifier: actionIdentifier, userInfo: userInfo)
        Task { @MainActor in
            NativeNotificationRouter.shared.pendingV2Tap = navigationPayload
            // UIKit snapshots the app after this completion; finish on the main thread.
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        // Every push shows as a system notification, whichever account it's
        // for and even while the app is open. A push for the open account also
        // brings its Inbox up to date.
        completionHandler([.banner, .list, .sound])
        let payload = Self.notificationNavigationPayload(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: notification.request.content.userInfo)
        guard let payload else { return }
        Task { @MainActor in
            _ = await NativeRelayLifecycle.shared.refreshV2ForPush(payload)
        }
    }

    /// Keep the system response handoff testable without constructing a
    /// device-owned UNNotificationResponse.
    nonisolated static func notificationNavigationPayload(actionIdentifier: String,
                                                          userInfo: [AnyHashable: Any]) -> JSONValue? {
        // Default opening is navigation only. Dismissal and unsupported actions
        // do not alter navigation, domain state, or notification presentation.
        guard actionIdentifier == UNNotificationDefaultActionIdentifier else { return nil }

        guard let data = try? JSONSerialization.data(withJSONObject: userInfo),
              let payload = try? JSONValue.parse(data) else { return .null }
        return payload
    }

    private func clearAddressAndSetStatus(_ status: String) {
        do {
            try NativeEnrollmentStore().clearV2APNsToken()
            UserDefaults.standard.set(status, forKey: Self.statusKey)
        } catch {
            NativeRelayLifecycle.shared.recordPushRegistrationFailure(error, area: .localStore)
            UserDefaults.standard.set("storage-failed", forKey: Self.statusKey)
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
private extension Data {
    init?(hexString: String) {
        guard hexString.count.isMultiple(of: 2), !hexString.isEmpty else { return nil }
        var bytes = [UInt8]()
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
#endif
