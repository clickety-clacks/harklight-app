import Foundation
import SwiftUI

enum HarklightMessageType: String, CaseIterable, Sendable {
    case request
    case info
    case done
    case warning
    case error

    var iconRole: MessageIconRole {
        switch self {
        case .request: .request
        case .info: .fyi
        case .done: .fyiSuccess
        case .warning: .fyiBlocker
        case .error: .error
        }
    }
}

enum MessageIconRole: String, CaseIterable, Sendable {
    case request, requestBlocker, requestSuccess
    case fyi, fyiBlocker, fyiSuccess
    case progress, answered, error

    var token: HarklightDesignSource.MessageIcons.Pair {
        guard let icon = HarklightDesignSystem.source.messageIcons.roles[rawValue] else {
            preconditionFailure("Design/tokens.json is missing the \(rawValue) message icon.")
        }
        return icon
    }
}

/// A parsed color token. Tokens are `#RRGGBB` or `rgba(r,g,b,a)` strings in
/// Design/tokens.json; mixing keeps derived colors in one place.
struct HarklightRGBA: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let alpha: Double

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(token: String) {
        if token.hasPrefix("#"), token.count == 7, let value = UInt32(token.dropFirst(), radix: 16) {
            self.init(red: Double((value >> 16) & 0xFF) / 255,
                      green: Double((value >> 8) & 0xFF) / 255,
                      blue: Double(value & 0xFF) / 255)
            return
        }
        if token.hasPrefix("rgba("), token.hasSuffix(")") {
            let components = token.dropFirst(5).dropLast().split(separator: ",")
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard components.count == 4 else {
                preconditionFailure("Invalid Harklight color token: \(token)")
            }
            self.init(red: components[0] / 255, green: components[1] / 255,
                      blue: components[2] / 255, alpha: components[3])
            return
        }
        preconditionFailure("Unsupported Harklight color token: \(token)")
    }

    var color: Color { Color(red: red, green: green, blue: blue, opacity: alpha) }

    /// This color at `share` laid over an opaque `base`, as one opaque color.
    func mixed(_ share: Double, over base: HarklightRGBA) -> HarklightRGBA {
        HarklightRGBA(red: red * share + base.red * (1 - share),
                      green: green * share + base.green * (1 - share),
                      blue: blue * share + base.blue * (1 - share))
    }

    /// WCAG relative luminance of an opaque color.
    var luminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    static func contrast(_ first: HarklightRGBA, _ second: HarklightRGBA) -> Double {
        let lighter = max(first.luminance, second.luminance)
        let darker = min(first.luminance, second.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

extension Color {
    init(harklightToken token: String) {
        self = HarklightRGBA(token: token).color
    }
}

/// The app's one token source, decoded from Design/tokens.json: the
/// revision 7 design's light colors, Plum black dark surfaces, type and shapes.
struct HarklightDesignSource: Decodable, Sendable {
    let light: Appearance
    let dark: Appearance
    let fyiDigest: FYIDigest
    let messageIcons: MessageIcons
    let type: HarklightTypeTokens
    let shape: [String: Double]

    struct MessageIcons: Decodable, Sendable {
        let roles: [String: Pair]

        struct Pair: Decodable, Sendable {
            let sfSymbol: String
            let web: String
        }
    }

    struct Colors: Decodable, Sendable {
        let background: String
        let text: String
        let secondary: String
        let label: String
        let line: String
        let raised: String
        let fieldLine: String
        let placeholder: String
        let field: String
        let panel: String
        let chatBackground: String
        let group: String
        let amber: String
        let teal: String
        let sky: String
        let violet: String
        let coral: String
        let onBeam: String
        let inverse: String
        let onInverse: String
        let accentFill: String
        let onAccent: String
        let link: String
    }

    struct Derived: Decodable, Sendable {
        let typeTint: [String: String]
        let openRowFillShare: Double
        let openRowBarShare: Double
        let pickedFillShare: Double
        let urgentWash: String
        let highWash: String
        let replyPane: String
        let sheetDim: String
    }

    struct InboxRow: Decodable, Sendable {
        let requestInk: String
        let requestFill: String
        let answeredInk: String
        let answeredFill: String
    }

    struct FYIDigest: Decodable, Sendable {
        let background: String
        let foreground: String
        let preview: String
        let badgeBorder: String
        let disclosureBackground: String
        let disclosureBorder: String
    }

    struct Appearance: Decodable, Sendable {
        let inboxRow: InboxRow
        let color: Colors
        let derived: Derived

        var background: Color { Color(harklightToken: color.background) }
        var text: Color { Color(harklightToken: color.text) }
        var secondary: Color { Color(harklightToken: color.secondary) }
        var label: Color { Color(harklightToken: color.label) }
        var line: Color { Color(harklightToken: color.line) }
        var raised: Color { Color(harklightToken: color.raised) }
        var fieldLine: Color { Color(harklightToken: color.fieldLine) }
        var placeholder: Color { Color(harklightToken: color.placeholder) }
        var field: Color { Color(harklightToken: color.field) }
        var panel: Color { Color(harklightToken: color.panel) }
        var chatBackground: Color { Color(harklightToken: color.chatBackground) }
        var group: Color { Color(harklightToken: color.group) }
        var amber: Color { Color(harklightToken: color.amber) }
        var teal: Color { Color(harklightToken: color.teal) }
        var sky: Color { Color(harklightToken: color.sky) }
        var violet: Color { Color(harklightToken: color.violet) }
        var coral: Color { Color(harklightToken: color.coral) }
        var onBeam: Color { Color(harklightToken: color.onBeam) }
        var inverse: Color { Color(harklightToken: color.inverse) }
        var onInverse: Color { Color(harklightToken: color.onInverse) }
        var accentFill: Color { Color(harklightToken: color.accentFill) }
        var onAccent: Color { Color(harklightToken: color.onAccent) }
        var link: Color { Color(harklightToken: color.link) }
        var urgentWash: Color { Color(harklightToken: derived.urgentWash) }
        var highWash: Color { Color(harklightToken: derived.highWash) }
        var replyPane: Color { Color(harklightToken: derived.replyPane) }
        var sheetDim: Color { Color(harklightToken: derived.sheetDim) }

        func typeColorToken(_ type: HarklightMessageType) -> String {
            switch type {
            case .request: color.violet
            case .info: color.sky
            case .done: color.teal
            case .warning: color.amber
            case .error: color.coral
            }
        }

        /// The beam color for a message's type, used for its symbol, the
        /// picked border and the iPad open row.
        func typeColor(_ type: HarklightMessageType) -> Color {
            Color(harklightToken: typeColorToken(type))
        }

        /// The faint fill behind an open message of this type: a literal token,
        /// off-black in dark and off-white in light, at the type's hue.
        func typeTint(_ type: HarklightMessageType) -> Color {
            Color(harklightToken: typeTintToken(type))
        }

        func typeTintToken(_ type: HarklightMessageType) -> String {
            guard let token = derived.typeTint[type.rawValue] else {
                preconditionFailure("Design/tokens.json is missing the \(type.rawValue) type tint.")
            }
            return token
        }

        /// Fill of a picked choice, picked reply card and answered card:
        /// the type color at 9 percent over whatever is behind.
        func pickedFill(_ type: HarklightMessageType) -> Color {
            typeColor(type).opacity(derived.pickedFillShare)
        }

        /// iPad open row fill: the type color at 15 percent.
        func openRowFill(_ type: HarklightMessageType) -> Color {
            typeColor(type).opacity(derived.openRowFillShare)
        }

        /// iPad open row bar: the type color at 55 percent over the background.
        func openRowBar(_ type: HarklightMessageType) -> Color {
            HarklightRGBA(token: typeColorToken(type))
                .mixed(derived.openRowBarShare, over: HarklightRGBA(token: color.background)).color
        }
    }
}

enum HarklightShape: String, CaseIterable, Sendable {
    case signInControlHeight
    case card
    case small
    case settingsGroup
    case rowInitials
    case messageInitials
    case messageIDPillHorizontalPadding
    case messageIDPillVerticalPadding
    case messageIDPillRadius
    case rowVerticalPadding
    case rowHorizontalPadding
    case glassButton
    case lineWidth
    case priorityEdge
    case selectionBar
    case selectionIndent
    case replyPaneMinHeight
    case answeredCardPadding
    case answeredCardPictureMaxWidth
    case answeredCardStackSpacing
    case answeredCardSymbolGap
    case answeredCardSymbolSize
    case answeredCardSymbolWidth
    case brandEmptyDetailWidth
    case brandHeaderStatusGap
    case brandHeaderWidth
    case brandCompactHeaderWidth
    case brandPromptGap
    case choiceCheckboxRadius
    case choiceListSpacing
    case choiceMarkBaselineOffset
    case choiceMarkGap
    case choiceMarkSize
    case choiceMarkStroke
    case choicePadding
    case choicePickedRadioStroke
    case choiceSuggestedGap
    case choiceTextStackSpacing
    case fyiDigestBadgeGap
    case fyiDigestBadgeHorizontalPadding
    case fyiDigestBadgeVerticalPadding
    case fyiDigestBottomInset
    case fyiDigestDisclosureSize
    case fyiDigestDisclosureSymbolSize
    case fyiDigestHeaderGap
    case fyiDigestHorizontalInset
    case fyiDigestPadding
    case fyiDigestRadius
    case fyiDigestStackSpacing
    case fyiDigestStackedBadgeGap
    case fyiDigestTopInset
    case fyiListBylineGap
    case fyiListHeadingStackSpacing
    case fyiListInitialsTextSize
    case fyiListRowSpacing
    case fyiListSortLabelGap
    case fyiListStatusVerticalPadding
    case fyiListTitleSymbolGap
    case fyiListTitleSymbolSize
    case replyBorderDashLength
    case replyBorderDashGap
    case replyEditorHorizontalPadding
    case replyEditorVerticalPadding
    case replyFailureGap
    case replyFailureHorizontalPadding
    case replyFailureSymbolSize
    case replyFailureVerticalPadding
    case replyHeaderPaneGap
    case replySavedHorizontalPadding
    case replySavedVerticalPadding
    case rowActionGlyphSize
    case rowActionGlyphStroke
    case rowActionTileRadius
    case rowActionTileSize
    case rowBylineGap
    case rowContentSpacing
    case rowDueTimeGap
    case rowInitialsTextSize
    case rowLeadingAccessoryGap
    case rowLegacyTypeColumnGap
    case rowLegacyTypeColumnWidth
    case rowPriorityDueGap
    case rowPriorityFlagGap
    case rowPriorityFlagSize
    case rowStackSpacing
    case rowStatusFrameSize
    case rowStatusSymbolSize
    case rowSubmissionFailureSymbolSize
    case rowTimeMinimumGap
    case rowTitleStatusGap
    case rowTypeBaselineOffset
    case rowTypeColumnGap
    case rowTypeColumnWidth
    case rowTypeSymbolSize
}

enum HarklightDesignSystem {
    static let source: HarklightDesignSource = {
        guard let url = Bundle.main.url(forResource: "tokens", withExtension: "json")
            ?? Bundle.main.url(forResource: "tokens", withExtension: "json", subdirectory: "Design") else {
            preconditionFailure("Design/tokens.json is missing from the app resources.")
        }
        do {
            return try JSONDecoder().decode(HarklightDesignSource.self, from: Data(contentsOf: url))
        } catch {
            preconditionFailure("Design/tokens.json could not be decoded: \(error)")
        }
    }()

    static func palette(for colorScheme: ColorScheme) -> HarklightDesignSource.Appearance {
        colorScheme == .dark ? source.dark : source.light
    }

    static var replyBorderDash: [CGFloat] { [shape(.replyBorderDashLength), shape(.replyBorderDashGap)] }

    static func shape(_ token: HarklightShape) -> CGFloat {
        guard let value = source.shape[token.rawValue] else {
            preconditionFailure("Design/tokens.json is missing the shape.\(token.rawValue) token.")
        }
        return CGFloat(value)
    }
}

/// Colors for content shown inside an open message of one type.
struct HarklightMessageColors {
    let type: HarklightMessageType
    /// The open message background: the type's faint tint.
    let tint: Color
    let text: Color
    let secondary: Color
    let label: Color
    /// The type's beam color, for its symbol and picked borders.
    let beam: Color
    let line: Color
    let raised: Color
    let field: Color
    let pickedFill: Color
    let replyPane: Color
}

extension HarklightDesignSource.Appearance {
    func message(_ type: HarklightMessageType) -> HarklightMessageColors {
        HarklightMessageColors(type: type, tint: typeTint(type), text: text,
                               secondary: secondary, label: label, beam: typeColor(type),
                               line: line, raised: raised, field: field, pickedFill: pickedFill(type),
                               replyPane: replyPane)
    }
}

/// A design color that resolves for the current light or dark appearance, so
/// views can use tokens wherever a shape style is accepted.
struct HarklightColor: ShapeStyle {
    enum Token: Sendable {
        case background, text, secondary, label, line, raised, field, fieldLine, placeholder, panel, chatBackground, group
        case amber, teal, sky, violet, coral, onBeam, inverse, onInverse, accentFill, onAccent, link
    }

    let token: Token

    func resolve(in environment: EnvironmentValues) -> Color {
        let palette = HarklightDesignSystem.palette(for: environment.colorScheme)
        return switch token {
        case .background: palette.background
        case .text: palette.text
        case .secondary: palette.secondary
        case .label: palette.label
        case .line: palette.line
        case .raised: palette.raised
        case .fieldLine: palette.fieldLine
        case .placeholder: palette.placeholder
        case .field: palette.field
        case .panel: palette.panel
        case .chatBackground: palette.chatBackground
        case .group: palette.group
        case .amber: palette.amber
        case .teal: palette.teal
        case .sky: palette.sky
        case .violet: palette.violet
        case .coral: palette.coral
        case .onBeam: palette.onBeam
        case .inverse: palette.inverse
        case .onInverse: palette.onInverse
        case .accentFill: palette.accentFill
        case .onAccent: palette.onAccent
        case .link: palette.link
        }
    }
}

extension ShapeStyle where Self == HarklightColor {
    static var hkBackground: HarklightColor { HarklightColor(token: .background) }
    static var hkText: HarklightColor { HarklightColor(token: .text) }
    static var hkSecondary: HarklightColor { HarklightColor(token: .secondary) }
    static var hkLabel: HarklightColor { HarklightColor(token: .label) }
    static var hkLine: HarklightColor { HarklightColor(token: .line) }
    static var hkRaised: HarklightColor { HarklightColor(token: .raised) }
    static var hkField: HarklightColor { HarklightColor(token: .field) }
    static var hkPanel: HarklightColor { HarklightColor(token: .panel) }
    static var hkChatBackground: HarklightColor { HarklightColor(token: .chatBackground) }
    static var hkGroup: HarklightColor { HarklightColor(token: .group) }
    static var hkAmber: HarklightColor { HarklightColor(token: .amber) }
    static var hkTeal: HarklightColor { HarklightColor(token: .teal) }
    static var hkCoral: HarklightColor { HarklightColor(token: .coral) }
    static var hkOnBeam: HarklightColor { HarklightColor(token: .onBeam) }
    static var hkAccentFill: HarklightColor { HarklightColor(token: .accentFill) }
    static var hkOnAccent: HarklightColor { HarklightColor(token: .onAccent) }
    static var hkLink: HarklightColor { HarklightColor(token: .link) }
}
