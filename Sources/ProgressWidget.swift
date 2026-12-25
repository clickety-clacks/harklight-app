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
                                    doneSteps: snapshot.doneSteps, blocked: snapshot.blockedReason != nil,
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
        let current = rows.firstIndex { $0.state == .current || $0.state == .blocked }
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

/// The current percentage, set large beside the title.
struct ProgressWidgetPercent: View {
    let percent: Double
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 40

    var body: some View {
        Text("\(Text(ProgressWidgetText.percent(percent)).font(.system(size: size, weight: .semibold)))\(Text("%").font(.system(size: size * 0.62, weight: .semibold)))")
            .monospacedDigit()
            .kerning(-1)
            .foregroundStyle(.hkText)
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
    enum Index: Equatable { case none, sameSpot, all }

    var report: Int
    var step: Int?
    /// A step without a position is picked: no report is selected.
    var unplaced = false
    /// The picked unplaced step's label, so a plan edit can't move the pick to another row.
    var stepLabel: String?
    var index: Index = .none
    var expanded = false

    static func latest(_ model: ProgressWidgetModel) -> ProgressWidgetSelection {
        ProgressWidgetSelection(report: model.last.id, step: model.step(for: model.last),
                                index: model.kind == .flat ? .sameSpot : .none)
    }
}

@MainActor
struct ProgressWidget: View {
    let model: ProgressWidgetModel
    @State private var chosen: ProgressWidgetSelection?
    @State private var width: CGFloat = 390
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

    private var focusTone: ProgressWidgetTone {
        guard let step = selection.step else {
            return selected.id == model.last.id ? model.tone : .done
        }
        return model.tone(of: step)
    }

    var body: some View {
        let focus = palette.color(focusTone)
        VStack(alignment: .leading, spacing: 0) {
            ProgressWidgetStatus(model: model)
            ProgressWidgetBar(model: model, selected: selected, step: selection.step,
                              unplaced: selection.unplaced, focus: focus,
                              pick: pick, toggleSameSpot: { toggle(.sameSpot) }, walk: walk)
                .padding(.top, 6)
            if model.kind == .single {
                if let time = model.last.time {
                    Text("Updated \(ProgressWidgetText.stamp(time))")
                        .font(.caption)
                        .foregroundStyle(.hkLabel)
                        .accessibilityIdentifier("progress-widget-single-time")
                }
            } else {
                ProgressWidgetNote(model: model, selection: selection, focus: focus,
                                   select: { select($0, keepIndex: $1) }, walk: walk,
                                   latest: { select(model.last) }, toggleSameSpot: { toggle(.sameSpot) },
                                   toggleExpanded: { update { $0.expanded.toggle() } })
            }
            if !model.isSimple {
                ProgressWidgetRail(model: model, selection: selection, compact: width < 610,
                                   showRegression: {
                                       guard let regression = model.regression else { return }
                                       let showing = !selection.unplaced && selection.report == regression
                                       select(model.reports[showing ? model.last.id : regression])
                                   },
                                   toggleAll: { toggle(.all) })
            }
            if model.showsStepRows {
                ProgressWidgetSteps(model: model, selection: selection, focus: focus,
                                    interactive: model.kind != .single,
                                    choose: chooseStep, select: { select($0) })
            } else if model.listOnly {
                ProgressWidgetStaticPlan(steps: model.steps.map(\.text))
                    .padding(.top, model.isSimple ? 14 : 0)
            }
            if selection.index == .all {
                ProgressWidgetLog(model: model, selection: selection, focus: focus,
                                  select: { select($0) }, close: { toggle(.all) })
            }
            if !model.isSimple {
                ProgressWidgetFooter(hasSteps: model.showsStepRows, dueAt: model.dueAt)
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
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

    private func select(_ report: ProgressWidgetReport, keepIndex: Bool = false) {
        update { selection in
            selection.unplaced = false
            selection.report = report.id
            selection.step = model.step(for: report)
            selection.expanded = false
            if !keepIndex { selection.index = model.kind == .flat ? .sameSpot : .none }
        }
    }

    private func pick(_ fraction: Double, barWidth: CGFloat, nearEndCountsAsLatest: Bool) {
        let report = model.report(at: fraction, barWidth: barWidth, nearEndCountsAsLatest: nearEndCountsAsLatest)
        if report.id != selection.report || selection.unplaced || selection.index != .none { select(report) }
    }

    private func chooseStep(_ step: Int) {
        if let latest = model.reports(of: step).last {
            select(latest)
        } else {
            update { selection in
                selection.step = step
                selection.stepLabel = model.steps[step].text
                selection.unplaced = true
                selection.index = .none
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
        let report = model.reports[target]
        select(report, keepIndex: selection.index == .sameSpot && selected.position == report.position)
    }

    private func toggle(_ index: ProgressWidgetSelection.Index) {
        update { $0.index = $0.index == index ? .none : index }
    }
}

/// "Blocked | reason", "In progress | current step", "Complete | All steps finished".
private struct ProgressWidgetStatus: View {
    let model: ProgressWidgetModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        let color = palette.color(model.tone)
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                switch model.tone {
                case .blocked: Image(systemName: "pause.circle.fill")
                case .done: Image(systemName: "checkmark.circle.fill")
                default:
                    if !model.showsStepRows {
                        ProgressView().progressViewStyle(.circular).controlSize(.mini).tint(color)
                            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                    }
                }
                Text(label)
            }
            .fontWeight(.semibold)
            .foregroundStyle(color)
            .fixedSize()
            Text(reason)
                .foregroundStyle(.hkSecondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.hkLine).frame(width: 1).accessibilityHidden(true)
                }
                .accessibilityIdentifier(model.blockedReason != nil ? "progress-blocked-reason" : "progress-widget-reason")
        }
        .font(.subheadline)
    }

    private var label: String {
        switch model.tone {
        case .done: "Complete"
        case .blocked: "Blocked"
        default: "In progress"
        }
    }

    private var reason: String {
        if model.kind == .single {
            let stage = ProgressWidgetText.stage(model.last.stage)
            if !stage.isEmpty { return stage }
        }
        if let blocked = model.blockedReason { return blocked }
        if model.tone == .done, model.showsStepRows { return "All steps finished" }
        if let current = model.currentStep, model.showsStepRows { return model.steps[current].text }
        return model.last.time.map { "Updated \(ProgressWidgetText.stamp($0))" } ?? ""
    }
}

// MARK: Bar

/// A horizontal drag on the bar. It begins only when the movement is more
/// horizontal than vertical, so vertical swipes still scroll the page.
private struct ProgressScrubGesture: UIGestureRecognizerRepresentable {
    let moved: (CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed, .ended: moved(context.converter.localLocation.x)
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

private struct ProgressWidgetBar: View {
    let model: ProgressWidgetModel
    let selected: ProgressWidgetReport
    let step: Int?
    let unplaced: Bool
    let focus: Color
    let pick: (Double, CGFloat, Bool) -> Void
    let toggleSameSpot: () -> Void
    let walk: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var barWidth: CGFloat = 0

    private var interactive: Bool { !model.isSimple }
    private var height: CGFloat { model.kind == .single ? 48 : 64 }

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        Canvas { context, size in draw(in: &context, size: size, palette: palette) }
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { barWidth = $0 }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { if interactive { tap(at: $0.location.x) } })
            .gesture(ProgressScrubGesture { x in
                guard interactive, barWidth > 0 else { return }
                pick(Double(x / barWidth * 100), barWidth, false)
            })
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

    private func tap(at x: CGFloat) {
        guard barWidth > 0 else { return }
        let pinX = barWidth * selected.position / 100
        if !unplaced, model.sameSpot(as: selected).count > 1, abs(pinX - x) < 11 {
            toggleSameSpot()
        } else {
            pick(Double(x / barWidth * 100), barWidth, true)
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
        let barHeight: CGFloat = 24
        let midY = size.height / 2
        let x = { (position: Double) in width * CGFloat(position) / 100 }
        let bar = CGRect(x: 0, y: midY - barHeight / 2, width: width, height: barHeight)
        let capsule = Path(roundedRect: bar, cornerRadius: barHeight / 2)
        let paper = palette.background
        let state = palette.color(model.tone)
        let end = model.percent
        context.fill(capsule, with: .color(palette.line))

        var paint = context
        paint.clip(to: capsule)
        let fillColor = model.isSimple ? state : palette.teal
        paint.fill(Path(CGRect(x: 0, y: bar.minY, width: x(end), height: barHeight)), with: .color(fillColor))
        // The fall after a regression: hatched from the new value to the old one.
        if let regression = model.regression.map({ model.reports[$0] }), let delta = regression.delta {
            let drop = CGRect(x: x(regression.position), y: bar.minY, width: x(-delta), height: barHeight)
            var hatch = paint
            hatch.clip(to: Path(drop))
            hatch.fill(Path(drop), with: .color(palette.line))
            var stripes = Path()
            var offset = drop.minX - barHeight
            while offset < drop.maxX + barHeight {
                stripes.move(to: CGPoint(x: offset, y: bar.maxY))
                stripes.addLine(to: CGPoint(x: offset + barHeight * 0.58, y: bar.minY))
                offset += 4
            }
            hatch.stroke(stripes, with: .color(palette.coral), lineWidth: 2)
        }
        // A dot for every earlier report; the selected step's reports stand out.
        let related = Set(step.map { model.positions(of: $0) } ?? [])
        var seen = Set<Double>()
        for report in model.reports where report.position < end && seen.insert(report.position).inserted {
            let center = CGPoint(x: x(report.position), y: midY)
            if related.contains(report.position) {
                paint.fill(circle(center, 7), with: .color(paper))
                paint.fill(circle(center, 5), with: .color(focus))
            } else {
                paint.fill(circle(center, 3.5), with: .color(paper.opacity(0.88)))
            }
        }
        if model.kind == .standard {
            paint.fill(Path(CGRect(x: x(end) - 1.5, y: bar.minY, width: 3, height: barHeight)), with: .color(state))
        }
        context.stroke(Path(roundedRect: bar.insetBy(dx: 0.5, dy: 0.5), cornerRadius: barHeight / 2),
                       with: .color(palette.line.opacity(0.6)), lineWidth: 1)

        guard !unplaced, model.kind != .single else { return }
        let pinX = min(max(x(selected.position), 8), width - 8)
        // The stem runs from the pin into the top edge of the note below.
        context.fill(Path(CGRect(x: pinX - 1, y: midY, width: 2, height: size.height - midY + 1)), with: .color(focus))
        if model.kind == .flat {
            context.fill(circle(CGPoint(x: pinX, y: midY), 10), with: .color(paper))
            context.fill(circle(CGPoint(x: pinX, y: midY), 7), with: .color(state))
        } else {
            let pin = CGRect(x: pinX - 8, y: midY - 17, width: 16, height: 34)
            context.fill(Path(roundedRect: pin.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 9.5), with: .color(focus))
            context.fill(Path(roundedRect: pin, cornerRadius: 8), with: .color(paper))
            context.fill(Path(roundedRect: pin.insetBy(dx: 3, dy: 3), cornerRadius: 5), with: .color(focus))
            context.fill(Path(roundedRect: pin.insetBy(dx: 7, dy: 9), cornerRadius: 1), with: .color(paper))
        }
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
}

// MARK: Note

private struct ProgressWidgetNote: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let focus: Color
    let select: (ProgressWidgetReport, Bool) -> Void
    let walk: (Int) -> Void
    let latest: () -> Void
    let toggleSameSpot: () -> Void
    let toggleExpanded: () -> Void

    private var report: ProgressWidgetReport { model.reports[selection.report] }
    private var isLatest: Bool { report.id == model.last.id && !selection.unplaced }
    private var group: [ProgressWidgetReport] { model.sameSpot(as: report) }

    var body: some View {
        let content = noteContent
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    if showsSameSpotButton {
                        Button(action: toggleSameSpot) {
                            HStack(spacing: 6) {
                                Image(systemName: "square.3.layers.3d")
                                Text("\(group.count) at \(ProgressWidgetText.percent(report.position))%")
                                Image(systemName: "chevron.down")
                                    .imageScale(.small)
                                    .rotationEffect(.degrees(selection.index == .sameSpot ? 180 : 0))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(group.count) updates at \(ProgressWidgetText.percent(report.position)) percent")
                        .accessibilityValue(selection.index == .sameSpot ? "Expanded" : "Collapsed")
                        .accessibilityIdentifier("progress-widget-stack")
                    }
                    if showsStamp, !content.context.isEmpty {
                        Text(content.context)
                            .accessibilityIdentifier("progress-widget-note-context")
                    }
                }
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(focus)
                .frame(maxWidth: .infinity, alignment: .leading)
                ProgressWidgetWalk(isFirst: !selection.unplaced && report.id == 0, isLatest: isLatest,
                                   walk: walk, latest: latest)
            }
            .frame(minHeight: 44)
            if selection.index == .sameSpot, !selection.unplaced {
                ProgressWidgetSameSpotStrip(model: model, group: group, selected: report.id, focus: focus,
                                            select: { select($0, true) })
            }
            if let stepName = noteStep {
                HStack(spacing: 7) {
                    Circle().fill(focus).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(stepName)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(focus)
                .padding(.bottom, 4)
                .accessibilityIdentifier("progress-widget-note-step")
            }
            if !content.headline.isEmpty {
                Text(content.headline)
                    .harklightType(.rowBody, scalesWithMessageText: true)
                    .fontWeight(.semibold)
                    .foregroundStyle(.hkText)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("progress-widget-note-headline")
            }
            if !content.body.isEmpty {
                ProgressWidgetCopy(text: content.body, expanded: selection.expanded, toggle: toggleExpanded)
                    .padding(.top, 5)
            }
            if let prior = priorNote {
                Button("Read last note · \(prior.time.map(ProgressWidgetText.time) ?? "earlier")") {
                    select(prior, true)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.hkLink)
                .frame(minHeight: 44)
                .accessibilityIdentifier("progress-widget-prior-note")
            }
            if showsWhen {
                Text(whenText)
                    .font(.caption)
                    .foregroundStyle(.hkLabel)
                    .padding(.top, 9)
                    .accessibilityIdentifier("progress-widget-note-when")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 4)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(focus.opacity(0.08), in: UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
        .overlay(alignment: .top) { Rectangle().fill(focus).frame(height: 2).accessibilityHidden(true) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-note")
    }

    private struct Content {
        var context: String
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
            return Content(context: ProgressWidgetText.stateLabel(tone), headline: model.steps[step].text, body: body)
        }
        var context = ""
        if let percent = report.percent {
            if let delta = report.delta, delta < 0 {
                context = "\(ProgressWidgetText.percent(percent - delta))% → \(ProgressWidgetText.percent(percent))% · \(ProgressWidgetText.change(delta))"
            } else {
                let change = report.delta.map { $0 == 0 ? "No change" : ProgressWidgetText.change($0) }
                context = ([ "\(ProgressWidgetText.percent(percent))%", change ] as [String?]).compactMap { $0 }.joined(separator: " · ")
            }
        }
        return Content(context: context, headline: ProgressWidgetText.stage(report.stage), body: report.note ?? "")
    }

    private var showsSameSpotButton: Bool {
        !selection.unplaced && group.count > 1 && ((report.delta ?? 0) >= 0 || selection.index == .sameSpot)
    }

    private var showsStamp: Bool {
        selection.unplaced || group.count < 2 || ((report.delta ?? 0) < 0 && selection.index != .sameSpot)
    }

    private var noteStep: String? {
        guard let step = selection.step, !selection.unplaced else { return nil }
        let name = model.steps[step].text
        if name == noteContent.headline { return nil }
        if step == model.currentStep, model.tone == .active { return nil }
        return name
    }

    /// For a run of reports at one percentage, a report without a note offers the last earlier note.
    private var priorNote: ProgressWidgetReport? {
        guard model.kind == .flat, !selection.unplaced, (report.note ?? "").isEmpty else { return nil }
        return model.reports[..<report.id].last { !($0.note ?? "").isEmpty }
    }

    private var showsWhen: Bool {
        if selection.unplaced || report.time == nil { return false }
        return !((!model.showsStepRows) && isLatest && model.kind != .flat)
    }

    private var whenText: String {
        let lead = isLatest ? "Latest update" : "Update \(report.id + 1) of \(model.reports.count)"
        return [lead, report.time.map(ProgressWidgetText.stamp)].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct ProgressWidgetWalk: View {
    let isFirst: Bool
    let isLatest: Bool
    let walk: (Int) -> Void
    let latest: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button { walk(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(isFirst)
            .accessibilityLabel("Previous update")
            .accessibilityIdentifier("progress-widget-previous")
            Button(action: latest) {
                Text(isLatest ? "Latest" : "Now")
                    .font(.footnote.weight(isLatest ? .regular : .semibold))
                    .foregroundStyle(isLatest ? .hkLabel : .hkLink)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .disabled(isLatest)
            .accessibilityLabel("Go to latest update")
            .accessibilityIdentifier("progress-widget-latest")
            Button { walk(1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .disabled(isLatest)
            .accessibilityLabel("Next update")
            .accessibilityIdentifier("progress-widget-next")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.hkText)
        .padding(.trailing, -10)
    }
}

/// A long note shows its first sentence until More is tapped.
private struct ProgressWidgetCopy: View {
    let text: String
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let cut = text.range(of: ". ")
        let expandable = text.count > 180 && cut.map { text.distance(from: text.startIndex, to: $0.lowerBound) > 35 } == true
        let shown = expandable && !expanded ? String(text[..<cut!.lowerBound]) + "." : text
        VStack(alignment: .leading, spacing: 2) {
            Text(MessageTextLinks.attributed(shown))
                .harklightType(.rowBody, scalesWithMessageText: true)
                .foregroundStyle(.hkText)
                .textSelection(.enabled)
                .accessibilityIdentifier("progress-widget-note-copy")
            if expandable {
                Button(expanded ? "Less" : "More", action: toggle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.hkLink)
                    .underline()
                    .frame(minHeight: 32)
                    .accessibilityIdentifier("progress-widget-note-more")
            }
        }
    }
}

/// The reports that share the selected percentage, as a strip of dates.
private struct ProgressWidgetSameSpotStrip: View {
    let model: ProgressWidgetModel
    let group: [ProgressWidgetReport]
    let selected: Int
    let focus: Color
    let select: (ProgressWidgetReport) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        VStack(spacing: 2) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(group) { report in
                    let on = report.id == selected
                    Button { select(report) } label: {
                        VStack(spacing: 5) {
                            ZStack {
                                if on {
                                    Circle().strokeBorder(focus, lineWidth: 1.5).frame(width: 15, height: 15)
                                    Circle().fill(focus).frame(width: 9, height: 9)
                                } else {
                                    Circle().fill(palette.background).frame(width: 11, height: 11)
                                    Circle().strokeBorder(focus, lineWidth: 2).frame(width: 11, height: 11)
                                }
                            }
                            .frame(height: 15)
                            if model.kind != .flat, let time = report.time {
                                Text(ProgressWidgetText.day(time))
                                    .font(.caption.weight(on ? .semibold : .regular))
                                    .foregroundStyle(on ? focus : palette.secondary)
                                    .lineLimit(1)
                            }
                            if let delta = report.delta, delta < 0 {
                                Text(ProgressWidgetText.change(delta))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.hkCoral)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .top)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel([report.time.map(ProgressWidgetText.stamp), ProgressWidgetText.stage(report.stage)]
                        .compactMap { $0 }.joined(separator: ", "))
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("progress-widget-strip-\(report.id)")
                }
            }
            .overlay(alignment: .bottom) {
                // A long run names only its first and last times.
                if model.kind == .flat, let first = group.first?.time, let last = group.last?.time {
                    HStack {
                        Text(ProgressWidgetText.time(first))
                        Spacer(minLength: 8)
                        Text(ProgressWidgetText.time(last))
                    }
                    .font(.caption)
                    .foregroundStyle(palette.secondary)
                    .padding(.bottom, 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .background(alignment: .top) {
                GeometryReader { proxy in
                    let inset = proxy.size.width / CGFloat(max(group.count, 1)) / 2
                    Rectangle().fill(focus.opacity(0.5))
                        .frame(width: max(0, proxy.size.width - inset * 2), height: 1)
                        .offset(x: inset, y: 7)
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-strip")
    }
}

// MARK: Rail, steps, log, footer

/// "Plan · 3 of 5 done", the regression shortcut and the update index.
private struct ProgressWidgetRail: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let compact: Bool
    let showRegression: () -> Void
    let toggleAll: () -> Void

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            if model.showsStepRows {
                Text("\(Text("Plan").fontWeight(.semibold).foregroundStyle(.hkText)) \(Text("· \(model.doneCount) of \(model.steps.count) done").foregroundStyle(.hkLabel))")
                    .font(.subheadline)
                    .accessibilityIdentifier("progress-widget-count")
            }
            Spacer(minLength: 0)
            if let regression = model.regression.map({ model.reports[$0] }), let delta = regression.delta {
                let showing = !selection.unplaced && selection.report == regression.id
                Button(action: showRegression) {
                    HStack(spacing: 4) {
                        Image(systemName: "chart.line.downtrend.xyaxis")
                        Text(ProgressWidgetText.change(delta))
                            .underline(showing)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.hkCoral)
                .accessibilityLabel(showing ? "Back to latest" : regressionQuestion(regression, delta: delta))
                .accessibilityIdentifier("progress-widget-regression")
            }
            Button(action: toggleAll) {
                HStack(spacing: 5) {
                    Text("\(model.reports.count) updates")
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .rotationEffect(.degrees(selection.index == .all ? 180 : 0))
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.hkLink)
            .accessibilityLabel("All \(model.reports.count) updates")
            .accessibilityValue(selection.index == .all ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("progress-widget-history")
        }
        .padding(.top, 5)
    }

    private func regressionQuestion(_ report: ProgressWidgetReport, delta: Double) -> String {
        guard let percent = report.percent else { return "Why did progress drop?" }
        return "Why did progress drop from \(ProgressWidgetText.percent(percent - delta))% to \(ProgressWidgetText.percent(percent))%?"
    }
}

private struct ProgressWidgetSteps: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let focus: Color
    let interactive: Bool
    let choose: (Int) -> Void
    let select: (ProgressWidgetReport) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.steps) { step in
                ProgressWidgetStepRow(model: model, step: step, selection: selection, focus: focus,
                                      interactive: interactive, choose: choose, select: select)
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
    let focus: Color
    let interactive: Bool
    let choose: (Int) -> Void
    let select: (ProgressWidgetReport) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .subheadline) private var markSize: CGFloat = 19
    @State private var rowWidth: CGFloat = 0

    private var pressed: Bool { selection.step == step.id }
    private var tone: ProgressWidgetTone { model.tone(of: step.id) }
    private var positions: [Double] { model.positions(of: step.id) }

    var body: some View {
        let palette = HarklightDesignSystem.palette(for: colorScheme)
        let color = pressed ? focus : palette.color(tone)
        let emphasised = pressed || tone == .active || tone == .blocked
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                mark(palette: palette)
                    .frame(width: markSize, height: markSize)
                    .accessibilityHidden(true)
                Text(step.text)
                    .font(.subheadline.weight(emphasised ? .semibold : .regular))
                    .foregroundStyle(pressed || emphasised ? color : (tone == .upcoming ? palette.secondary : palette.text))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(caption)
                    .font(.footnote.weight(pressed ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(pressed ? focus : palette.label)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            if !positions.isEmpty {
                path(color: color, palette: palette)
                    .frame(height: 10)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 46)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(pressed ? focus.opacity(0.08) : .clear)
                .padding(.horizontal, -9)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { rowWidth = $0 }
        .onTapGesture(coordinateSpace: .local) { location in
            guard interactive else { return }
            tap(at: location)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(step.text)
        .accessibilityValue(spokenState)
        .accessibilityHint(positionDescription)
        .accessibilityAddTraits(interactive ? [.isButton] : [])
        .accessibilityAddTraits(pressed ? .isSelected : [])
        .accessibilityAction { if interactive { choose(step.id) } }
        .accessibilityIdentifier("progress-plan-step-\(step.id)")
    }

    /// A tap on one of the row's report points opens that report; elsewhere it picks the step.
    private func tap(at location: CGPoint) {
        guard rowWidth > 0, model.linked, !positions.isEmpty else { return choose(step.id) }
        let fraction = Double(location.x / rowWidth * 100)
        let reports = model.reports(of: step.id)
        let nearest = reports.reduce(reports[0]) { abs($1.position - fraction) <= abs($0.position - fraction) ? $1 : $0 }
        if abs(nearest.position - fraction) * Double(rowWidth) / 100 < 8 { select(nearest) } else { choose(step.id) }
    }

    @ViewBuilder private func mark(palette: HarklightDesignSource.Appearance) -> some View {
        switch step.state {
        case .done:
            Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(palette.teal)
        case .current:
            // The step being worked on spins.
            ProgressView().progressViewStyle(.circular).controlSize(.small).tint(palette.color(model.tone == .done ? .done : .active))
        case .blocked:
            Image(systemName: "pause.circle.fill").resizable().foregroundStyle(palette.coral)
        case .upcoming:
            Image(systemName: "circle").resizable().fontWeight(.light).foregroundStyle(palette.label)
        }
    }

    private func path(color: Color, palette: HarklightDesignSource.Appearance) -> some View {
        let chosen = pressed && !selection.unplaced ? model.reports[selection.report].position : nil
        let paper = palette.background
        return Canvas { context, size in
            let midY = size.height / 2
            context.fill(Path(CGRect(x: 0, y: midY - 0.5, width: size.width, height: 1)), with: .color(palette.line))
            for position in positions {
                let x = min(max(size.width * CGFloat(position) / 100, 6), size.width - 6)
                let on = position == chosen
                let radius: CGFloat = on ? 5.5 : 3.5
                let dot = CGRect(x: x - radius, y: midY - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: dot.insetBy(dx: -1, dy: -1)), with: .color(paper))
                if on { context.fill(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(focus)) }
                if on { context.fill(Path(ellipseIn: dot.insetBy(dx: -0.5, dy: -0.5)), with: .color(paper)) }
                context.fill(Path(ellipseIn: on ? dot.insetBy(dx: 1.5, dy: 1.5) : dot), with: .color(on ? focus : color))
            }
        }
    }

    private var caption: String {
        let reports = model.reports(of: step.id)
        if model.linked {
            if reports.isEmpty { return tone == .done ? "No report" : (tone == .upcoming ? "Upcoming" : ProgressWidgetText.stateLabel(tone)) }
            if pressed, !selection.unplaced { return "\(ProgressWidgetText.percent(model.reports[selection.report].position))%" }
            return positions.count == 1 && reports.count == 1 ? "\(ProgressWidgetText.percent(positions[0]))%" : "\(reports.count) reports"
        }
        if let position = positions.first { return "Now · \(ProgressWidgetText.percent(position))%" }
        if tone == .upcoming, let current = model.currentStep, step.id == current + 1 { return "Next" }
        return ProgressWidgetText.stateLabel(tone)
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
        let values = positions.map { "\(ProgressWidgetText.percent($0))%" }
        if values.isEmpty { return model.linked ? "No linked reports" : "" }
        return "Reported at " + values.joined(separator: ", ")
    }
}

/// A plan sent without a current step: the order, nothing more.
private struct ProgressWidgetStaticPlan: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(Text("Plan").fontWeight(.semibold).foregroundStyle(.hkText))\(Text(" · Current step not reported").foregroundStyle(.hkLabel))")
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { offset, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(offset + 1).")
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.hkLabel)
                            .frame(minWidth: 18, alignment: .trailing)
                        Text(step)
                            .harklightType(.rowBody, scalesWithMessageText: true)
                            .foregroundStyle(.hkText)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("progress-widget-static-step-\(offset)")
                }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(.hkLine).frame(height: 1).accessibilityHidden(true) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-static-plan")
    }
}

/// Every report, newest first, opened from the update count.
private struct ProgressWidgetLog: View {
    let model: ProgressWidgetModel
    let selection: ProgressWidgetSelection
    let focus: Color
    let select: (ProgressWidgetReport) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("All updates").font(.subheadline.weight(.semibold)).foregroundStyle(.hkText)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.hkText)
                .accessibilityLabel("Close updates")
                .accessibilityIdentifier("progress-widget-log-close")
            }
            ForEach(model.reports.reversed()) { report in
                let on = report.id == selection.report && !selection.unplaced
                Button { select(report) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(report.time.map(ProgressWidgetText.day) ?? "")
                            .font(.caption)
                            .foregroundStyle(.hkLabel)
                            .frame(width: 48, alignment: .leading)
                        Text("\(Text(ProgressWidgetText.stage(report.stage)).foregroundStyle(.hkText))\(Text(report.delta.map { $0 < 0 ? "  \(ProgressWidgetText.change($0))" : "" } ?? "").font(.footnote.weight(.semibold)).foregroundStyle(.hkCoral))")
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(report.percent.map { "\(ProgressWidgetText.percent($0))%" } ?? "")
                            .monospacedDigit()
                            .foregroundStyle((report.delta ?? 0) < 0 ? .hkCoral : .hkSecondary)
                    }
                    .font(.subheadline)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(on ? focus.opacity(0.08) : .clear)
                    .overlay(alignment: .leading) {
                        if on { Rectangle().fill(focus).frame(width: 3) }
                    }
                    .overlay(alignment: .top) { Rectangle().fill(.hkLine).frame(height: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("progress-widget-entry-\(report.id)")
            }
        }
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("progress-widget-log")
    }
}

private struct ProgressWidgetFooter: View {
    let hasSteps: Bool
    let dueAt: Date?

    var body: some View {
        HStack(spacing: 14) {
            Label(hasSteps ? "Drag the bar or tap a step" : "Drag the bar to read updates",
                  systemImage: "arrow.left.and.right.circle")
                .accessibilityIdentifier("progress-widget-hint")
            Spacer(minLength: 0)
            if let dueAt {
                Label("Next update by \(ProgressWidgetText.time(dueAt))", systemImage: "clock")
                    .accessibilityIdentifier("progress-widget-due")
            }
        }
        .font(.caption)
        .foregroundStyle(.hkLabel)
        .labelStyle(ProgressWidgetFooterLabelStyle())
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(.hkLine).frame(height: 1).accessibilityHidden(true) }
        .padding(.top, 11)
    }
}

private struct ProgressWidgetFooterLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}
