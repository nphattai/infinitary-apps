import InfinitaryKit
import SwiftUI

public struct PhoneCards<Content: View>: View {
    public let session: ReadOnlySession
    public let sharedFoot: Bool
    /// INF-3830 piece 3: the computer's panels, whose own cards wait on Home after the computer's.
    public var panelCards: [PhoneCard] = []
    public var panelUnread: Set<String> = []
    public var onShownPanelCard: (@MainActor (String?) -> Void)? = nil
    public var panelPane: (@MainActor (String, Bool, Bool, PhoneCardRow) -> AnyView)? = nil
    public var taskRecord: (@MainActor (PhoneTask, @escaping @MainActor () -> Void) -> AnyView)? = nil
    @ViewBuilder public let layout: (AnyView, AnyView) -> Content
    @Environment(PhoneMessageContext.self) private var messageContext
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var selected: String?
    @State private var past: PhoneCard?
    @State private var previousIDs: [String] = []
    /// The cards the project focus held off the row at its last change: one it brings back returns to its place and is
    /// no arrival, so a held `holdsPlace` card never jumps forward on All projects (INF-2820 piece 3, the Mac's
    /// `reconcileStack`).
    @State private var heldIDs: Set<String> = []
    @State private var sent = 0
    /// The crew scene's last scroll reading, kept here because the scene is drawn fresh each time the last card leaves.
    @State private var scenePan = PanReading()
    /// INF-2565, the captain: "i don't think we should auto flip". A revision gives the card a new offer, so its pane is
    /// built again to draw the new body; the side it shows and the thread it has read live here, per card, and outlast that.
    @State private var sides: [String: PhoneCardSide] = [:]
    /// INF-5608 piece 2: each card's field photos, kept here past its pane, so a refused press brings them back to it.
    @State private var fieldPhotos: [String: [PhonePhoto]] = [:]
    /// INF-3110: where the row of cards stands while a finger or a page turn moves it.
    @State private var row = PhoneCardRow()
    /// The row is still moving to the card the count already names; that card is read once it settles.
    @State private var moving = false
    /// The card a swipe started on; a swipe whose card left the stack meanwhile lets go without paging.
    @State private var swipedFrom: String?
    /// The cards built beside the shown one while the row moves; once it stops they are plain edges again.
    @State private var built: Set<String> = []
    /// Counts the row's moves, so a move that another one cut short does not end the newer one.
    @State private var moves = 0
    /// INF-3460: the card the row is built around while a page turn glides on to the card the count already names. The
    /// lift only starts the glide; the row is built again around the new card once the glide ends, or a finger touches it.
    @State private var base: String?
    /// INF-4541: the way the glide from `base` heads, so a turn round the ring counts one card, not the whole row.
    @State private var baseHeading = 1
    /// INF-3460: moves the row frame by frame through a release, a chevron's slide or a page key's.
    @State private var driver = PhoneCardRowDriver()
    /// INF-3460: the bodies of the shown card and the cards beside it, kept loaded while the row is still.
    @State private var bodies = PhoneCardBodies()
    /// INF-4541: with two cards the row's other card sits on one side only, the side the last move came from or the one a
    /// swipe heads to: 1 after the shown card, -1 before it. Nil leaves it on its side in the stack.
    @State private var ringSide: Int?
    /// The card updates "N new" left or showed that were still new, which later presses pass over (`showNew`).
    @State private var newShown: [String] = []
    /// The card updates that drew while shown at rest, whether or not their sighting reached the computer.
    @State private var newRead: Set<String> = []
    /// The card updates "N new" came back to after showing every new card once, which it does not come back to again.
    @State private var newReturned: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        session: ReadOnlySession,
        sharedFoot: Bool,
        panelCards: [PhoneCard] = [],
        panelUnread: Set<String> = [],
        onShownPanelCard: (@MainActor (String?) -> Void)? = nil,
        panelPane: (@MainActor (String, Bool, Bool, PhoneCardRow) -> AnyView)? = nil,
        taskRecord: (@MainActor (PhoneTask, @escaping @MainActor () -> Void) -> AnyView)? = nil,
        @ViewBuilder layout: @escaping (AnyView, AnyView) -> Content
    ) {
        self.session = session
        self.sharedFoot = sharedFoot
        self.panelCards = panelCards
        self.panelUnread = panelUnread
        self.onShownPanelCard = onShownPanelCard
        self.panelPane = panelPane
        self.taskRecord = taskRecord
        self.layout = layout
    }

    /// Home's row: the computer's cards, then the cards the panels put up on this phone, as the Mac's stack holds both.
    private var stack: [PhoneCard] { session.stack + panelCards }
    private func hasSeen(_ card: PhoneCard) -> Bool {
        if let entry = card.panelEntryID { return !panelUnread.contains(entry) }
        return session.hasSeen(card)
    }
    private var card: PhoneCard? { past ?? stack.first(where: { $0.id == selected }) ?? stack.first }

    private var hasPager: Bool {
        !stack.isEmpty && !messageContext.composerAside && !(messageContext.keyboardUp && phoneOnItsSide(verticalSize))
    }

    private var stage: some View {
        VStack(spacing: PhoneTheme.space3) {
            if card != nil {
                cardRow
            } else {
                // INF-1060 keeps the empty stage free of placeholder words; INF-1066 adds its native crew.
                PhoneCrewScene(
                    session: session,
                    pan: scenePan,
                    cardsVisible: messageContext.cardsVisible,
                    recordInPlace: messageContext.recordInPlace,
                    onDismissKeyboard: dismissPhoneKeyboard,
                    onTaskID: { messageContext.taskID = $0 },
                    onPointTask: { messageContext.pointTask = .init(id: $0, record: true) }
                ) { task, leave in
                    if let taskRecord {
                        taskRecord(task, leave)
                    }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.vertical, PhoneTheme.space5)
            }
            // INF-589 item 11: with no card to page, the pager hides. INF-1517: cards put aside wait in Tasks, as on the Mac.
            // INF-2095: the count and its menu take the stack in the same update, so it never draws a count its menu lacks.
            // INF-2568: on a phone on its side the keyboard leaves about two lines of room, which the field typed in needs.
            // INF-3468: on any device, while a text box in the card holds the keyboard, the pager steps aside for the card.
            if hasPager && !sharedFoot { pager }
        }
        // INF-3110, the captain's "widen the card only": the card takes the stage's whole width less its gutters on any width,
        // so a card beside it shows the same 8-point edge on an iPad as on an iPhone; the message box keeps the column.
        .padding(.horizontal, PhoneTheme.space4).frame(maxWidth: .infinity)
    }

    public var body: some View {
        layout(AnyView(stage), AnyView(Group { if hasPager { pager } }))
        // INF-3462: no fill of its own, so the crew scene Home draws under the stage shows past the stage's edges.
        // INF-589 item 12: a soft tap once the computer accepts an answer or a reply; never on a page turn.
        .sensoryFeedback(.phone, trigger: sent)
        .onChange(of: card.map { $0.isPast ? PhoneMessageContext.Card.past($0.id) : .current($0.id) }, initial: true) { _, shown in
            // A panel's card is this phone's own: the computer hears no card it does not hold.
            messageContext.card = card?.panelEntryID == nil ? shown : nil
            messageContext.cardShown = card != nil
            if card == nil { messageContext.replyTucked = false }
            onShownPanelCard?(card?.panelEntryID)
        }
        .onChange(of: card?.value["width"].text, initial: true) { _, width in messageContext.cardWidth = width }
        .onChange(of: stack.map(\.id), initial: true) { _, ids in
            if ids.isEmpty && CharacterCues.clearedByPress(previousIDs) { CharacterCues.fidgetOnNextSight() } // The last-card fidget.
            // A card closed on another computer mid-swipe: the swipe lets go and the stack's own rule picks the card.
            if swipedFrom != nil && !ids.contains(swipedFrom!) { swipedFrom = nil; withAnimation(PhoneCardRowMotion.fade) { row.settle() } completion: { [moves] in stopped(moves) } }
            // A card a glide moves from or to closed on another computer: the glide stops where the stack's rule picks.
            if let from = base, !ids.contains(from) || !ids.contains(selected ?? from) {
                driver.stop(); base = nil; moves += 1
                withAnimation(PhoneCardRowMotion.fade) { row.settle() } completion: { [moves] in stopped(moves) }
            }
            // A marked arrival comes forward, unless a text box in the shown card holds the keyboard: then it waits as
            // new, as on the Mac (docs/card-authoring.md, "Declared continuity").
            let typing = messageContext.keyboardUp && (messageContext.replyFocused || messageContext.panelCardTyping)
            if !typing, let marked = stack.first(where: { !previousIDs.contains($0.id) && !heldIDs.contains($0.id) && $0.value["holdsPlace"].flag }) {
                selected = marked.id; past = nil
            } else if selected == nil || !ids.contains(selected!) {
                // FI3-711 and INF-3155: an unread card first, else the card after the one that left, as on the Mac.
                let unread = Set(stack.filter { !hasSeen($0) }.map(\.id))
                selected = PhoneCardDeparture.comesUp(after: selected, previous: previousIDs, ids: ids, unread: unread.contains)
            }
            showRestored(ids)
            previousIDs = ids
            heldIDs = Set(session.openStack.map(\.id)).subtracting(ids)
            if !moving && swipedFrom == nil { bodies.keep(only: ids.isEmpty ? [] : rowCards.map(\.card)); bodies.setAside(except: card) }
            sides = sides.filter { ids.contains($0.key) || $0.key == past?.id }; fieldPhotos = fieldPhotos.filter { ids.contains($0.key) || !$0.value.isEmpty }
            if let past, ids.contains(past.id) { self.past = nil }
        }
        // A card that arrives while the focus holds it stirs nothing here, and is kept among the held ones.
        .onChange(of: session.openStack.map(\.id)) { _, open in heldIDs = Set(open).subtracting(stack.map(\.id)) }
        .onChange(of: messageContext.restoring) { _, id in
            // A Tasks row, a record's Cards row or a Conversation tile points at its card, which a project focus then lets
            // through.
            if let id { session.pointAt(id) }
            showRestored(stack.map(\.id))
        }
        // INF-3830 piece 3: a card a panel brought forward from the captain's tap, or a header button's card.
        .onChange(of: messageContext.showOnHome, initial: true) { _, id in
            guard let id else { return }
            session.pointAt(id)
            guard stack.contains(where: { $0.id == id }) else { return }
            selected = id; past = nil; messageContext.showOnHome = nil
        }
        // INF-3460: a card shown from the count's menu, or by the stack's own rule, leaves the row still: the card that
        // showed before sits beside it again, its body set aside with the rest.
        .onChange(of: selected) { _, _ in
            if !moving && swipedFrom == nil && !stack.isEmpty { bodies.keep(only: rowCards.map(\.card)); bodies.setAside(except: card) }
        }
        // INF-5531 piece 2: each kept body's live reads follow its card, so one its author ended stops updating at once,
        // shown or loaded beside the shown one.
        .onChange(of: stack.map { CardWebHost.liveReads($0, part: .body) }) { _, _ in bodies.declare(stack) }
        // INF-3460: a revision draws a new body, so the row lets the old one go once it is still.
        .onChange(of: stack.map(PhoneCardBodies.key)) { _, _ in
            if !moving && swipedFrom == nil && !stack.isEmpty { bodies.keep(only: rowCards.map(\.card)) }
        }
        .onChange(of: session.showCardID, initial: true) { _, id in
            guard let id else { return }
            // A notification's or the notice's tap and the first mate showing a card point at it.
            session.pointAt(id)
            if stack.contains(where: { $0.id == id }) { selected = id; past = nil }
            else { past = session.pastCards.first { $0.id == id } }
            session.showCardID = nil
        }
    }
    /// INF-3110, the captain's row: the shown card with the cards beside it in the stack, whose edges show at its sides.
    /// They are plain edges while the row is still, their bodies loading behind them (INF-3460), and real cards while it
    /// moves. A past card stands alone.
    /// INF-4541: the row is a ring, so at either end the far card's edge shows.
    private var rowCards: [PhoneCardRowSlot] {
        if let past { return [PhoneCardRowSlot(card: past, slot: 0)] }
        let at = rowIndex
        return PhoneCardRing.slots(around: at, count: stack.count, side: ringSide).map { slot, place in
            let card = stack[place]
            return PhoneCardRowSlot(card: card, slot: slot, built: slot == 0 || built.contains(card.id))
        }
    }

    /// The cards beside the shown one are built as the row starts to move, so the one it brings in is the real card.
    private func buildBeside() {
        built = Set(PhoneCardRing.slots(around: index, count: stack.count, side: ringSide).map { stack[$0.place].id })
    }

    private var cardRow: some View {
        let baseRow = ZStack(alignment: .top) {
            ForEach(rowCards) { place in
                let card = place.card
                let shown = place.slot == 0
                if let entry = card.panelEntryID, let panelPane {
                    panelPane(entry, shown, shown && !moving && messageContext.cardsVisible, row)
                        .modifier(PhoneCardRowPlace(row: row, slot: place.slot))
                } else if !place.built {
                    PhoneCardRowEdge(row: row)
                        .background(alignment: .top) { loading(card) }
                        .modifier(PhoneCardRowPlace(row: row, slot: place.slot))
                } else {
                PhoneCardPane(card: card, session: session, bodies: card.isPast ? nil : bodies,
                    // INF-5445 piece 2: each card's picks, the words in its field and its queued notes are the card's draft,
                    // which the session shares with every other screen (docs/ios.md, "Unsent picks on the phone").
                    fill: card.isPast ? card.value["answers"] : session.cardDrafts.fill(card.id),
                    reply: Binding(get: { session.cardDrafts.words[card.id] ?? "" }, set: { session.cardDrafts.type(card.id, words: $0) }),
                    notes: Binding(get: { session.cardDrafts.notes[card.id] ?? [] }, set: { session.cardDrafts.note(card.id, notes: $0) }),
                    photos: Binding(get: { fieldPhotos[card.id] ?? [] }, set: { fieldPhotos[card.id] = $0 }),
                    onSeen: { session.markSeen(card) },
                    onRead: { newRead.insert(Self.newKey(card)) },
                    onHide: { past = nil },
                    onSent: { sent += 1 },
                    shown: shown, visible: shown && !moving && messageContext.cardsVisible,
                    replyLeaves: !card.value["holdsPlace"].flag && stack.count > 1,
                    row: row,
                    onTask: { messageContext.openTask = $0 }, onDraft: { messageContext.draft = $0 },
                    side: Binding(get: { sides[card.id] ?? PhoneCardSide() }, set: { sides[card.id] = $0 }))
                    .modifier(PhoneCardRowPlace(row: row, slot: place.slot))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay { PhoneCardRowHint(row: row) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { row.width = $0 }
        // The neighbours' edges show in the room between the card and the screen's edge, never past it.
        .clipShape(PhoneCardRowClip(room: PhoneTheme.space4))
        .overlay(alignment: .topLeading) {
            if let probe = PhoneCardRowProbe.shared {
                PhoneCardRowProbeReading(probe: probe, beside: bodies.drawn(rowCards.filter { $0.slot != 0 }.map(\.card)), row: row)
            }
        }
        #if canImport(UIKit)
        // A finger that touches the row while it glides takes it where the count already points.
        return baseRow.gesture(PhoneCardSwipe(allowed: { swipeAllowed }, touched: {
            if messageContext.cardFirst { messageContext.replyTucked = true }
        }, began: {
            rebase(); began(); swipedFrom = card?.id; buildBeside(); row.settle(); row.grabbed = card?.id
            PhoneCardRowProbe.shared?.began(drawn: drawnBodies)
        }, moved: { swiped($0) }, ended: { released($0, $1) }))
        #else
        return baseRow
        #endif
    }

    /// INF-3460: the body of a card beside the shown one, loading behind its edge with its fact strip.
    @ViewBuilder private func loading(_ card: PhoneCard) -> some View {
        if !card.isPast && card.panelEntryID == nil {
            let page = bodies.body(card) { PhoneCardPane.bodyHost(card, session, session.cardDrafts.fill(card.id)) }
            PhoneCardRowLoading(page: page, strip: page.facts.flatMap { bodies.strip(card, facts: $0, session: session) }, row: row)
        }
    }

    private var rowIndex: Int {
        base.flatMap { id in stack.firstIndex { $0.id == id } } ?? index
    }

    private func began() { driver.stop(); moves += 1 }

    private var drawnBodies: Set<String> {
        let cards = rowCards.map(\.card)
        return Set(zip(cards, bodies.drawn(cards)).filter(\.1).map(\.0.id))
    }

    /// INF-3460: the row is built again around the card the count names, every card staying where it stands on the screen.
    private func rebase() {
        guard let from = base else { return }
        let steps = PhoneCardRing.steps(from: stack.firstIndex { $0.id == from } ?? index, to: index, count: stack.count,
                                        heading: baseHeading)
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            base = nil
            // With two cards the one the glide left sits on the side it came from.
            if stack.count == 2 && steps != 0 { ringSide = -baseHeading }
            row.offset += CGFloat(steps) * (row.width + PhoneCardRowMotion.gap)
        }
    }

    /// INF-3460: the row glides to `aim` on the release spring from where it stands, at the finger's speed, frame by frame.
    private func glide(to aim: CGFloat, speed: CGFloat?) {
        let move = moves
        let glide = PhoneCardRowGlide(from: row.offset, to: aim, speed: speed ?? 0, lean: row.lean)
        driver.run { time in
            guard move == moves else { return false }
            let done = glide.done(at: time)
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { row.offset = done ? aim : glide.place(at: time); row.lean = done ? 0 : glide.leaning(at: time) }
            if done { stopped(move) }
            return !done
        }
    }

    /// Typing a reply keeps the card where it is until the keyboard closes (the captain's pick); a past card stays put.
    private var swipeAllowed: Bool { past == nil && !stack.isEmpty && !messageContext.keyboardUp }

    /// How far the row has moved with the finger: the first points decide the swipe and move nothing, and with no card
    /// that way the row gives a third of the finger's travel.
    private func travel(_ dx: CGFloat) -> CGFloat {
        let moved = dx > 0 ? max(0, dx - PhoneCardRowMotion.decide) : min(0, dx + PhoneCardRowMotion.decide)
        return (moved < 0 ? canPageNext : canPagePrevious) ? moved : moved * PhoneCardRowMotion.endGives
    }

    private func swiped(_ dx: CGFloat) {
        guard swipedFrom == card?.id, row.width > 0 else { return }
        let moved = travel(dx)
        // With two cards the other one moves to the side the finger brings it in from.
        if stack.count == 2, moved != 0 { ringSide = moved < 0 ? 1 : -1 }
        let progress = min(1, abs(moved) / (row.width * PhoneCardRowMotion.slideOn))
        if reduceMotion {
            row.dim = PhoneCardRowMotion.dim * progress
            row.heading = moved < 0 ? 1 : -1
            row.hint = (moved < 0 ? canPageNext : canPagePrevious) ? progress : progress * PhoneCardRowMotion.hintAtEnd
        } else {
            row.offset = moved
            row.lean = PhoneCardRowMotion.lean * Double(max(-PhoneCardRowMotion.leanReach,
                min(PhoneCardRowMotion.leanReach, moved / (row.width * PhoneCardRowMotion.slideOn))))
        }
    }

    /// A drag past the slide-on point, or a flick, slides to the next card and changes the count at once; anything less
    /// glides back. A swipe whose card left the stack meanwhile only glides back.
    private func released(_ dx: CGFloat, _ speed: CGFloat?) {
        defer { swipedFrom = nil }
        let moved = travel(dx)
        let toward = moved < 0 ? 1 : -1
        let room = toward > 0 ? canPageNext : canPagePrevious
        let far = abs(moved) >= row.width * PhoneCardRowMotion.slideOn
        let flick = speed.map { abs($0) >= PhoneCardRowMotion.flick && ($0 < 0) == (moved < 0) && moved != 0 } ?? false
        if swipedFrom == card?.id, speed != nil, room, row.width > 0, far || flick {
            turn(toward, speed: speed)
        } else if reduceMotion {
            withAnimation(PhoneCardRowMotion.fade) { row.dim = 0; row.hint = 0 } completion: { [moves] in stopped(moves) }
        } else {
            glide(to: 0, speed: speed)
        }
    }

    /// The row came to rest: it is built again around the shown card, which is read, and the cards beside it are plain
    /// edges again, their bodies kept loaded behind them, unless a finger moves it.
    private func stopped(_ move: Int) {
        guard move == moves else { return }
        driver.stop()
        rebase()
        moving = false
        row.grabbed = nil
        if swipedFrom == nil {
            built = []
            bodies.keep(only: rowCards.map(\.card))
            bodies.setAside(except: card)
            if let card { PhoneCardRowProbe.shared?.rested(on: card.id) }
        }
    }
    /// Changes the card the count names now, and moves the row there from where it stands: the rest of a swipe's slide at
    /// the finger's speed, a chevron's whole slide, or under Reduce Motion a fade into the new row.
    private func turn(_ delta: Int, speed: CGFloat? = nil) {
        // INF-4541: the turn goes round past either end, as the Mac's arrows do.
        guard past == nil, stack.count > 1 else { return }
        let next = PhoneCardRing.index(index + delta, count: stack.count)
        let heading = delta > 0 ? 1 : -1
        var still = Transaction()
        still.disablesAnimations = true
        // A turn while the row still glides takes it on from where it stands.
        rebase()
        began()
        if swipedFrom == nil { PhoneCardRowProbe.shared?.began(drawn: drawnBodies) }
        moving = true
        if stack.count == 2 { ringSide = heading }
        buildBeside()
        if reduceMotion {
            // The card it left sits on the side it came from.
            withTransaction(still) { selected = stack[next].id; if stack.count == 2 { ringSide = -heading }; row.settle(); row.fade = 0 }
            afterDrawn { withAnimation(PhoneCardRowMotion.fade) { row.fade = 1 } completion: { [moves] in stopped(moves) } }
            return
        }
        // INF-3460: the count moves on now and the row keeps every card where it is, so the glide starts in the very next
        // frame; the row is built again around the new card once it rests.
        withTransaction(still) { base = card?.id; baseHeading = heading; selected = stack[next].id }
        glide(to: -CGFloat(delta) * (row.width + PhoneCardRowMotion.gap), speed: speed)
    }

    /// Under Reduce Motion, runs the fade once the new row is drawn, so it never fades a row still being built. A move that
    /// started since then owns the row.
    private func afterDrawn(_ glide: @escaping @MainActor () -> Void) {
        let move = moves
        DispatchQueue.main.async { if move == moves { glide() } }
    }

    private var pager: some View {
        HStack(spacing: PhoneTheme.space2) {
            // INF-4541: each chevron carries the new-card dot while a new card lies that way before the stack's end.
            Button { page(-1) } label: {
                Label(PhoneMessages.uiCardStackPrevious(), systemImage: "chevron.left").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    .overlay(alignment: .topTrailing) {
                        if stack.prefix(index).contains(where: { !hasSeen($0) }) {
                            Circle().fill(PhoneTheme.accent).frame(width: 6, height: 6).accessibilityHidden(true)
                        }
                    }
            }
                .disabled(!canPagePrevious).accessibilityIdentifier("previous-card")
            PhoneCardPagerButton(items: stack.map { .init(id: $0.id, title: $0.title) }, label: pagerLabel) { id in
                selected = id; past = nil
            }
            Button { page(1) } label: {
                Label(PhoneMessages.uiCardStackNext(), systemImage: "chevron.right").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    .overlay(alignment: .topTrailing) {
                        if stack.dropFirst(index + 1).contains(where: { !hasSeen($0) }) {
                            Circle().fill(PhoneTheme.accent).frame(width: 6, height: 6).accessibilityHidden(true)
                        }
                    }
            }
                .disabled(!canPageNext).accessibilityIdentifier("next-card")
            // INF-1524, the captain's pick: on Home a new card is counted here rather than in a pill over the stage.
            // INF-4541: in the desktop's badge look, a press showing the first new card in the stack's order.
            if !unshown.isEmpty {
                Button { showNew() } label: {
                    let words = PhoneMessages.uiCardStackNew(count: fresh.count)
                    Text(words).textCase(.uppercase).font(PhoneFont.micro).fontWeight(.medium).tracking(PhoneFont.labelTracking)
                        .foregroundStyle(PhoneTheme.accent)
                        .padding(.horizontal, PhoneTheme.space2).padding(.vertical, 3)
                        .background(PhoneTheme.accentDim, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .frame(minHeight: 44).contentShape(Rectangle())
                        .accessibilityLabel(words)
                }.accessibilityIdentifier("card-new")
            }
        }
        .background {
            PhonePagerKeys(previous: canPagePrevious ? { page(-1) } : nil, next: canPageNext ? { page(1) } : nil,
                           fresh: unshown.isEmpty ? nil : { showNew() })
                .frame(width: 0, height: 0)
        }
    }
    private var pagerLabel: String { past != nil ? PhoneMessages.phoneCardsPagerPast() : PhoneMessages.phoneCardsPagerPosition(position: String(index + 1), total: String(stack.count)) }
    private var fresh: [PhoneCard] {
        stack.filter { $0.id != card?.id && !hasSeen($0) }
    }
    /// The new cards "N new" has not yet left or shown; the press shows only these. Once it has shown them all, the ones
    /// it passed before they drew at rest, each once more.
    private var unshown: [PhoneCard] {
        let first = fresh.filter { !newShown.contains(Self.newKey($0)) }
        guard first.isEmpty else { return first }
        return fresh.filter { !newRead.contains(Self.newKey($0)) && !newReturned.contains(Self.newKey($0)) }
    }
    /// A card's place in `newShown` is its update, so an update that comes later is new to "N new" again.
    private static func newKey(_ card: PhoneCard) -> String { card.id + "\u{1F}" + (card.currentUpdateID ?? card.offerID ?? "") }
    private var index: Int { stack.firstIndex { $0.id == (selected ?? stack.first?.id) } ?? 0 }
    /// INF-4541: the chevrons go round past either end, so only a lone card stops them.
    private var canPagePrevious: Bool { past == nil && stack.count > 1 }
    private var canPageNext: Bool { past == nil && stack.count > 1 }
    /// "N new": the first new card in the stack's order besides the shown one, so each later press shows the next. It
    /// passes over the cards earlier presses left or showed (`newShown`), whether or not those sightings reached the
    /// computer, and once each new card has been shown it goes away rather than going round again (INF-7399): a card
    /// whose sighting the computer did not take stayed new, so going round showed the same cards without end. A card it
    /// passed before its body drew at rest was never read, so it comes back to that card once (the captain's pick).
    private func showNew() {
        guard let next = unshown.first else { return }
        let still = Set(stack.filter { !hasSeen($0) }.map(Self.newKey))
        var passed = newShown.filter { still.contains($0) }
        if passed.contains(Self.newKey(next)) { newReturned.insert(Self.newKey(next)) }
        for key in [card.map(Self.newKey), Self.newKey(next)].compactMap({ $0 }) where !passed.contains(key) { passed.append(key) }
        newShown = passed
        newRead.formIntersection(still); newReturned.formIntersection(still)
        selected = next.id; past = nil
    }
    /// A card a Tasks row brought back shows once its return reaches the stack, whichever arrives first.
    private func showRestored(_ ids: [String]) {
        guard let id = messageContext.restoring, ids.contains(id) else { return }
        selected = id; past = nil; messageContext.restoring = nil
    }
    /// The chevrons and Shift-Command-[ and ] slide the row one card, as a swipe does (the captain's pick).
    private func page(_ delta: Int) { turn(delta) }
}
