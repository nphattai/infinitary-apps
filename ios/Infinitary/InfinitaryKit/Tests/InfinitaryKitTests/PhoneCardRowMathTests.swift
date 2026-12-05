import CoreGraphics
import InfinitaryKit
@testable import InfinitaryUI
import SwiftUI
import Testing

struct PhoneCardRowMathTests {
    @Test func ringIndexSlotsAndStepsWrapCleanly() {
        #expect(PhoneCardRing.index(-1, count: 4) == 3)
        #expect(PhoneCardRing.index(5, count: 4) == 1)
        #expect(PhoneCardRing.index(0, count: 0) == 0)

        let single = PhoneCardRing.slots(around: 0, count: 1, side: nil)
        #expect(single.count == 1 && single[0].slot == 0 && single[0].place == 0)

        let twoLeft = PhoneCardRing.slots(around: 0, count: 2, side: -1)
        #expect(twoLeft.map(\.slot) == [-1, 0])
        #expect(twoLeft.map(\.place) == [1, 0])

        let threeWrap = PhoneCardRing.slots(around: 0, count: 3, side: nil)
        #expect(threeWrap.map(\.slot) == [-1, 0, 1])
        #expect(threeWrap.map(\.place) == [2, 0, 1])

        #expect(PhoneCardRing.steps(from: 2, to: 0, count: 3, heading: 1) == 1)
        #expect(PhoneCardRing.steps(from: 0, to: 2, count: 3, heading: -1) == -1)
        #expect(PhoneCardRing.steps(from: 1, to: 1, count: 3, heading: 1) == 0)
    }

    @Test func releaseGlideStaysBoundedAndSettles() {
        let glide = PhoneCardRowGlide(from: -120, to: -360, speed: -400, lean: -3)
        #expect(glide.place(at: 0) == -120)
        #expect(glide.share(at: PhoneCardRowMotion.settle) > 0.9)

        var time = 0.0
        while !glide.done(at: time) && time < 2 {
            time += 1.0 / 60
            #expect(glide.place(at: time) >= -360.001)
            #expect(glide.leaning(at: time) <= 0.000_001)
        }
        #expect(glide.done(at: time))

        let capped = PhoneCardRowGlide(from: -10, to: 0, speed: 5000, lean: -1)
        #expect(capped.start == capped.rate)
    }

    @Test @MainActor func bounceHoldAndHeldDraftStateBehaveDeterministically() throws {
        #expect(PhoneCardPane.bouncesUntilRest(after: .interacting, keyboardUp: true, bouncing: false))
        #expect(PhoneCardPane.bouncesUntilRest(after: .decelerating, keyboardUp: false, bouncing: true))
        #expect(!PhoneCardPane.bouncesUntilRest(after: .idle, keyboardUp: false, bouncing: true))
        #expect(!PhoneCardPane.bouncesUntilRest(after: .interacting, keyboardUp: false, bouncing: false))

        let note = PhoneJSON.object(["key": .string("k1"), "start": .number(0)])
        let held = PhoneCardHeld(notes: [note])
        #expect(!held.isEmpty)
        let payload = held.value(answers: [PhoneCardHeld.written("custom")])
        #expect(payload["notes"]?.list.count == 1)
        #expect(payload["answers"]?.list.first?["written"].text == "custom")
    }
}
