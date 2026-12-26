import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

struct InboxResponseState {
    let serverReportedFinalResponse: Bool
    let hasUnconfirmedOutcome: Bool
    let receiptStatus: InboxResponseReceiptStatus?
    let hasUserAction: Bool

    init(_ request: PresentedRequest) {
        let final = request.lifecycleStatus == .answered || request.lifecycleStatus == .noComment
        let ownOutcome = request.receiptFacts?.ownOutcome
        serverReportedFinalResponse = request.inboxStateIsCurrent && final
        hasUnconfirmedOutcome = request.intentReceipt != nil && ownOutcome == .unconfirmed &&
            request.lifecycleStatus != .pending

        if request.answerNotDelivered {
            receiptStatus = .failed
        } else if serverReportedFinalResponse {
            // A final server answer settles routing, but only an accepted receipt confirms our send.
            receiptStatus = ownOutcome == .accepted ? .pendingOrAccepted : nil
        } else if hasUnconfirmedOutcome {
            receiptStatus = .failed
        } else {
            receiptStatus = switch request.intentReceipt?.localState {
            case .durable, .queuedForRelay, .accepted: .pendingOrAccepted
            case .refusedByRetraction, .refusedClosed, .refusedNotFound, .terminalUnconfirmed,
                 .notDelivered, .unsupported, .repairRequired: .failed
            case nil: nil
            }
        }
        hasUserAction = receiptStatus == .pendingOrAccepted || final
    }
}

extension LocalIntentState {
    var inboxStatusText: String? {
        switch self {
        case .durable, .queuedForRelay: nil
        case .accepted: "Answer accepted"
        case .refusedByRetraction: "This message was retracted."
        case .terminalUnconfirmed: "Submission unconfirmed · saved draft retained"
        case .notDelivered: "Answer not delivered"
        case .refusedClosed: "This message was closed."
        case .refusedNotFound: "This request is no longer available"
        case .unsupported: "No comment was not accepted"
        case .repairRequired: "Answer needs recovery"
        }
    }
}

struct InboxRequestRow: Identifiable {
    let key: RequestKey
    var requestRevision: UInt64 = 1
    let title: String
    let sender: String
    let status: String
    var senderDisplayName: String? = nil
    /// The proven connection the message came through; nil from older Servers.
    var senderVia: APIVia? = nil
    var bodyText: String? = nil
    var symbol: String = "envelope"
    var isResolved = false
    var createdAt: Date? = nil
    var isLocalExample = false
    var localStatus: String? = nil
    var informationalSeenStatus: InformationalSeenStatus? = nil
    var declaredMessageType: MessageTypeValue? = nil
    var declaredMessageKind: MessageKindValue? = nil
    var progress: MessageProgress? = nil
    var progressDismissed = false
    /// From Servers with progress_reminders; otherwise the due time defaults
    /// to one day after the latest update.
    var progressNextUpdateDueAt: Date? = nil
    var progressUpdatedAt: Date? = nil
    var canDismissProgress = false
    var canMarkSeen = false
    var canNoComment = false
    var noCommentUnavailable = false
    var localSeenSelected = false
    var hasUserAction = false
    var inboxStateIsCurrent = false
    var hasFinalServerAnswer = false
    var hasFailedResponse = false
    /// List-only visibility for an operation saved to the outbox. Details
    /// continue to show its existing pending or delivery status.
    var hidesDuringInboxSubmission = false
    var hasDeliveryWarning = false
    var hasMessageLoadWarning = false
    var isRetracted = false
    var chatUnread: Bool? = nil
    var sharedUnreadChatCount: Int? = nil
    var isSharedAnswerSettled = false
    var sharedRequestCanAnswer: Bool?
    var initials: String = ""
    var emphasis: InboxRowEmphasis = .standard
    var messageType: HarklightMessageType? = nil
    /// A prompt or answer the person sent from this message that is still
    /// waiting on the agent, or that definitively failed to send. Supplied
    /// by the send queue; nil when nothing is outstanding.
    var submissionProgress: InboxRowSubmissionProgress? = nil
    var tier: InboxAttentionTier = .middle
    var isAlarm = false
    var inboxPriority: InboxMessagePriority? = nil
    var inboxScore: Double? = nil
    var inboxReplyPriorities: [UInt64: InboxMessagePriority] = [:]
    var inboxReplyScores: [UInt64: Double] = [:]
    /// The explicit thread name supplied by the server.
    var threadName: ExactText? = nil
    var threadAsk: ExactText? = nil
    var duePhrase: InboxDuePhrase.Presentation? = nil
    var orderingReason: String? = nil
    var defaultAnswerStatus: String? = nil
    var serverPostedAt: Date? = nil
    var postedAt: Date? { serverPostedAt ?? createdAt }
    var serverSeen: Bool? = nil
    /// Seen (viewed) at this revision. Nil when the Server has no Seen
    /// state, and for shared messages.
    var viewed: Bool? = nil
    var usesAcknowledgement = false
    var usesSharedSeenFlag = false
    var seenHasEnded = false
    var seenFlagPending = false
    var seenFlagFailed = false
    var fyiGroupingEnabled = true
    var fyiAnsweredOtherwise = false
    var isSuperseded = false
    var canRetrySeen = false
    var progressIsFinished = false
    var canAnswerProgressSeen = false
    var fyiPriority: InboxMessagePriority? = nil
    var fyiPriorityScore: Double? = nil
    /// Not answered and not closed, as the Server last said.
    var isOpen = false
    /// The Server takes importance marks from this account on this message.
    var canMarkImportance = false
    var importanceMark: ImportanceMark? = nil
    var id: RequestKey { key }

    /// An open message still waiting for the person; Progress never waits.
    var isWaiting: Bool {
        isOpen && !isProgress && !isRetracted && !isSuperseded && !hidesDuringInboxSubmission && !belongsToReplied
    }

    /// The level whose mark the row carries: High, Urgent or an alarm.
    var prominentPriority: InboxPriorityDisplay? {
        guard let level = InboxPriorityDisplay.forEntry(score: inboxScore, priority: inboxPriority, isAlarm: isAlarm),
              level != .low else { return nil }
        return level
    }

    /// What the message's row offers: Not pressing beside a High or Urgent
    /// mark, or the mark the message already carries.
    var importanceControl: ImportanceControl? {
        guard canMarkImportance, isWaiting else { return nil }
        if let importanceMark { return .marked(importanceMark) }
        return prominentPriority == .high || prominentPriority == .urgent ? .offer(.notPressing) : nil
    }

    var isFYI: Bool {
        declaredMessageType == .fyi ||
            (declaredMessageType == nil && informationalSeenStatus != nil)
    }

    var isProgress: Bool { declaredMessageType == .progress }

    var progressTab: InboxMessageTab? {
        guard isProgress, progress != nil, !progressDismissed, !isRetracted else { return nil }
        if isSuperseded { return .inbox }
        let finishedAndSeen = progressIsFinished &&
            (serverSeen == true || informationalSeenStatus == .confirmed)
        return isResolved || seenHasEnded || finishedAndSeen || isSharedAnswerSettled ? .replied : .inbox
    }

    var canMarkViewed: Bool { viewed == false && !isRetracted }
    var isUnseenFYI: Bool { isFYI && (viewed == nil ? isUnseen : canMarkViewed) }
    var isUnseenProgress: Bool {
        isProgress && !isRetracted && (viewed.map { !$0 } ?? (serverSeen != true && isUnseen))
    }

    /// Whether the row carries the unseen dot: an item not yet Seen, or one
    /// with an unread Chat reply. A Seen item carries no mark.
    var showsUnseenMark: Bool { chatUnread == true || isUnseenItem }

    /// Not yet Seen, by the same rules the counts use.
    var isUnseenItem: Bool {
        guard !isRetracted else { return false }
        if isProgress { return isUnseenProgress }
        if isFYI { return isUnseenFYI }
        return viewed == false
    }

    private var isUnseen: Bool {
        guard !isRetracted, !localSeenSelected else { return false }
        if let informationalSeenStatus {
            return informationalSeenStatus == .available || informationalSeenStatus == .pending
        }
        return serverSeen != true
    }

    var isActiveFYI: Bool {
        isFYI && !seenHasEnded && !isRepliedFYI && (isSeenPending || isUnseen)
    }

    var isRepliedFYI: Bool {
        guard isFYI, fyiGroupingEnabled, !isRetracted, !isSuperseded, !fyiAnsweredOtherwise else {
            return false
        }
        if informationalSeenStatus == .confirmed { return true }
        return !isSeenPending && serverSeen == true && informationalSeenStatus == nil
    }

    func isBundledFYI(in tab: InboxMessageTab) -> Bool {
        guard isFYI else { return false }
        switch tab {
        case .inbox: return isActiveFYI || isRepliedFYI || (seenHasEnded && belongsToReplied)
        case .replied: return isRepliedFYI
        }
    }

    var isSeenPending: Bool {
        informationalSeenStatus == .pending || (seenFlagPending && serverSeen != true)
    }

    var seenSubmissionMark: SubmissionStatusMark.State? {
        if hasFailedResponse || seenFlagFailed { return .failed }
        if isSeenPending { return .sending }
        if informationalSeenStatus == .confirmed || serverSeen == true { return .sent }
        return nil
    }

    var isWaitingForSeen: Bool { isSeenPending && (!hasFailedResponse || canRetrySeen) }

    var isSettledFYI: Bool { isFYI && !isActiveFYI }

    var usesSeenFlag: Bool {
        usesSharedSeenFlag || informationalSeenStatus == nil ||
            (isProgress && !seenHasEnded && !progressIsFinished)
    }

    var fyiSeenAction: MessageSeenAction? {
        guard isFYI else { return nil }
        return explicitSeenAction(isUnseen: isUnseen, canAnswer: canMarkSeen)
    }

    var progressSeenAction: MessageSeenAction? {
        guard !usesAcknowledgement else { return nil }
        return explicitSeenAction(isUnseen: isUnseenProgress, canAnswer: canAnswerProgressSeen)
    }

    private func explicitSeenAction(isUnseen: Bool, canAnswer: Bool) -> MessageSeenAction? {
        guard !seenHasEnded, isUnseen, !isSeenPending else { return nil }
        if usesSeenFlag { return canSetSeenFlag ? .seenFlag : nil }
        return canAnswer ? .answer : nil
    }

    var canMarkFYISeen: Bool { fyiSeenAction != nil }
    var canSetSeenFlag = false

    func fyiRowActions(isLive: Bool, isReplied: Bool) -> [InboxRowAction] {
        guard isLive, isFYI, !isRetracted else { return [] }
        return seenRowActions(fyiSeenAction, isReplied: isReplied)
    }

    func progressRowActions(isLive: Bool, isReplied: Bool) -> [InboxRowAction] {
        guard isLive, isProgress, !isRetracted, !progressDismissed else { return [] }
        let dismiss: [InboxRowAction] = canDismissProgress ? [.dismissProgress] : []
        return !usesAcknowledgement ? dismiss + seenRowActions(progressSeenAction, isReplied: isReplied) : dismiss
    }

    private func seenRowActions(_ action: MessageSeenAction?, isReplied: Bool) -> [InboxRowAction] {
        guard !isReplied, !seenHasEnded else { return [] }
        if action != nil { return [.seen] }
        if isWaitingForSeen, canRetrySeen { return [.retrySeen] }
        return []
    }

    var visibleStatus: String {
        status.components(separatedBy: " · ")
            .filter { $0 != "Open" }
            .joined(separator: " · ")
    }

    var senderLabel: String {
        InboxSenderDisplay.label(displayName: senderDisplayName, senderID: sender)
    }

    /// The sender label followed by the connection the message came through.
    var senderLine: String { SenderLine.text(label: senderLabel, via: senderVia) }

    /// Same sender display name and via, so a shared FYI card can show the sender once.
    func hasSameSender(as other: InboxRequestRow) -> Bool {
        senderLabel == other.senderLabel && senderVia == other.senderVia
    }

    /// Chat-reply rows: the item's connection is the origin connection that
    /// authors its replies, so they show the parent's sender line. Without a
    /// parent row, the sender label alone.
    static func replySenderLine(parent: InboxRequestRow?, senderID: String) -> String {
        parent?.senderLine ?? senderID
    }

    var resolvedMessageType: HarklightMessageType {
        if let messageType { return messageType }
        return HarklightMessageType(declaredType: declaredMessageType, kind: declaredMessageKind,
                                    hasSeenDescriptor: informationalSeenStatus != nil)
    }

    var messageMetadata: MessageMetadataPresentation {
        MessageMetadataPresentation(declaredType: declaredMessageType, kind: declaredMessageKind,
                                    hasSeenDescriptor: informationalSeenStatus != nil)
    }

    /// Replied also shows in-flight submissions. A thread only gathers
    /// after every member has a final answer or acknowledgment.
    var isCompletedThreadMember: Bool {
        guard inboxStateIsCurrent, !isRetracted, !isSuperseded, !progressDismissed,
              !hasFailedResponse, !isSeenPending, !seenFlagFailed else { return false }
        if hasFinalServerAnswer { return true }
        let acknowledged = informationalSeenStatus == .confirmed ||
            (serverSeen == true && informationalSeenStatus == nil)
        return acknowledged && (isFYI || (isProgress && progressIsFinished))
    }

    var belongsToReplied: Bool {
        if isSharedAnswerSettled { return true }
        if isRepliedFYI { return true }
        if fyiGroupingEnabled && isActiveFYI { return false }
        // A failed delivery returns a response-marked row to Inbox, even if its
        // previous Seen state was still reported as pending.
        guard !hasFailedResponse else { return false }
        return hasUserAction || localSeenSelected || informationalSeenStatus == .pending ||
            informationalSeenStatus == .confirmed
    }
}

enum InboxRowEmphasis {
    case standard, error, warning, completed
}

enum InboxAttentionTier: Equatable {
    case top, middle, low
}

enum InboxFriendlyDate {
    static func label(for date: Date, now: Date = .now,
                      calendar: Calendar = .current, locale: Locale = .current) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? Int.max
        let formatters = cache.value(calendar: calendar, locale: locale)
        switch daysAgo {
        case 0: return formatters.time.string(from: date)
        case 1: return String(localized: "Yesterday")
        case 2...6: return formatters.weekday.string(from: date)
        default: return formatters.shortDate.string(from: date)
        }
    }

    /// An open message's day and time, such as "Today, 9:12 AM".
    static func detailLabel(for date: Date, now: Date = .now,
                            calendar: Calendar = .current, locale: Locale = .current) -> String {
        DetailFormatter(now: now, calendar: calendar, locale: locale).label(for: date)
    }

    struct DetailFormatter {
        let calendar: Calendar
        let locale: Locale
        let today: Date
        private let formatters: Formatters

        init(now: Date, calendar: Calendar, locale: Locale) {
            self.calendar = calendar
            self.locale = locale
            today = calendar.startOfDay(for: now)
            formatters = cache.value(calendar: calendar, locale: locale)
        }

        func label(for date: Date) -> String {
            let day = calendar.startOfDay(for: date)
            let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? Int.max
            let dayText: String
            switch daysAgo {
            case 0: dayText = String(localized: "Today", locale: locale)
            case 1: dayText = String(localized: "Yesterday", locale: locale)
            case 2...6: dayText = formatters.weekday.string(from: date)
            default: dayText = formatters.mediumDate.string(from: date)
            }
            let timeText = formatters.time.string(from: date)
            return String(localized: "\(dayText), \(timeText)", locale: locale)
        }
    }

    /// Formatters are configured once and never mutated after publication.
    private final class Formatters: @unchecked Sendable {
        let time: DateFormatter
        let weekday: DateFormatter
        let shortDate: DateFormatter
        let mediumDate: DateFormatter

        init(calendar: Calendar, locale: Locale) {
            func make() -> DateFormatter {
                let value = DateFormatter()
                value.locale = locale
                value.calendar = calendar
                value.timeZone = calendar.timeZone
                return value
            }
            time = make()
            time.timeStyle = .short
            weekday = make()
            weekday.setLocalizedDateFormatFromTemplate("EEEE")
            shortDate = make()
            shortDate.dateStyle = .short
            mediumDate = make()
            mediumDate.dateStyle = .medium
        }
    }

    private final class FormatterCache: @unchecked Sendable {
        private struct Key: Hashable {
            let calendar: Calendar
            let locale: Locale
        }
        private let lock = NSLock()
        private var values: [Key: Formatters] = [:]

        func value(calendar: Calendar, locale: Locale) -> Formatters {
            lock.lock()
            defer { lock.unlock() }
            let key = Key(calendar: calendar, locale: locale)
            if let cached = values[key] { return cached }
            let value = Formatters(calendar: calendar, locale: locale)
            if values.count >= 16 { values.removeAll(keepingCapacity: true) }
            values[key] = value
            return value
        }
    }

    private static let cache = FormatterCache()

}

enum InboxSenderDisplay {
    /// The sender label is a friendly name shown exactly as sent, older
    /// `app:x/y` labels included; it is never parsed or reformatted.
    static func label(displayName: String?, senderID: String) -> String {
        displayName ?? senderID
    }
}
