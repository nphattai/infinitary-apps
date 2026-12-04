import Testing
@testable import InfinitaryKit

struct LocalDoorContractTests {
    @Test func matchesPublishedMetadataAndDoorConstants() {
        #expect(LocalDoorContract.version == PhoneContract.version)
        #expect(LocalDoorContract.viewFloor == PhoneContract.viewFloor)
        #expect(LocalDoorContract.connectionPath == PhoneContract.connectionPath)
        #expect(LocalDoorContract.maxFrameBytes == PhoneContract.maxFrameBytes)
        #expect(LocalDoorContract.system == "macos")
        #expect(LocalDoorContract.role == "view")
        #expect(LocalDoorContract.keyHeader == "x-infinitary-local-key")
        #expect(
            Set(LocalDoorContract.DoorFile.allCases.map(\.rawValue))
                == Set(["address", "pin", "key", "run"])
        )
    }

    @Test func splitsContractChangesWithinHelloLimit() {
        #expect(LocalDoorContract.changesLimit == 256)
        #expect(LocalDoorContract.changes.count <= LocalDoorContract.changesLimit)
        #expect(Set(LocalDoorContract.changes).isDisjoint(with: Set(LocalDoorContract.laterChanges)))
        #expect(
            LocalDoorContract.allChanges
                == (LocalDoorContract.changes + LocalDoorContract.laterChanges).sorted()
        )
        #expect(
            PhoneChangeNames.listed(
                inWelcome: [
                    "changes": LocalDoorContract.changes,
                    "laterChanges": LocalDoorContract.laterChanges,
                ]
            ).sorted() == LocalDoorContract.allChanges
        )

        let expectedChanges = [
            PhoneContract.cardDrafts,
            PhoneContract.takeBackMessage,
            PhoneContract.sentPictures,
            PhoneContract.sentFiles,
            PhoneContract.homeUpdate,
            PhoneContract.crewGrouping,
            PhoneContract.ownThemesWorked,
            PhoneContract.catchUpShown,
            PhoneContract.removalNotice,
            "later-changes",
        ]
        let all = Set(LocalDoorContract.allChanges)
        for name in expectedChanges {
            #expect(all.contains(name))
        }
    }

    @Test func separatesHomeChannelsFromViewsOnlyPhoneContracts() throws {
        let filteredHome = LocalDoorRequest.allCases.filter { $0.reach == .home }
        #expect(filteredHome.count == LocalDoorHomeRequest.allCases.count)
        #expect(LocalDoorRequest.homeRequests == Set(filteredHome))
        #expect(
            LocalDoorRequest.homeRequests
                == Set(LocalDoorHomeRequest.allCases.map(\.request))
        )

        for homeOnly in LocalDoorHomeRequest.allCases {
            #expect(PhoneRequest(rawValue: homeOnly.rawValue) == nil)
            #expect(PhoneCardRequest(rawValue: homeOnly.rawValue) == nil)
            #expect(PhonePanelRequest(rawValue: homeOnly.rawValue) == nil)
            let local = try #require(LocalDoorRequest(rawValue: homeOnly.rawValue))
            #expect(local.reach == .home)
            #expect(local.changes == homeOnly.changes)
            #expect(homeOnly.request == local)
        }

        for panelRequest in PhonePanelRequest.allCases {
            let local = try #require(LocalDoorRequest(rawValue: panelRequest.rawValue))
            #expect(local.reach == .views)
            #expect(local.changes == panelRequest.changes)
        }

        let representativeHomeChannels = [
            "inf:settings:appearance:set",
            "inf:settings:dictation:get",
            "inf:settings:dictation:set",
            "inf:settings:keys:get",
            "inf:settings:keys:set",
            "inf:voice:status",
            "inf:voice:ensure-model",
            "inf:voice:primed",
            "inf:observe:enabled",
            "inf:update:status",
            "inf:own-window:here",
            "inf:own-window:answer",
            "inf:presence:get",
            "inf:presence:set",
        ]
        for channel in representativeHomeChannels {
            let homeRequest = try #require(LocalDoorHomeRequest(rawValue: channel))
            let localRequest = try #require(LocalDoorRequest(rawValue: channel))
            #expect(localRequest.reach == .home)
            #expect(homeRequest.request == localRequest)
            #expect(PhoneRequest(rawValue: channel) == nil)
        }

        let representativeViewsChannels = [
            "inf:app:healthcheck",
            "inf:converse",
            "inf:cards:list",
            "inf:tasks:board",
            "inf:window:front",
            "inf:window:someone-here",
        ]
        for channel in representativeViewsChannels {
            let localRequest = try #require(LocalDoorRequest(rawValue: channel))
            #expect(localRequest.reach == .views)
            #expect(LocalDoorHomeRequest(rawValue: channel) == nil)
        }

        for workChannel in ["inf:work:ready", "inf:working-copy:create", "inf:work:progress"] {
            #expect(LocalDoorRequest(rawValue: workChannel) == nil)
            #expect(LocalDoorHomeRequest(rawValue: workChannel) == nil)
        }
    }

    @Test func exposesAllCorePushChannelsAndExcludesHostOnlyPushes() throws {
        #expect(LocalDoorPush.allCases.count >= 38)

        for push in PhonePanelRequest.pushes {
            #expect(LocalDoorPush(rawValue: push) != nil)
        }

        for corePush in [
            "inf:event",
            "inf:cards",
            "inf:cards:draft",
            "inf:tasks",
            "inf:tasks:delta",
            "inf:settings:dictation",
            "inf:voice:progress",
            "inf:own-window:ask",
            "inf:presence:dock",
            "inf:update:asked",
        ] {
            let parsed = try #require(LocalDoorPush(rawValue: corePush))
            #expect(parsed.rawValue == corePush)
        }

        for hostPush in [
            "inf:events",
            "inf:cards:notified",
            "inf:keyboard:command",
            "inf:window:state",
        ] {
            #expect(LocalDoorPush(rawValue: hostPush) == nil)
        }
    }
}
