import AttentionDomain
import SwiftUI
import UIKit

// The Progress detail widget: one full-width bar, the selected report's note
// directly beneath it, and the plan's steps on the same 0–100% scale.

/// One report on the bar, in arrival order.
struct ProgressWidgetReport: Identifiable, Equatable {
    let id: Int
    /// Where the report sits on the bar. Older reports without a reported
    /// percent use the end of their drawn segment.
    let position: Double
    /// The reported percent, or nil when an older report didn't keep it.
    let percent: Double?
    let delta: Double?
    let time: Date?
    let stage: String
    let note: String?
    /// The plan step the Server recorded for this report, as an index into
    /// the widget's steps; nil when unrecorded or no longer in the plan.
    let step: Int?
    /// The Server stamped a step label on this report, whether or not it
    /// matches the plan.
    var stamped = false
}

struct ProgressWidgetStep: Identifiable, Equatable {
    let id: Int
    let text: String
    let state: ProgressPlanStepState
}

enum ProgressWidgetTone: Equatable {
    case active, blocked, done, upcoming
}

struct ProgressWidgetModel: Equatable {
    enum Kind: Equatable {
        /// Two or more reports at different percentages.
        case standard
        /// One report: no history controls.
        case single
        /// Every report at the same percentage: a time strip replaces the bar's scrubbing.
        case flat
    }

    let reports: [ProgressWidgetReport]
    let steps: [ProgressWidgetStep]
    let kind: Kind
    /// A plan with no current step, nothing done and no linked reports: shown
    /// as a plain numbered list.
    let listOnly: Bool
    let tone: ProgressWidgetTone
    let percent: Double
    let blockedReason: String?
    let currentStep: Int?
    /// Some report carries the Server's step snapshot, matched or not.
    let linked: Bool
    /// The latest report that moved the bar backwards.
    let regression: Int?
    let dueAt: Date?

    var last: ProgressWidgetReport { reports[reports.count - 1] }
    var showsStepRows: Bool { !steps.isEmpty && !listOnly }
    var doneCount: Int { steps.filter { $0.state == .done }.count }
    var isSimple: Bool { kind != .standard }

    init(snapshot: ProgressSnapshot, dueAt: Date?) {
        let rows = progressPlanRows(steps: snapshot.plan, currentStep: snapshot.currentStep,
                                    currentSteps: snapshot.currentSteps, doneSteps: snapshot.doneSteps, blocked: snapshot.blockedReason != nil,
                                    complete: snapshot.percent >= 100)
        let steps = rows.enumerated().map { ProgressWidgetStep(id: $0.offset, text: $0.element.text, state: $0.element.state) }
        func index(of label: String?) -> Int? {
            label.flatMap { label in rows.firstIndex { $0.text == label } }
        }
        func nonBlank(_ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        var reports: [ProgressWidgetReport] = []
        var end = 0.0
        var previousPercent: Double? = 0
        for (offset, visit) in snapshot.visits.enumerated() {
            let isLast = offset == snapshot.visits.count - 1
            let position = min(100, max(0, visit.reportedPercent ?? end + visit.width))
            let percent = visit.reportedPercent ?? (isLast ? snapshot.percent : nil)
            let delta = visit.delta ?? percent.flatMap { now in previousPercent.map { now - $0 } }
            reports.append(ProgressWidgetReport(
                id: offset, position: isLast ? snapshot.percent : position, percent: percent, delta: delta,
                time: visit.visitAt ?? (isLast ? snapshot.updatedAt : nil), stage: visit.stage,
                note: nonBlank(visit.note) ?? (isLast ? nonBlank(snapshot.note) : nil),
                step: index(of: visit.currentStep), stamped: visit.currentStep != nil))
            end = position
            previousPercent = percent
        }
        if reports.isEmpty {
            reports = [ProgressWidgetReport(id: 0, position: snapshot.percent, percent: snapshot.percent, delta: nil,
                                            time: snapshot.updatedAt, stage: snapshot.stage,
                                            note: nonBlank(snapshot.note), step: nil)]
        }
        let linked = reports.contains(where: \.stamped)
        let current = rows.firstIndex {
            $0.text == snapshot.currentStep && ($0.state == .current || $0.state == .blocked)
        } ?? rows.firstIndex { $0.state == .current || $0.state == .blocked }
        self.reports = reports
        self.steps = steps
        self.kind = reports.count == 1 ? .single : (Set(reports.map(\.position)).count == 1 ? .flat : .standard)
        self.listOnly = !rows.isEmpty && current == nil && !rows.contains { $0.state == .done } && !linked
        self.tone = snapshot.blockedReason != nil ? .blocked : (snapshot.percent >= 100 ? .done : .active)
        self.percent = snapshot.percent
        self.blockedReason = snapshot.blockedReason
        self.currentStep = current
        self.linked = linked
        self.regression = reports.last { ($0.delta ?? 0) < 0 }?.id
        self.dueAt = dueAt
    }

    /// The step a report belongs to: its own snapshot when that matches the
    /// plan. A stamped label that doesn't match leaves the report unassigned.
    /// Only a latest report with no snapshot at all takes the plan's current
    /// step, which says where the work is now.
    func step(for report: ProgressWidgetReport) -> Int? {
        if let step = report.step { return step }
        return report.id == last.id && !report.stamped ? currentStep : nil
    }

    func reports(of step: Int) -> [ProgressWidgetReport] {
        reports.filter { self.step(for: $0) == step }
    }

    /// The distinct bar positions of a step's reports, in arrival order.
    func positions(of step: Int) -> [Double] {
        var seen = Set<Double>()
        return reports(of: step).map(\.position).filter { seen.insert($0).inserted }
    }

    func sameSpot(as report: ProgressWidgetReport) -> [ProgressWidgetReport] {
        reports.filter { $0.position == report.position }
    }

    func tone(of step: Int) -> ProgressWidgetTone {
        switch steps[step].state {
        case .done: .done
        case .current: .active
        case .blocked: .blocked
        case .upcoming: .upcoming
        }
    }

    /// The report a touch at `fraction` (0–100) of the bar picks: the nearest
    /// report within a few points, otherwise the report whose segment covers
    /// the touch. A touch close to the end returns to the latest report.
    func report(at fraction: Double, barWidth: CGFloat, nearEndCountsAsLatest: Bool) -> ProgressWidgetReport {
        let points = { (distance: Double) in CGFloat(distance) * barWidth / 100 }
        let distance = { (report: ProgressWidgetReport) in abs(report.position - fraction) }
        let closest = reports.reduce(reports[0]) { distance($1) <= distance($0) ? $1 : $0 }
        if fraction >= 99 || (nearEndCountsAsLatest && points(distance(last)) < 10) { return last }
        if linked || points(distance(closest)) <= 3 { return closest }
        return reports.first { $0.position >= fraction } ?? last
    }
}

enum ProgressWidgetText {
    static func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func change(_ delta: Double) -> String {
        delta < 0 ? "−\(percent(abs(delta)))%" : "+\(percent(delta))%"
    }

    static func stage(_ stage: String) -> String {
        ProgressPageText.stage(stage) ?? ""
    }

    static func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().timeZone(.specificName(.short)))
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().timeZone(.specificName(.short)))
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func stateLabel(_ tone: ProgressWidgetTone) -> String {
        switch tone {
        case .done: "Done"
        case .active: "In progress"
        case .blocked: "Blocked"
        case .upcoming: "Upcoming"
        }
    }
}


extension ProgressWidgetModel {
    /// The stretch of the bar a step's reports cover: from the report before its
    /// first one (or 0) to its last report.
    func span(of step: Int) -> (start: Double, end: Double)? {
        let own = reports(of: step)
        guard let first = own.first, let lastOwn = own.last else { return nil }
        let start = first.id > 0 ? reports[first.id - 1].position : 0
        return (min(start, lastOwn.position), lastOwn.position)
    }

    /// The latest report that moved the bar.
    var lastMove: ProgressWidgetReport? {
        reports.last { ($0.delta ?? 0) != 0 }
    }

    /// Each reported position with how many reports sit there.
    var positionCounts: [(position: Double, count: Int)] {
        var order: [Double] = []
        var counts: [Double: Int] = [:]
        for report in reports {
            if counts[report.position] == nil { order.append(report.position) }
            counts[report.position, default: 0] += 1
        }
        return order.map { ($0, counts[$0] ?? 0) }
    }
}

extension ProgressWidgetText {
    /// "9:02 AM", for the update list under a day heading.
    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }

    static func drop(_ delta: Double) -> String { "↓\(percent(abs(delta)))" }
    static func rise(_ delta: Double) -> String { "↑\(percent(delta))" }

    /// "10:30 AM PST" today, "Mon, Dec 28 · 9:30 AM PST" on another day.
    static func due(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return time(date) }
        return "\(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) · \(time(date))"
    }
}

/// The Progress design's quieter inks: secondary text, faint marks, the bar's
/// track and hairlines, in Dusk and Light.
struct ProgressWidgetInk {
    let quiet: Color
    let faint: Color
    let track: Color
    let hairline: Color
    let line: Color

    init(_ colorScheme: ColorScheme) {
        let dusk = colorScheme == .dark
        quiet = Color(harklightToken: dusk ? "#C4BAC5" : "#655F64")
        faint = Color(harklightToken: dusk ? "#9F939E" : "#837C77")
        track = Color(harklightToken: dusk ? "#504853" : "#DCD7CE")
        hairline = Color(harklightToken: dusk ? "rgba(255,255,255,0.094)" : "rgba(53,31,55,0.09)")
        line = Color(harklightToken: dusk ? "rgba(255,255,255,0.16)" : "rgba(53,31,55,0.14)")
    }
}

/// The current percentage, set large beside the title.
struct ProgressWidgetPercent: View {
    let percent: Double
    var size: CGFloat = 40
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1

    var body: some View {
        let points = size * scale
        let number = Text(ProgressWidgetText.percent(percent))
            .font(.system(size: points, weight: .semibold))
            .kerning(-points * 0.055)
            .foregroundStyle(.hkText)
        let sign = Text("%")
            .font(.system(size: points * 0.52, weight: .medium))
            .foregroundStyle(ProgressWidgetInk(colorScheme).quiet)
        Text("\(number) \(sign)")
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("\(ProgressWidgetText.percent(percent))%")
            .accessibilityIdentifier("progress-widget-percent")
    }
}

private extension HarklightDesignSource.Appearance {
    func color(_ tone: ProgressWidgetTone) -> Color {
        switch tone {
        case .active: sky
        case .blocked: coral
        case .done: teal
        case .upcoming: secondary
        }
    }
}

/// What the reader has picked on the widget.
struct ProgressWidgetSelection: Equatable {
    var report: Int
    var step: Int?
    /// A step without a position is picked: no report is selected.
    var unplaced = false
    /// The picked unplaced step's label, so a plan edit can't move the pick to another row.
    var stepLabel: String?
    /// The reader has left the latest update: the stepper and Latest show.
    var browsing = false
    /// The day-grouped list of every update is open.
    var logOpen = false
    var expanded = false

    static func latest(_ model: ProgressWidgetModel) -> ProgressWidgetSelection {
        ProgressWidgetSelection(report: model.last.id, step: model.step(for: model.last))
    }
}

@MainActor
struct ProgressWidget: View {
    let model: ProgressWidgetModel
    var itemID: ExactText? = nil
    /// The detail's side margin, so the update list can run edge to edge.
    var inset: CGFloat = 18
    @State private var chosen: ProgressWidgetSelection?
    @Environment(\.colorScheme) private var colorScheme

    private var selection: ProgressWidgetSelection {
        // Steps are re-derived from the current plan, so a plan edit can't leave the
        // highlight on a row that now holds a different step.
        guard var current = chosen, current.report < model.reports.count else { return .latest(model) }
        if current.unplaced {
            guard let index = model.steps.firstIndex(where: { $0.text == current.stepLabel }),
                  model.reports(of: index).isEmpty else { return .latest(model) }
            current.step = index
        } else {
            current.step = model.step(for: model.reports[current.report])
        }
        return current
    }

    private var selected: ProgressWidgetReport { model.reports[selection.report] }
    private var palette: HarklightDesignSource.Appearance { HarklightDesignSystem.palette(for: colorScheme) }
    /// The reader is looking at something other than the latest update.
    private var away: Bool { selection.unplaced || selection.report != model.last.id }

    var body: some View {
        let ink = ProgressWidgetInk(colorScheme)
        let state = palette.color(model.tone)
        let focus = selection.browsing && away ? palette.text : state
        VStack(alignment: .leading, spacing: 0) {
            ProgressWidgetStatus(model: model)
            ProgressWidgetBar(model: model, selected: selected, step: selection.step,
                              unplaced: selection.unplaced, browsing: selection.browsing, away: away,
                              focus: focus, ink: ink,
                              pick: pick, tapHandle: tapHandle, release: release, walk: walk)
                .padding(.top, 4)
            if model.kind == .single {
                ProgressWidgetSingleNote(report: model.last, ink: ink)
            } else {
                ProgressWidgetNote(model: model, selection: selection, away: away, ink: ink, inset: inset,
                                   select: { select($0) }, walk: walk,
                                   latest: { update { $0.logOpen = false }; latest() },
                                   toggleLog: { update { $0.logOpen.toggle() } },
                                   pickFromLog: { report in
                                       update { $0.logOpen = false }
                                       if report.id == model.last.id { latest() } else { select(report) }
                                   },
                                   toggleExpanded: { update { $0.expanded.toggle() } },
                                   showRegression: {
                                       guard let regression = model.regression else { return }
                                       select(model.reports[regression])
                                   })
                    .padding(.top, 10)
            }
            if model.showsStepRows {
                ProgressWidgetPlan(model: model, selection: selection, away: away, ink: ink,
                                   interactive: model.kind != .single, choose: chooseStep)
                    .padding(.top, 12)
            } else if model.listOnly {
                ProgressWidgetStaticPlan(steps: model.steps.map(\.text), ink: ink)
                    .padding(.top, 12)
            }
            ProgressWidgetColophon(dueAt: model.dueAt, itemID: itemID, done: model.tone == .done, ink: ink)
                .padding(.top, 10)
        }
        .onChange(of: model.reports.count) { chosen = nil }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget")
    }

    // MARK: Actions

    private func update(_ change: (inout ProgressWidgetSelection) -> Void) {
        var next = selection
        change(&next)
        chosen = next
    }

    private func select(_ report: ProgressWidgetReport) {
        update { selection in
            selection.unplaced = false
            selection.report = report.id
            selection.step = model.step(for: report)
            selection.expanded = false
            selection.browsing = true
        }
    }

    private func latest() {
        update { selection in
            selection.unplaced = false
            selection.report = model.last.id
            selection.step = model.step(for: model.last)
            selection.expanded = false
            selection.browsing = false
        }
    }

    private func pick(_ fraction: Double, barWidth: CGFloat, nearEndCountsAsLatest: Bool) {
        let report = model.report(at: fraction, barWidth: barWidth, nearEndCountsAsLatest: nearEndCountsAsLatest)
        if report.id != selection.report || selection.unplaced || !selection.browsing { select(report) }
    }

    /// A touch lifted on the latest update returns to rest.
    private func release() {
        if !selection.unplaced, selection.report == model.last.id { latest() }
    }

    /// Tapping the handle at the latest update shows or hides the stepper.
    private func tapHandle() {
        update { $0.browsing = away || !$0.browsing }
    }

    private func chooseStep(_ step: Int) {
        if let latestOfStep = model.reports(of: step).last {
            if latestOfStep.id == model.last.id { latest() } else { select(latestOfStep) }
        } else {
            update { selection in
                selection.step = step
                selection.stepLabel = model.steps[step].text
                selection.unplaced = true
                selection.browsing = true
                selection.expanded = false
            }
        }
    }

    private func walk(_ direction: Int) {
        let target: Int
        if selection.unplaced {
            target = direction < 0 ? model.last.id : 0
        } else {
            target = min(model.last.id, max(0, selection.report + direction))
        }
        select(model.reports[target])
    }
}

/// One sentence: "Blocked  reason", "In progress", "Complete".
private struct ProgressWidgetStatus: View {
    let model: ProgressWidgetModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        let mark: String? = switch model.tone {
        case .blocked: "pause.circle.fill"
        case .done: "checkmark.circle.fill"
        default: nil
        }
        let icon = mark.map { Text("\(Image(systemName: $0)) ") } ?? Text("")
        let lead = Text("\(icon)\(label)").fontWeight(.semibold).foregroundStyle(palette.color(model.tone))
        let reason = model.blockedReason.map { Text(verbatim: "  " + $0) } ?? Text(verbatim: "")
        Text("\(lead)\(reason)")
            .font(.subheadline)
            .foregroundStyle(.hkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(model.blockedReason.map { "\(label). \($0)" } ?? label)
            .accessibilityIdentifier(model.blockedReason != nil ? "progress-blocked-reason" : "progress-widget-status")
    }

    private var label: String {
        switch model.tone {
        case .done: "Complete"
        case .blocked: "Blocked"
        default: "In progress"
        }
    }
}

// MARK: Bar

/// A horizontal drag on the bar. It begins only when the movement is more
/// horizontal than vertical, so vertical swipes still scroll the page.
private struct ProgressScrubGesture: UIGestureRecognizerRepresentable {
    let moved: (CGFloat) -> Void
    let active: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            active(true)
            moved(context.converter.localLocation.x)
        case .changed:
            moved(context.converter.localLocation.x)
        case .ended:
            moved(context.converter.localLocation.x)
            active(false)
        case .cancelled, .failed:
            active(false)
        default: break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}

/// The bar: the fill and one solid handle. A faint row of ticks above it shows
/// while the reader touches or browses; a hairline with a notch under the handle
/// ties the note below to the selected update.
private struct ProgressWidgetBar: View {
    let model: ProgressWidgetModel
    let selected: ProgressWidgetReport
    let step: Int?
    let unplaced: Bool
    let browsing: Bool
    let away: Bool
    let focus: Color
    let ink: ProgressWidgetInk
    let pick: (Double, CGFloat, Bool) -> Void
    let tapHandle: () -> Void
    let release: () -> Void
    let walk: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var barWidth: CGFloat = 0
    @State private var dragging = false

    private var interactive: Bool { model.kind != .single }
    private var height: CGFloat { interactive ? 62 : 48 }
    private var barTop: CGFloat { interactive ? 20 : 16 }

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        Canvas { context, size in draw(in: &context, size: size, palette: palette) }
            .overlay(alignment: .top) {
                if interactive {
                    Canvas { context, size in drawTicks(in: &context, size: size) }
                        .frame(height: 16)
                        .opacity(browsing || dragging ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: browsing || dragging)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { barWidth = $0 }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { if interactive { tap(at: $0.location.x) } })
            .gesture(ProgressScrubGesture(moved: { x in
                guard interactive, barWidth > 0 else { return }
                pick(Double(x / barWidth * 100), barWidth, false)
            }, active: { on in
                guard interactive else { return }
                dragging = on
                if !on { release() }
            }))
            .accessibilityElement()
            .accessibilityLabel(interactive ? "Browse progress updates" : "Progress")
            .accessibilityValue(accessibilityValue)
            .accessibilityAdjustableAction { direction in
                guard interactive else { return }
                switch direction {
                case .increment: walk(1)
                case .decrement: walk(-1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("progress-widget-bar")
    }

    private func handleX(_ width: CGFloat) -> CGFloat {
        min(max(width * CGFloat(selected.position) / 100, 5), width - 5)
    }

    private func tap(at x: CGFloat) {
        guard barWidth > 0 else { return }
        if !unplaced, abs(handleX(barWidth) - x) < 14 {
            tapHandle()
        } else {
            pick(Double(x / barWidth * 100), barWidth, true)
            release()
        }
    }

    private var accessibilityValue: String {
        guard interactive else { return "\(ProgressWidgetText.percent(model.percent)) percent" }
        var parts = ["Update \(selected.id + 1) of \(model.reports.count)"]
        if let percent = selected.percent { parts[0] += ", \(ProgressWidgetText.percent(percent)) percent" }
        let stage = ProgressWidgetText.stage(selected.stage)
        if !stage.isEmpty { parts.append(stage) }
        if let time = selected.time { parts.append(ProgressWidgetText.stamp(time)) }
        return parts.joined(separator: ". ")
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, palette: HarklightDesignSource.Appearance) {
        let width = size.width
        let barHeight: CGFloat = 20
        let x = { (position: Double) in width * CGFloat(position) / 100 }
        let bar = CGRect(x: 0, y: barTop, width: width, height: barHeight)
        let capsule = Path(roundedRect: bar, cornerRadius: barHeight / 2)
        let paper = palette.background
        let state = palette.color(model.tone)
        let end = model.percent
        let dim = model.linked && away
        context.fill(capsule, with: .color(ink.track))

        var paint = context
        paint.clip(to: capsule)
        func stretch(_ start: Double, _ stop: Double) -> Path {
            Path(CGRect(x: x(start), y: bar.minY, width: max(0, x(stop) - x(start)), height: barHeight))
        }
        paint.fill(stretch(0, end), with: .color((interactive ? palette.teal : state).opacity(dim ? 0.32 : 1)))
        if model.linked {
            // The current step's stretch carries the state color; a step picked
            // away from the latest update lights its own stretch.
            if let current = model.currentStep, let span = model.span(of: current) {
                paint.fill(stretch(span.start, span.end), with: .color(state.opacity(dim ? 0.32 : 1)))
            }
            if away, let step, let span = model.span(of: step) {
                let tone = model.steps[step].state == .done ? palette.teal : state
                paint.fill(stretch(span.start, span.end), with: .color(tone))
            }
            // Hairline gaps where one step's reports end.
            for index in model.steps.indices {
                if let span = model.span(of: index), span.end < end {
                    paint.fill(Path(CGRect(x: x(span.end) - 1, y: bar.minY, width: 2, height: barHeight)),
                               with: .color(paper))
                }
            }
        }

        guard interactive else { return }
        let lineY = size.height - 0.5
        if unplaced {
            context.fill(Path(CGRect(x: 0, y: lineY - 0.5, width: width, height: 1)), with: .color(ink.line))
            return
        }
        let handle = handleX(width)
        // The handle: one solid bar with a paper ring.
        let thumb = CGRect(x: handle - 4, y: bar.midY - 16, width: 8, height: 32)
        context.fill(Path(roundedRect: thumb.insetBy(dx: -2.5, dy: -2.5), cornerRadius: 6.5), with: .color(paper))
        context.fill(Path(roundedRect: thumb, cornerRadius: 4), with: .color(focus))
        // The notch: a hairline across the widget that peaks under the handle.
        let left = max(0, handle - 7)
        let right = min(width, handle + 7)
        var base = Path()
        base.move(to: CGPoint(x: 0, y: lineY))
        base.addLine(to: CGPoint(x: left, y: lineY))
        base.move(to: CGPoint(x: right, y: lineY))
        base.addLine(to: CGPoint(x: width, y: lineY))
        context.stroke(base, with: .color(ink.line), lineWidth: 1)
        var peak = Path()
        peak.move(to: CGPoint(x: left, y: lineY))
        peak.addLine(to: CGPoint(x: handle, y: lineY - 7))
        peak.addLine(to: CGPoint(x: right, y: lineY))
        context.stroke(peak, with: .color(focus),
                       style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
    }

    /// One tick per reported percentage; a taller tick means several updates there.
    private func drawTicks(in context: inout GraphicsContext, size: CGSize) {
        let width = size.width
        for (position, count) in model.positionCounts {
            let x = min(max(width * CGFloat(position) / 100, 5), width - 5)
            let tall = 4 + 3 * CGFloat(min(count - 1, 3))
            let on = browsing && !unplaced && position == selected.position
            context.fill(Path(roundedRect: CGRect(x: x - 1, y: size.height - tall, width: 2, height: tall), cornerRadius: 1),
                         with: .color(on ? focus : ink.quiet.opacity(0.5)))
        }
    }
}

// MARK: Note

/// One report and no history: its stage, note and time.
private struct ProgressWidgetSingleNote: View {
    let report: ProgressWidgetReport
    let ink: ProgressWidgetInk

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let stage = ProgressWidgetText.stage(report.stage)
            if !stage.isEmpty {
                Text(stage)
                    .harklightType(.rowBody, scalesWithMessageText: true)
                    .fontWeight(.medium)
                    .foregroundStyle(.hkText)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("progress-widget-note-headline")
            }
            if let note = report.note {
                Text(MessageTextLinks.attributed(note))
                    .harklightType(.rowBody, scalesWithMessageText: true)
                    .foregroundStyle(.hkSecondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
                    .accessibilityIdentifier("progress-widget-note-copy")
            }
            if let time = report.time {
                Text("Updated \(ProgressWidgetText.stamp(time))")
                    .harklightScaledSystemFont(size: 12.5, relativeTo: .caption)
                    .foregroundStyle(ink.quiet)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("progress-widget-single-time")
            }
        }
    }
}

/// The selected update, unboxed under the bar: its step when browsing, the stage,
/// the note, and a line with its time and the history controls.
private struct ProgressWidgetNote: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let away: Bool
    let ink: ProgressWidgetInk
    let inset: CGFloat
    let select: (ProgressWidgetReport) -> Void
    let walk: (Int) -> Void
    let latest: () -> Void
    let toggleLog: () -> Void
    let pickFromLog: (ProgressWidgetReport) -> Void
    let toggleExpanded: () -> Void
    let showRegression: () -> Void

    @State private var width: CGFloat = 0
    @State private var shownHeadline: CGFloat = 0
    @State private var fullHeadline: CGFloat = 0

    private var report: ProgressWidgetReport { model.reports[selection.report] }

    var body: some View {
        let content = noteContent
        VStack(alignment: .leading, spacing: 0) {
            if let line = stepLine {
                Text(line)
                    .harklightScaledSystemFont(size: 12.5, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(ink.quiet)
                    .padding(.bottom, 3)
                    .accessibilityIdentifier("progress-widget-note-step")
            }
            if !content.headline.isEmpty {
                headline(content.headline)
            }
            if !content.body.isEmpty {
                Text(MessageTextLinks.attributed(shownBody(content.body)))
                    .harklightType(.rowBody, scalesWithMessageText: true)
                    .foregroundStyle(.hkSecondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
                    .accessibilityIdentifier("progress-widget-note-copy")
            }
            if headlineCut || bodyCut(content.body) {
                Button(selection.expanded ? "Less" : "More", action: toggleExpanded)
                    .harklightScaledSystemFont(size: 13, weight: .semibold, relativeTo: .footnote)
                    .foregroundStyle(ink.quiet)
                    .underline()
                    .frame(minHeight: 32)
                    .padding(.top, 2)
                    .accessibilityIdentifier("progress-widget-note-more")
            }
            if let prior = priorNote {
                Button("Read last note · \(prior.time.map(ProgressWidgetText.time) ?? "earlier")") {
                    select(prior)
                }
                .harklightScaledSystemFont(size: 13, weight: .semibold, relativeTo: .footnote)
                .foregroundStyle(.hkLink)
                .frame(minHeight: 44)
                .accessibilityIdentifier("progress-widget-prior-note")
            }
            meta
            if selection.logOpen {
                ProgressWidgetLog(model: model, selection: selection, ink: ink, inset: inset, select: pickFromLog)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-note")
    }

    private func headline(_ text: String) -> some View {
        func measured(_ lines: Int?) -> some View {
            Text(text)
                .harklightType(.rowBody, scalesWithMessageText: true)
                .fontWeight(.medium)
                .lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .accessibilityHidden(true)
        }
        return Text(text)
            .harklightType(.rowBody, scalesWithMessageText: true)
            .fontWeight(.medium)
            .foregroundStyle(.hkText)
            .lineLimit(selection.expanded ? nil : 3)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("progress-widget-note-headline")
            .background(alignment: .top) {
                ZStack(alignment: .top) {
                    measured(3).onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { shownHeadline = $0 }
                    measured(nil).onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullHeadline = $0 }
                }
                .accessibilityHidden(true)
            }
    }

    /// A headline longer than three lines can be read in full.
    private var headlineCut: Bool { fullHeadline > shownHeadline + 1 }

    /// A long note shows its first sentence until More is tapped.
    private func bodyCut(_ text: String) -> Bool {
        guard text.count > 180, let cut = text.range(of: ". ") else { return false }
        return text.distance(from: text.startIndex, to: cut.lowerBound) > 35
    }

    private func shownBody(_ text: String) -> String {
        guard bodyCut(text), !selection.expanded, let cut = text.range(of: ". ") else { return text }
        return String(text[..<cut.lowerBound]) + "."
    }

    // MARK: Meta line

    @ViewBuilder private var meta: some View {
        if width >= 480 || !selection.browsing {
            HStack(spacing: 10) {
                when
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    if selection.browsing { previous }
                    history
                    if selection.browsing {
                        next
                        latestButton.padding(.leading, 6)
                    }
                }
                .padding(.trailing, -8)
            }
            .frame(minHeight: 44)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                when.padding(.top, 9)
                HStack(spacing: 0) {
                    previous
                    history
                    next
                    Spacer(minLength: 0)
                    latestButton
                }
                .padding(.horizontal, -10)
            }
        }
    }

    @ViewBuilder private var when: some View {
        Group {
            if selection.unplaced {
                EmptyView()
            } else if !selection.browsing {
                HStack(spacing: 0) {
                    Text(["Latest", report.time.map(ProgressWidgetText.stamp)].compactMap { $0 }.joined(separator: " · "))
                        .accessibilityIdentifier("progress-widget-note-when")
                    if let move = model.lastMove, let delta = move.delta, delta < 0, model.regression != nil {
                        Text(" · ")
                        Button(action: showRegression) {
                            Text("down \(ProgressWidgetText.percent(abs(delta)))%")
                                .fontWeight(.semibold)
                                .foregroundStyle(.hkCoral)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(regressionQuestion(move, delta: delta))
                        .accessibilityIdentifier("progress-widget-regression")
                    }
                }
            } else {
                if let line = browsingLine {
                    line.accessibilityIdentifier("progress-widget-note-when")
                }
            }
        }
        .harklightScaledSystemFont(size: 12.5, relativeTo: .caption)
        .monospacedDigit()
        .foregroundStyle(ink.quiet)
    }

    /// "Dec 21, 3:44 AM PST · 96% ↓2" for the report being browsed.
    private var browsingLine: Text? {
        let stamp = report.time.map { Text(ProgressWidgetText.stamp($0)) }
        guard let percent = report.percent else { return stamp }
        var line = Text("\(ProgressWidgetText.percent(percent))%").fontWeight(.semibold)
        if let stamp { line = Text("\(stamp) · \(line)") }
        if let delta = report.delta, delta < 0 {
            let drop = Text(ProgressWidgetText.drop(delta)).fontWeight(.semibold).foregroundStyle(.hkCoral)
            line = Text("\(line) \(drop)")
        } else if let delta = report.delta, delta > 0, report.id > 0 {
            line = Text("\(line) \(ProgressWidgetText.rise(delta))")
        }
        return line
    }

    private var previous: some View {
        Button { walk(-1) } label: {
            Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.hkText)
        .disabled(!selection.unplaced && report.id == 0)
        .accessibilityLabel("Earlier update")
        .accessibilityIdentifier("progress-widget-previous")
    }

    private var next: some View {
        Button { walk(1) } label: {
            Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.hkText)
        .disabled(!away)
        .accessibilityLabel("Later update")
        .accessibilityIdentifier("progress-widget-next")
    }

    private var latestButton: some View {
        Button(action: latest) {
            Text("Latest")
                .harklightScaledSystemFont(size: 12.5, weight: .semibold, relativeTo: .caption)
                .foregroundStyle(.hkText)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Go to latest update")
        .accessibilityIdentifier("progress-widget-latest")
    }

    private var history: some View {
        let count = model.reports.count
        let position = selection.browsing && !selection.unplaced ? "\(report.id + 1) of \(count)" : "\(count) updates"
        return Button(action: toggleLog) {
            HStack(spacing: 6) {
                Text(position)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .rotationEffect(.degrees(selection.logOpen ? 180 : 0))
            }
            .harklightScaledSystemFont(size: 12.5, weight: .medium, relativeTo: .caption)
            .monospacedDigit()
            .foregroundStyle(ink.quiet)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((selection.browsing && !selection.unplaced ? "Update \(report.id + 1) of \(count). " : "")
                            + "Show all \(count) updates")
        .accessibilityValue(selection.logOpen ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("progress-widget-history")
    }

    private func regressionQuestion(_ report: ProgressWidgetReport, delta: Double) -> String {
        guard let percent = report.percent else { return "Why did progress drop?" }
        return "Why did progress drop from \(ProgressWidgetText.percent(percent - delta))% to \(ProgressWidgetText.percent(percent))%?"
    }

    // MARK: Content

    private struct Content {
        var headline: String
        var body: String
    }

    private var noteContent: Content {
        if selection.unplaced, let step = selection.step {
            let tone = model.tone(of: step)
            let body: String = switch tone {
            case .upcoming: "This step hasn’t started. Its position will appear with its first linked report."
            case .done where model.linked: "The plan moved past this step without a report naming it. Its percentage is unknown."
            case .done: "This step is complete. Its updates weren’t linked to the plan. Browse the bar to explore reports by percentage."
            default: "No report has named this step yet."
            }
            return Content(headline: model.steps[step].text, body: body)
        }
        return Content(headline: ProgressWidgetText.stage(report.stage), body: report.note ?? "")
    }

    /// Above the stage while browsing: the step this update belongs to, or a
    /// picked step's state when no update names it.
    private var stepLine: String? {
        if selection.unplaced, let step = selection.step {
            return ProgressWidgetText.stateLabel(model.tone(of: step))
        }
        guard model.linked, away, let step = selection.step else { return nil }
        let name = model.steps[step].text
        return name == noteContent.headline ? nil : name
    }

    /// For a run of reports at one percentage, a report without a note offers the last earlier note.
    private var priorNote: ProgressWidgetReport? {
        guard model.kind == .flat, !selection.unplaced, (report.note ?? "").isEmpty else { return nil }
        return model.reports[..<report.id].last { !($0.note ?? "").isEmpty }
    }
}

/// Every report, newest first, grouped by day.
private struct ProgressWidgetLog: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let ink: ProgressWidgetInk
    let inset: CGFloat
    let select: (ProgressWidgetReport) -> Void

    @State private var contentHeight: CGFloat = 0

    private struct Day: Identifiable {
        let id: String
        var reports: [ProgressWidgetReport]
    }

    private var days: [Day] {
        var days: [Day] = []
        for report in model.reports.reversed() {
            let label = report.time.map(ProgressWidgetText.day) ?? "Earlier"
            if days.last?.id == label { days[days.count - 1].reports.append(report) } else {
                days.append(Day(id: label, reports: [report]))
            }
        }
        return days
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(days) { day in
                        Text(day.id.uppercased())
                            .harklightScaledSystemFont(size: 11.5, weight: .semibold, relativeTo: .caption2)
                            .kerning(0.9)
                            .foregroundStyle(ink.quiet)
                            .padding(.top, 11)
                            .padding(.bottom, 5)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(day.reports) { report in entry(report) }
                    }
                }
                .padding(.horizontal, inset)
                .padding(.bottom, 6)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 1), 292))
            .onAppear {
                if !selection.unplaced { proxy.scrollTo(selection.report, anchor: .center) }
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(ink.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(ink.line).frame(height: 1) }
        .padding(.horizontal, -inset)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-log")
    }

    private func entry(_ report: ProgressWidgetReport) -> some View {
        let on = report.id == selection.report && !selection.unplaced
        return Button { select(report) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(report.time.map(ProgressWidgetText.clock) ?? "")
                    .harklightScaledSystemFont(size: 12, relativeTo: .caption)
                    .lineLimit(1)
                    .foregroundStyle(ink.quiet)
                    .frame(width: 62, alignment: .leading)
                Text(ProgressWidgetText.stage(report.stage))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(report.percent.map { "\(ProgressWidgetText.percent($0))%" } ?? "")
                        .fontWeight(.semibold)
                        .foregroundStyle(.hkText)
                    if let delta = report.delta, delta < 0 {
                        Text(ProgressWidgetText.drop(delta))
                            .harklightScaledSystemFont(size: 12, weight: .semibold, relativeTo: .caption)
                            .foregroundStyle(.hkCoral)
                    }
                }
                .monospacedDigit()
            }
            .harklightScaledSystemFont(size: 13.5, weight: on ? .medium : .regular, relativeTo: .footnote)
            .foregroundStyle(on ? AnyShapeStyle(.hkText) : AnyShapeStyle(.hkSecondary))
            .padding(.vertical, 9)
            .padding(.leading, on ? 9 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if on { Rectangle().fill(.hkText).frame(width: 2) }
            }
            .overlay(alignment: .top) { Rectangle().fill(ink.hairline).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(report.id)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("progress-widget-entry-\(report.id)")
    }
}

// MARK: Plan, colophon

/// The plan as a quiet list: a check means done, the current step is the one
/// full-weight row, finished steps keep to one line until tapped.
private struct ProgressWidgetPlan: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let away: Bool
    let ink: ProgressWidgetInk
    let interactive: Bool
    let choose: (Int) -> Void

    @State private var opened: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("PLAN")
                    .harklightScaledSystemFont(size: 11.5, weight: .semibold, relativeTo: .caption2)
                    .kerning(0.9)
                Spacer(minLength: 8)
                Text("\(model.doneCount) of \(model.steps.count)")
                    .harklightScaledSystemFont(size: 12.5, weight: .medium, relativeTo: .caption)
                    .monospacedDigit()
            }
            .foregroundStyle(ink.quiet)
            .padding(.bottom, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Plan, \(model.doneCount) of \(model.steps.count) done")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("progress-widget-count")
            ForEach(model.steps) { step in
                ProgressWidgetStepRow(model: model, step: step, selection: selection, away: away, ink: ink,
                                      interactive: interactive, opened: opened.contains(step.text)) {
                    if step.state == .done {
                        if opened.contains(step.text) { opened.remove(step.text) } else { opened.insert(step.text) }
                    }
                    choose(step.id)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-plan")
    }
}

private struct ProgressWidgetStepRow: View {
    let model: ProgressWidgetModel
    let step: ProgressWidgetStep
    let selection: ProgressWidgetSelection
    let away: Bool
    let ink: ProgressWidgetInk
    let interactive: Bool
    let opened: Bool
    let tap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var picked: Bool { selection.step == step.id }
    private var now: Bool { step.state == .current || step.state == .blocked }
    /// A step picked away from the latest update reads in full weight with its range.
    private var shown: Bool { picked && away }

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        let strong = now || shown
        HStack(alignment: .top, spacing: 10) {
            mark(palette: palette)
                .frame(width: 20, height: 21)
                .accessibilityHidden(true)
            Text(step.text)
                .lineLimit(step.state == .done && !now && !opened ? 1 : nil)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if shown, !selection.unplaced, let range {
                Text(range)
                    .harklightScaledSystemFont(size: 12.5, weight: .medium, relativeTo: .caption)
                    .monospacedDigit()
                    .foregroundStyle(ink.quiet)
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline.weight(strong ? .semibold : .regular))
        .foregroundStyle(strong ? palette.text : ink.quiet)
        .padding(.vertical, 9)
        .frame(minHeight: 40)
        .contentShape(Rectangle())
        .onTapGesture { if interactive { tap() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.text)
        .accessibilityValue(spokenState)
        .accessibilityHint(positionDescription)
        .accessibilityAddTraits(interactive ? [.isButton] : [])
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityAction { if interactive { tap() } }
        .accessibilityIdentifier("progress-plan-step-\(step.id)")
    }

    @ViewBuilder private func mark(palette: HarklightDesignSource.Appearance) -> some View {
        switch step.state {
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(palette.teal)
        case .current:
            // The step being worked on spins.
            ProgressView().progressViewStyle(.circular).controlSize(.small)
                .tint(palette.color(model.tone == .done ? .done : .active))
        case .blocked:
            Image(systemName: "pause.circle.fill").resizable().frame(width: 20, height: 20)
                .foregroundStyle(palette.coral)
        case .upcoming:
            Circle().strokeBorder(ink.faint, lineWidth: 1.3).frame(width: 12, height: 12)
        }
    }

    private var range: String? {
        guard let span = model.span(of: step.id) else { return nil }
        let end = "\(ProgressWidgetText.percent(span.end))%"
        return span.start == span.end ? end : "\(ProgressWidgetText.percent(span.start))–\(end)"
    }

    private var spokenState: String {
        switch step.state {
        case .done: "Done"
        case .current: "Current step"
        case .blocked: "Current step, blocked"
        case .upcoming: ""
        }
    }

    private var positionDescription: String {
        let values = model.positions(of: step.id).map { "\(ProgressWidgetText.percent($0))%" }
        if values.isEmpty { return model.linked ? "No linked reports" : "" }
        return "Reported at " + values.joined(separator: ", ")
    }
}

/// A plan sent without a current step: the order, nothing more.
private struct ProgressWidgetStaticPlan: View {
    let steps: [String]
    let ink: ProgressWidgetInk

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("PLAN")
                    .harklightScaledSystemFont(size: 11.5, weight: .semibold, relativeTo: .caption2)
                    .kerning(0.9)
                Spacer(minLength: 8)
                Text("Current step not reported")
                    .harklightScaledSystemFont(size: 12.5, weight: .medium, relativeTo: .caption)
            }
            .foregroundStyle(ink.quiet)
            .padding(.bottom, 4)
            ForEach(Array(steps.enumerated()), id: \.offset) { offset, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(offset + 1).")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(ink.quiet)
                        .frame(minWidth: 20, alignment: .trailing)
                    Text(step)
                        .harklightType(.rowBody, scalesWithMessageText: true)
                        .foregroundStyle(.hkText)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("progress-widget-static-step-\(offset)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-static-plan")
    }
}

/// The next update time and the message ID, bottom left and clear of the Chat button.
private struct ProgressWidgetColophon: View {
    let dueAt: Date?
    let itemID: ExactText?
    let done: Bool
    let ink: ProgressWidgetInk

    @State private var copied: UUID?

    var body: some View {
        if dueAt != nil || itemID != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    due
                    messageID
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 3) {
                    due
                    messageID
                }
            }
            .harklightScaledSystemFont(size: 12.5, relativeTo: .caption)
            .foregroundStyle(ink.quiet)
            .padding(.top, 13)
            .padding(.trailing, 72)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(ink.hairline).frame(height: 1).accessibilityHidden(true) }
            .task(id: copied) {
                guard copied != nil else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = nil
            }
        }
    }

    @ViewBuilder private var due: some View {
        if let dueAt {
            HStack(spacing: 6) {
                if !done { Image(systemName: "clock").imageScale(.small) }
                Text("Next update by \(ProgressWidgetText.due(dueAt))")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("progress-widget-due")
        }
    }

    @ViewBuilder private var messageID: some View {
        if let itemID {
            Button {
                UIPasteboard.general.string = itemID.rawValue
                copied = UUID()
                AccessibilityNotification.Announcement(String(localized: "Copied")).post()
            } label: {
                ZStack(alignment: .leading) {
                    Text(verbatim: itemID.rawValue).opacity(copied == nil ? 1 : 0)
                    if copied != nil { Text("Copied") }
                }
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy message ID")
            .accessibilityValue(copied == nil ? Text(verbatim: itemID.rawValue) : Text("Copied"))
            .accessibilityIdentifier("copy-message-id")
        }
    }
}
