import SwiftUI
import UIKit
import AttentionDomain
import HarklightNativeRelay

struct InboxScrollMetrics: Equatable {
    let offsetY: CGFloat
    let distanceToBottom: CGFloat
    let contentFits: Bool
    let pulledPastRefreshThreshold: Bool
}

/// The wash and leading edge that mark an urgent or high-priority row.
struct InboxPriorityRowTreatment: Equatable {
    let washHex: String
    let edgeHex: String

    var washColor: Color { Color(harklightToken: washHex) }
    var edgeColor: Color { Color(harklightToken: edgeHex) }

    static func forLevel(_ level: InboxPriorityDisplay?, colorScheme: ColorScheme)
        -> InboxPriorityRowTreatment? {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        return switch level {
        case .alarm?, .urgent?: Self(washHex: palette.derived.urgentWash, edgeHex: palette.color.coral)
        case .high?: Self(washHex: palette.derived.highWash, edgeHex: palette.color.amber)
        case .low?, nil: nil
        }
    }
}

/// The iPad open row: a fill and a brighter leading bar in the open
/// message's type color, with the row's contents moved in.
struct InboxRowSelectionDecoration {
    static var barWidth: CGFloat { HarklightDesignSystem.shape(.selectionBar) }
    static var contentInset: CGFloat { HarklightDesignSystem.shape(.selectionIndent) }

    let fill: Color
    let bar: Color

    static func forType(_ type: HarklightMessageType, colorScheme: ColorScheme) -> Self {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        return Self(fill: palette.openRowFill(type), bar: palette.openRowBar(type))
    }
}

/// Shared row surface: the urgent or high wash and edge, the iPad open row
/// fill, bar and indent, and the 1 point line under every row.
private struct InboxRowSurface: ViewModifier {
    let priority: InboxPriorityDisplay?
    /// The open message's type when this row is the open one.
    let openType: HarklightMessageType?
    var isReplied = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        let decoration = openType.map { InboxRowSelectionDecoration.forType($0, colorScheme: colorScheme) }
        let treatment = decoration == nil
            ? InboxPriorityRowTreatment.forLevel(priority, colorScheme: colorScheme) : nil
        content
            .padding(.leading, decoration == nil ? 0 : InboxRowSelectionDecoration.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Rows show the page through them; keep the whole row tappable.
            .contentShape(Rectangle())
            .background {
                if let decoration {
                    Rectangle().fill(isReplied ? palette.field : decoration.fill)
                } else if let treatment {
                    Rectangle().fill(isReplied ? palette.field : treatment.washColor)
                }
            }
            .overlay(alignment: .leading) {
                if let decoration {
                    Rectangle().fill(isReplied ? palette.secondary : decoration.bar)
                        .frame(width: InboxRowSelectionDecoration.barWidth)
                        .frame(maxHeight: .infinity)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                } else if let treatment {
                    Rectangle().fill(isReplied ? palette.line : treatment.edgeColor)
                        .frame(width: HarklightDesignSystem.shape(.priorityEdge))
                        .frame(maxHeight: .infinity)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(palette.line)
                    .frame(height: HarklightDesignSystem.shape(.lineWidth))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func inboxRowSurface(priority: InboxPriorityDisplay?,
                                     openType: HarklightMessageType?, isReplied: Bool = false) -> some View {
        modifier(InboxRowSurface(priority: priority, openType: openType, isReplied: isReplied))
    }
}

struct InboxSubmissionProgressMark: View {
    let progress: InboxRowSubmissionProgress
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        switch progress.state {
        case .awaiting:
            ProgressView()
                .controlSize(.small)
                .tint(palette.label)
                .accessibilityLabel("Waiting for a reply")
                .accessibilityIdentifier("inbox-awaiting-reply")
        case let .notSent(detail):
            // The error mark is the indicator; words appear only for a reason.
            if let detail {
                Label(detail, systemImage: "exclamationmark.circle")
                    .labelStyle(.titleAndIcon)
                    .harklightType(.rowTime)
                    .foregroundStyle(palette.coral)
                    .accessibilityIdentifier("inbox-not-sent")
            } else {
                Image(systemName: "exclamationmark.circle")
                    .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowSubmissionFailureSymbolSize), weight: .semibold, relativeTo: .caption)
                    .foregroundStyle(palette.coral)
                    .accessibilityLabel("Did not send")
                    .accessibilityIdentifier("inbox-not-sent")
            }
        }
    }
}

private struct InboxRowMark: View {
    let answered: Bool
    let palette: HarklightDesignSource.Appearance

    @ScaledMetric(relativeTo: .caption) private var accessoryScale: CGFloat = 1

    var body: some View {
        let glyphSize = HarklightDesignSystem.shape(.rowActionGlyphSize) * accessoryScale
        let tileSize = HarklightDesignSystem.shape(.rowActionTileSize) * accessoryScale
        let glyphScale = glyphSize / 24
        Path { path in
            if answered {
                path.move(to: CGPoint(x: 4, y: 12))
                path.addLine(to: CGPoint(x: 9, y: 17))
                path.addLine(to: CGPoint(x: 20, y: 6))
            } else {
                path.move(to: CGPoint(x: 18, y: 4))
                path.addLine(to: CGPoint(x: 18, y: 12))
                path.addLine(to: CGPoint(x: 4, y: 12))
                path.move(to: CGPoint(x: 9, y: 7))
                path.addLine(to: CGPoint(x: 4, y: 12))
                path.addLine(to: CGPoint(x: 9, y: 17))
            }
        }
        .applying(CGAffineTransform(scaleX: glyphScale, y: glyphScale))
        .stroke(Color(harklightToken: answered ? palette.color.secondary : palette.inboxRow.requestInk),
                style: StrokeStyle(lineWidth: HarklightDesignSystem.shape(.rowActionGlyphStroke), lineCap: .round, lineJoin: .round))
        .frame(width: glyphSize, height: glyphSize)
        .frame(width: tileSize, height: tileSize)
        .background(Color(harklightToken: answered ? palette.color.field : palette.inboxRow.requestFill),
                    in: RoundedRectangle(cornerRadius: HarklightDesignSystem.shape(.rowActionTileRadius)))
        .accessibilityHidden(true)
    }
}

/// The one mark for an unseen item: a small dot in the link color that goes
/// away once the item is seen. VoiceOver reads it as "Unseen" in the row.
struct UnseenDot: View {
    var label: Text = Text("Unseen")
    var isReplied = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Circle()
            .fill(isReplied ? HarklightDesignSystem.palette(for: colorScheme).secondary : HarklightDesignSystem.palette(for: colorScheme).link)
            .frame(width: 7, height: 7)
            .accessibilityLabel(label)
            .accessibilityIdentifier("unseen-dot")
    }
}

struct InboxRowContent: View {
    let row: InboxRequestRow
    var selected = false
    var messageTab: InboxMessageTab? = nil
    var setImportanceMark: ((ImportanceMark?) -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var accessoryScale: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    private var isReplied: Bool { messageTab == .replied }
    private var titleColor: Color { isReplied ? palette.secondary : palette.text }

    private var messageType: HarklightMessageType { row.resolvedMessageType }
    private var iconRole: MessageIconRole { row.messageMetadata.iconRole(for: messageType) }

    private var priorityMarkerLevel: InboxPriorityDisplay? { row.prominentPriority }
    private var importanceControl: ImportanceControl? { setImportanceMark == nil ? nil : row.importanceControl }

    /// The title's own column starts after the type symbol, so lines under
    /// the title line up with the title text.
    private var symbolColumn: CGFloat { HarklightDesignSystem.shape(messageTab == nil ? .rowLegacyTypeColumnWidth : .rowTypeColumnWidth) * accessoryScale }
    private var symbolSpacing: CGFloat { HarklightDesignSystem.shape(messageTab == nil ? .rowLegacyTypeColumnGap : .rowTypeColumnGap) }

    @ViewBuilder
    private var leadingAccessories: some View {
        if row.isRetracted {
            Text("Retracted")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(titleColor)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(palette.line, lineWidth: 1))
                .accessibilityIdentifier("inbox-retracted-pill")
        }
        if row.hasDeliveryWarning {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.coral)
                .accessibilityLabel("Response not delivered")
                .accessibilityIdentifier("inbox-response-delivery-warning")
        }
        if row.hasMessageLoadWarning {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.coral)
                .accessibilityLabel("Message could not be loaded and was skipped")
                .accessibilityIdentifier("inbox-message-load-warning")
        }
    }

    @ViewBuilder
    private var titleTrailingStatus: some View {
        let statusSize = HarklightDesignSystem.shape(.rowStatusFrameSize) * accessoryScale
        if let progress = row.submissionProgress {
            InboxSubmissionProgressMark(progress: progress)
        }
        if row.showsUnseenMark {
            // An unread Chat keeps its existing spoken wording.
            UnseenDot(label: row.isUnseenItem && row.chatUnread == true
                      ? Text("Unseen, Unread conversation")
                      : row.isUnseenItem ? Text("Unseen") : Text("Unread conversation"), isReplied: isReplied)
        }
        // Acknowledging is an answer, so it keeps its checkmark; Seen itself has no mark.
        if row.usesAcknowledgement && !row.isProgress &&
            (row.localSeenSelected || row.informationalSeenStatus == .confirmed || row.serverSeen == true) {
            Image(systemName: "checkmark")
                .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowStatusSymbolSize), weight: .semibold, relativeTo: .caption)
                .frame(width: statusSize, height: statusSize)
                .foregroundStyle(isReplied ? palette.secondary : palette.teal)
                .accessibilityLabel("Acknowledged")
        }
    }

    @ViewBuilder
    private var priorityAndDueLine: some View {
        if priorityMarkerLevel != nil || importanceControl != nil || row.duePhrase != nil {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: HarklightDesignSystem.shape(.rowPriorityDueGap)))
                : AnyLayout(HStackLayout(alignment: .top, spacing: HarklightDesignSystem.shape(.rowPriorityDueGap)))
            layout {
                if priorityMarkerLevel != nil || importanceControl != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        if let level = priorityMarkerLevel {
                            HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowPriorityFlagGap)) {
                                Image(systemName: "flag.fill")
                                    .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowPriorityFlagSize), weight: .semibold, relativeTo: .caption)
                                    .accessibilityHidden(true)
                                Text(level.title)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .harklightType(.priorityLine)
                            .foregroundStyle(titleColor)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(level.title))
                            .accessibilityIdentifier("inbox-priority-\(level.rawValue)")
                        }
                        if let importanceControl, let setImportanceMark {
                            if priorityMarkerLevel != nil { Text(verbatim: " · ").foregroundStyle(palette.label) }
                            ImportanceControlText(control: importanceControl, set: setImportanceMark)
                                .foregroundStyle(palette.label)
                        }
                    }
                    .harklightType(.priorityLine)
                    .layoutPriority(1)
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if let duePhrase = row.duePhrase {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowDueTimeGap)) {
                            Text(duePhrase.dayLine)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            Text(duePhrase.timeLine)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        }
                        // Keep this candidate at natural width so compact rows use the stacked fallback.
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(duePhrase.dayLine)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(duePhrase.timeLine)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .harklightType(.rowTime)
                    .foregroundStyle(palette.label)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(duePhrase.accessibilityLabel))
                    .accessibilityIdentifier("inbox-due-phrase")
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.rowStackSpacing)) {
            HStack(spacing: HarklightDesignSystem.shape(.rowBylineGap)) {
                Text(row.displayInitials)
                    .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowInitialsTextSize), weight: .regular, relativeTo: .caption)
                    .foregroundStyle(palette.label)
                    .frame(width: HarklightDesignSystem.shape(.rowInitials) * accessoryScale,
                           height: HarklightDesignSystem.shape(.rowInitials) * accessoryScale)
                    .background(palette.field, in: Circle())
                    .overlay(Circle().strokeBorder(palette.line, lineWidth: 1))
                    .accessibilityHidden(true)
                let bylineLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: HarklightDesignSystem.shape(.rowBylineGap)))
                bylineLayout {
                    Text(verbatim: row.senderLine)
                        .harklightType(messageTab == nil ? .rowSender : .rowByline)
                        .foregroundStyle(palette.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: HarklightDesignSystem.shape(.rowTimeMinimumGap))
                    }
                    if let createdAt = row.createdAt {
                        Text(InboxFriendlyDate.label(for: createdAt))
                            .harklightType(.rowTime)
                            .monospacedDigit()
                            .foregroundStyle(palette.label)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: symbolSpacing) {
                HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowLeadingAccessoryGap)) {
                    leadingAccessories
                    if let messageTab, messageTab == .replied || iconRole == .request {
                        InboxRowMark(answered: messageTab == .replied, palette: palette)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + HarklightDesignSystem.shape(.rowTypeBaselineOffset) }
                    } else {
                        Image(systemName: iconRole.token.sfSymbol)
                            .harklightScaledSystemFont(size: HarklightDesignSystem.shape(.rowTypeSymbolSize), weight: .regular, relativeTo: .caption)
                            .foregroundStyle(isReplied ? palette.secondary : palette.typeColor(messageType))
                            .frame(width: messageTab == nil ? nil : symbolColumn)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + HarklightDesignSystem.shape(.rowTypeBaselineOffset) }
                            .accessibilityHidden(true)
                    }
                }
                .frame(minWidth: messageTab == nil ? symbolColumn - symbolSpacing : symbolColumn, alignment: .leading)
                VStack(alignment: .leading, spacing: HarklightDesignSystem.shape(.rowContentSpacing)) {
                    HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.rowTitleStatusGap)) {
                        let title = Text(MessageMarkdown.title(row.title))
                        title
                            .harklightType(messageTab == nil ? .rowTitle : .inboxMessageTitle, scalesWithMessageText: true)
                            .foregroundStyle(titleColor)
                            .tint(titleColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(row.messageMetadata.accessibilityTitle(title))
                        titleTrailingStatus
                    }
                    priorityAndDueLine
                    if let bodyText = row.bodyText, !bodyText.isEmpty {
                        Text(MessageMarkdown.attributed(bodyText))
                            .harklightType(.rowBody, scalesWithMessageText: true)
                            .foregroundStyle(palette.secondary)
                            .tint(palette.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .truncationMode(.tail)
                    }
                    if let reason = row.orderingReason {
                        Text(reason)
                            .harklightType(.newStatus)
                            .foregroundStyle(palette.label)
                            .accessibilityIdentifier("inbox-ordering-reason")
                    }
                    if let defaultAnswerStatus = row.defaultAnswerStatus {
                        Text(defaultAnswerStatus).harklightType(.newStatus).foregroundStyle(palette.label)
                            .accessibilityIdentifier("inbox-default-answer-status")
                    } else if !row.isResolved && !row.visibleStatus.isEmpty {
                        Text(row.visibleStatus).harklightType(.newStatus).foregroundStyle(palette.label)
                    }
                    if let localStatus = row.localStatus {
                        Text(localStatus).harklightType(.newStatus).foregroundStyle(palette.label)
                    }
                }
            }
        }
        .padding(.horizontal, HarklightDesignSystem.shape(.rowHorizontalPadding))
        .padding(.vertical, HarklightDesignSystem.shape(.rowVerticalPadding))
        .foregroundStyle(titleColor)
        .inboxRowSurface(priority: priorityMarkerLevel,
                         openType: selected ? messageType : nil, isReplied: isReplied)
        .accessibilityElement(children: .combine)
    }
}

extension InboxRequestRow {
    var displayInitials: String {
        if !initials.isEmpty { return initials }
        let words = senderLabel
            .split(whereSeparator: { !$0.isLetter })
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}
