import AttentionDomain
import HarklightNativeRelay
import Observation
import SwiftUI
import UIKit

/// Shared message identity parts for detail headings and FYI list rows.
struct MessageHeading: View {
    struct Detail {
        let itemID: ExactText?
        let onOpenDetails: () -> Void
    }

    let sender: String?
    var initials = ""
    let title: String
    var createdAt: Date? = nil
    var messageType: HarklightMessageType = .request
    var metadata = MessageMetadataPresentation()
    var inFYIList = false
    var isRepliedFYI = false
    /// An FYI on a shared thread card shows its type tint behind its icon.
    var showsTypeBadge = false
    /// False on a shared FYI card when the item above has the same sender:
    /// the title row carries the timestamp and the sender isn't repeated.
    var showsSender = true
    var detail: Detail? = nil
    @ScaledMetric(relativeTo: .caption) private var badgeScale: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme

    private var palette: HarklightDesignSource.Appearance {
        HarklightDesignSystem.palette(for: colorScheme)
    }

    private var senderLine: String? {
        if inFYIList { return sender }
        let parts = [sender, createdAt.map { InboxFriendlyDate.detailLabel(for: $0) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var bylineIdentity: some View {
        HStack(spacing: inFYIList ? HarklightDesignSystem.shape(.fyiListBylineGap) : 10) {
            if !initials.isEmpty {
                let badgeSize = HarklightDesignSystem.shape(inFYIList ? .rowInitials : .messageInitials) * badgeScale
                Text(initials)
                    .harklightScaledSystemFont(size: inFYIList ? HarklightDesignSystem.shape(.fyiListInitialsTextSize) : 12, weight: inFYIList ? .medium : .regular, relativeTo: .caption)
                    .foregroundStyle(palette.label)
                    .frame(width: badgeSize, height: badgeSize)
                    .background(palette.field, in: Circle())
                    .overlay(Circle().strokeBorder(palette.line, lineWidth: 1))
                    .accessibilityHidden(true)
            }
            if let senderLine {
                Text(verbatim: senderLine)
                    .harklightType(inFYIList ? .rowByline : .messageSender)
                    .foregroundStyle(palette.secondary)
                    .accessibilityIdentifier("message-sender-byline")
            }
        }
    }

    private var titleText: Text { Text(MessageMarkdown.title(title)) }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: inFYIList ? HarklightDesignSystem.shape(.fyiListTitleSymbolGap) : 14) {
            Image(systemName: metadata.iconRole(for: messageType).token.sfSymbol)
                .harklightScaledSystemFont(size: inFYIList ? HarklightDesignSystem.shape(.fyiListTitleSymbolSize) : 22, weight: .medium, relativeTo: .headline)
                .foregroundStyle(isRepliedFYI ? palette.secondary : palette.typeColor(messageType))
                .padding(showsTypeBadge ? 3 : 0)
                .background {
                    if showsTypeBadge {
                        RoundedRectangle(cornerRadius: 5).fill(palette.typeTint(messageType))
                    }
                }
                .accessibilityHidden(true)
            titleText
                .harklightType(inFYIList ? .inboxMessageTitle : .messageTitle, scalesWithMessageText: true)
                .foregroundStyle(isRepliedFYI ? palette.secondary : palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(metadata.accessibilityTitle(titleText))
        }
    }

    var body: some View {
        if let detail {
            VStack(alignment: .leading, spacing: 4) {
                Button(action: detail.onOpenDetails) {
                    titleLine
                }
                .buttonStyle(.plain)
                .accessibilityLabel(metadata.accessibilityTitle(titleText))
                .accessibilityIdentifier("request-heading")
                .accessibilityHint("Open request details")

                if let itemID = detail.itemID {
                    MessageIDByline(identity: bylineIdentity, itemID: itemID)
                        .id(itemID)
                } else {
                    bylineIdentity
                }
            }
        } else if !showsSender {
            HStack(alignment: .firstTextBaseline, spacing: HarklightDesignSystem.shape(.fyiListBylineGap)) {
                titleLine
                Spacer(minLength: 0)
                if let createdAt {
                    Text(InboxFriendlyDate.detailLabel(for: createdAt))
                        .harklightType(.rowTime)
                        .foregroundStyle(palette.label)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: inFYIList ? HarklightDesignSystem.shape(.fyiListHeadingStackSpacing) : 6) {
                HStack(spacing: inFYIList ? HarklightDesignSystem.shape(.fyiListBylineGap) : 8) {
                    bylineIdentity
                    Spacer(minLength: 0)
                    if let createdAt {
                        Text(InboxFriendlyDate.detailLabel(for: createdAt))
                            .harklightType(.rowTime)
                            .foregroundStyle(palette.label)
                    }
                }
                titleLine
            }
            .accessibilityElement(children: .combine)
        }
    }
}
