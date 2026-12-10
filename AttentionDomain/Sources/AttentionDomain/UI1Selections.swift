import Foundation

/// One element of a UI/1 answer's `selections` (`features.ui1_selections`):
/// what the person chose on one input. A response input names the chosen
/// `action`, with `text` when that action takes text and an optional `note`;
/// a text input carries `text`; a point input carries `point`.
public struct UI1Selection: Equatable, Codable, Sendable {
    public let input: ExactText
    public let action: ExactText?
    public let text: ExactText?
    public let note: ExactText?
    public let point: PointValue?

    public init(input: ExactText, action: ExactText? = nil, text: ExactText? = nil,
                note: ExactText? = nil, point: PointValue? = nil) {
        self.input = input
        self.action = action
        self.text = text
        self.note = note
        self.point = point
    }

    /// The selections a terminal serves. The Server stores them as the
    /// answering client sent them, so an element without an `input` id, or a
    /// member of the wrong type, is left out rather than failing the item.
    public static func list(_ value: JSONValue?) -> [UI1Selection]? {
        guard let values = value?.arrayValues else { return nil }
        return values.compactMap { element in
            guard let input = element.uniqueValue(named: "input")?.stringValue else { return nil }
            // The contract says number: a point sent as 120.0 or 120.4 still
            // shows, at the nearest whole coordinate the app's points use.
            let point = element.uniqueValue(named: "point").flatMap { point -> PointValue? in
                guard let x = coordinate(point.uniqueValue(named: "x")),
                      let y = coordinate(point.uniqueValue(named: "y")) else { return nil }
                return PointValue(x: x, y: y)
            }
            return UI1Selection(input: input,
                                action: element.uniqueValue(named: "action")?.stringValue,
                                text: element.uniqueValue(named: "text")?.stringValue,
                                note: element.uniqueValue(named: "note")?.stringValue,
                                point: point)
        }
    }

    private static func coordinate(_ value: JSONValue?) -> Int? {
        guard case let .number(number)? = value, let double = Double(number.lexeme),
              double.isFinite, abs(double) < 1e15 else { return nil }
        return Int(double.rounded())
    }

    /// The `selections` an answer sends, built from the inputs it answered,
    /// in their order. A note is sent trimmed, and only when it has text.
    /// Nil when the answer has no UI/1 inputs.
    public static func wireValue(for records: [TypedInputRecord]) -> JSONValue? {
        var elements: [JSONValue] = []
        for record in records {
            var members: [JSONMember]
            switch record {
            case let .responseValue(input, action):
                members = [JSONMember("input", .string(input)), JSONMember("action", .string(action))]
            case let .responseNote(input, action, note):
                members = [JSONMember("input", .string(input)), JSONMember("action", .string(action))]
                let trimmed = note.rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { members.append(JSONMember("note", .string(ExactText(trimmed)))) }
            case let .responseText(input, action, text):
                members = [JSONMember("input", .string(input)), JSONMember("action", .string(action)),
                           JSONMember("text", .string(text))]
            case let .text(input, text):
                members = [JSONMember("input", .string(input)), JSONMember("text", .string(text))]
            case let .point(input, point):
                members = [JSONMember("input", .string(input)), JSONMember("point", point.jsonValue)]
            case .compatibilityValue, .compatibilityText, .compatibilityChoiceNote:
                return nil
            }
            elements.append(.object(members))
        }
        return elements.isEmpty ? nil : .array(elements)
    }
}

extension RequestDraft {
    /// The answer a terminal's selections describe, laid out like a draft of
    /// the request's UI/1 screen so it shows the way an answer given here
    /// does. Selections for inputs or actions the screen doesn't have are
    /// left out. Nil when nothing matches the screen.
    public static func answered(selections: [UI1Selection]?,
                                projection: AdmittedRequestProjection) -> RequestDraft? {
        guard let selections, case let .sender(sender) = projection else { return nil }
        var inputs: [ExactText: InputDraft] = [:]
        for input in sender.inputs {
            if case .text = input.kind { inputs[input.id] = InputDraft(text: ExactText("")) }
            else { inputs[input.id] = InputDraft() }
        }
        var matched = false
        for selection in selections {
            guard let input = sender.inputs.first(where: { $0.id == selection.input }) else { continue }
            switch input.kind {
            case let .response(actions):
                guard let actionID = selection.action,
                      let action = actions.first(where: { $0.id == actionID }) else { continue }
                inputs[input.id]?.selectedActionID = actionID
                switch action.kind {
                case .text:
                    if let text = selection.text { inputs[input.id]?.textByActionID[actionID] = text }
                case .value:
                    if let note = selection.note, !note.rawValue.isEmpty { inputs[input.id]?.note = note }
                }
            case .text:
                guard let text = selection.text else { continue }
                inputs[input.id]?.text = text
            case .point:
                guard let point = selection.point else { continue }
                inputs[input.id]?.point = point
                inputs[input.id]?.horizontalText = ExactText(String(point.x))
                inputs[input.id]?.verticalText = ExactText(String(point.y))
            }
            matched = true
        }
        return matched ? RequestDraft(inputs: inputs) : nil
    }
}
