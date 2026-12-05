import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Desktop Task Record sheet opened from `PhoneCrewSummary`'s Open task button (`DesktopCrewOrbitSlot`).
@MainActor
public struct TaskRecordSheetView: View {
    public let task: PhoneTask
    public let session: ReadOnlySession
    public let onClose: @MainActor () -> Void
    public let onSelectCard: (@MainActor (String) -> Void)?

    @State private var detail: PhoneTask?
    @State private var readFailed = false

    public init(
        task: PhoneTask,
        session: ReadOnlySession,
        onClose: @escaping @MainActor () -> Void,
        onSelectCard: (@MainActor (String) -> Void)? = nil
    ) {
        self.task = task
        self.session = session
        self.onClose = onClose
        self.onSelectCard = onSelectCard
    }

    public var body: some View {
        let current = session.shown(detail ?? task)
        let facts = PhoneTaskFacts(
            current,
            modelName: { model in current.modelLabel ?? PhoneCrewSummary.modelTail(model) },
            unreadable: readFailed && detail == nil
        )
        VStack(spacing: 0) {
            header(current: current, facts: facts)
            Rectangle().fill(PhoneTheme.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.space4) {
                    Text(facts.title)
                        .font(PhoneFont.title)
                        .foregroundStyle(PhoneTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("task-record-title") // i18n-exempt: accessibility identifier

                    if let goal = current.goal, !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        section(PhoneMessages.phoneRecordGoal()) {
                            Text(goal)
                                .font(PhoneFont.body)
                                .foregroundStyle(PhoneTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }

                    factsGrid(current: current, facts: facts)

                    if let plan = facts.plan, !plan.items.isEmpty {
                        planSection(plan)
                    }

                    if let waits = current.waits, !waits.isEmpty {
                        waitsSection(waits)
                    }

                    if let cards = current.cards, !cards.isEmpty {
                        cardsSection(cards)
                    }

                    if let log = current.activityLog, !log.isEmpty {
                        activitySection(log)
                    }
                }
                .padding(DesignTokens.space5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(PhoneTheme.panel)
        .frame(minWidth: 480, idealWidth: 560, minHeight: 400, idealHeight: 600)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-record-sheet") // i18n-exempt: accessibility identifier
        .task(id: "\(session.contact)|\(task.id)") {
            guard session.contact == "in-reach" else { return }
            while !Task.isCancelled {
                do {
                    let loaded = try await session.readDetail(task.id)
                    guard !Task.isCancelled else { return }
                    detail = loaded
                    readFailed = false
                } catch {
                    if Task.isCancelled { return }
                    readFailed = true
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func header(current: PhoneTask, facts: PhoneTaskFacts) -> some View {
        HStack(spacing: DesignTokens.space2) {
            Text(facts.key)
                .font(PhoneFont.mono)
                .foregroundStyle(PhoneTheme.muted)
                .fixedSize()

            if current.pinnedAt != nil {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(PhoneTheme.muted)
                    .accessibilityHidden(true)
            }

            PhoneTaskMark(status: facts.status)

            Text(facts.status.label)
                .font(PhoneFont.subheadline)
                .foregroundStyle(PhoneTheme.secondary)
                .lineLimit(1)

            Spacer(minLength: 0)

            Button(PhoneMessages.phoneCommonClose(), action: onClose)
                .buttonStyle(PhoneChoiceStyle(.secondary))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("task-record-close") // i18n-exempt: accessibility identifier
        }
        .padding(.horizontal, DesignTokens.space5)
        .padding(.vertical, DesignTokens.space3)
    }

    @ViewBuilder
    private func factsGrid(current: PhoneTask, facts: PhoneTaskFacts) -> some View {
        let projectObj = session.board?.projects.first { $0.id == current.projectId }
        let projectName = projectObj?.fact(repository: current.repo?.name)
            ?? [projectObj?.name, current.place?.where].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")

        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if !projectName.isEmpty {
                factRow(PhoneMessages.phoneRecordProject()) {
                    Text(projectName)
                        .font(PhoneFont.callout)
                        .foregroundStyle(PhoneTheme.text)
                }
            }

            if let now = facts.now {
                factRow(PhoneMessages.phoneRecordNow()) {
                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space2) {
                        Text(now.text)
                            .font(PhoneFont.callout)
                            .foregroundStyle(PhoneTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        PhoneFactAge(words: PhoneTaskFacts.relativeAge(now.at, now: max(Date().timeIntervalSince1970 * 1000, now.at)))
                    }
                }
            }

            if let model = facts.model {
                factRow(PhoneMessages.phoneRecordModel()) {
                    HStack(spacing: DesignTokens.space2) {
                        Text(model)
                            .font(PhoneFont.callout)
                            .foregroundStyle(PhoneTheme.text)
                        if let tier = facts.tier {
                            PhoneSlotBadge(slot: tier)
                        }
                        if let reasoning = facts.reasoning {
                            Text(reasoning)
                                .font(PhoneFont.caption)
                                .foregroundStyle(PhoneTheme.muted)
                        }
                    }
                }
            }

            if let runsOn = current.runsOn {
                factRow(PhoneMessages.phoneRecordFactRunsOn()) {
                    Text(runsOn.label)
                        .font(PhoneFont.callout)
                        .foregroundStyle(PhoneTheme.secondary)
                }
            }

            if let delivery = facts.delivery {
                if let change = delivery.change {
                    factRow(change.noun) {
                        Text(change.label ?? change.noun)
                            .font(PhoneFont.mono)
                            .foregroundStyle(PhoneTheme.text)
                    }
                }
                if let checks = delivery.checks {
                    factRow(PhoneMessages.phoneRecordChecks()) {
                        HStack(spacing: 6) {
                            PhoneFactDot(state: checks.dot)
                            Text(checks.spanWords(now: Date().timeIntervalSince1970 * 1000))
                                .font(PhoneFont.callout)
                                .foregroundStyle(PhoneTheme.secondary)
                        }
                    }
                }
                if let review = delivery.review {
                    factRow(PhoneMessages.phoneRecordReview()) {
                        HStack(spacing: 6) {
                            PhoneFactDot(state: review.dot)
                            Text(review.words)
                                .font(PhoneFont.callout)
                                .foregroundStyle(PhoneTheme.secondary)
                        }
                    }
                }
            }
        }
        .padding(DesignTokens.space3)
        .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
    }

    private func planSection(_ plan: PhoneTask.Plan) -> some View {
        let counts = PhoneTaskFacts.planCounts(plan.items)
        return section("\(PhoneMessages.phoneRecordProgress()) · \(PhoneMessages.uiTaskFactsPlanCount(done: String(counts.done), total: String(counts.total)))") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(plan.items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: DesignTokens.space2) {
                        PhonePlanMark(state: item.state)
                        Text(item.label)
                            .font(PhoneFont.callout)
                            .foregroundStyle(item.state == "current" ? PhoneTheme.text : item.state == "done" ? PhoneTheme.secondary : PhoneTheme.muted)
                    }
                }
            }
        }
    }

    private func waitsSection(_ waits: [PhoneTask.Wait]) -> some View {
        section(PhoneMessages.phoneRecordWaitsOn()) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(waits, id: \.id) { wait in
                    HStack(spacing: DesignTokens.space2) {
                        Text(wait.label)
                            .font(PhoneFont.callout)
                            .foregroundStyle(PhoneTheme.secondary)
                        Spacer(minLength: 0)
                        if let since = wait.since {
                            PhoneFactAge(words: PhoneTaskFacts.relativeAge(since, now: max(Date().timeIntervalSince1970 * 1000, since)))
                        }
                    }
                }
            }
        }
    }

    private func cardsSection(_ cards: [PhoneTask.CardRow]) -> some View {
        section(PhoneMessages.shellConversationCards()) {
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                ForEach(cards) { card in
                    let stateText: String = switch card.state {
                    case "on-stage": PhoneMessages.phoneRecordCardOnStage()
                    case "aside": PhoneMessages.phoneRecordCardAside()
                    default: PhoneMessages.phoneRecordCardClosed()
                    }
                    Button {
                        onSelectCard?(card.id)
                    } label: {
                        HStack(spacing: DesignTokens.space2) {
                            Text(card.title)
                                .font(PhoneFont.callout)
                                .foregroundStyle(PhoneTheme.text)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(stateText)
                                .font(PhoneFont.micro)
                                .foregroundStyle(PhoneTheme.muted)
                        }
                        .padding(.horizontal, DesignTokens.space3)
                        .padding(.vertical, DesignTokens.space2)
                        .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                                .strokeBorder(PhoneTheme.line)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(onSelectCard == nil)
                    .accessibilityIdentifier("task-record-card-\(card.id)") // i18n-exempt: accessibility identifier
                }
            }
        }
    }

    private func activitySection(_ log: [PhoneTask.ActivityRow]) -> some View {
        section(PhoneMessages.phoneRecordNow()) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(log.suffix(8).reversed().enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space2) {
                        Text(row.text)
                            .font(PhoneFont.caption)
                            .foregroundStyle(PhoneTheme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        PhoneFactAge(words: PhoneTaskFacts.relativeAge(row.at, now: max(Date().timeIntervalSince1970 * 1000, row.at)))
                    }
                }
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            PhoneFactLabel(text: title)
            content()
        }
    }

    private func factRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.space3) {
            PhoneFactLabel(text: label)
                .frame(width: 80, alignment: .leading)
            value()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
