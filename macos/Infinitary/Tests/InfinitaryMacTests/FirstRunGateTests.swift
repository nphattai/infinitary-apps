import AppKit
import Foundation
import InfinitaryKit
import InfinitaryUI
import SwiftUI
import Testing
@testable import InfinitaryMacCore

@MainActor
private final class MockFirstRunTransport: FirstRunGateTransport {
    var firstRun = FirstRunView(gateOpen: true, untouched: true)
    var providers: [ProviderView] = [
        ProviderView(id: "openai-codex", name: "Codex", tier: "subscription", authTypes: ["oauth"]),
        ProviderView(id: "openrouter", name: "OpenRouter", tier: "key", authTypes: ["api_key"]),
    ]
    var accounts: [AccountView] = []
    var addCalls: [(String, String, String?)] = []
    var replyAuthPromptCalls: [(String, String?)] = []
    var openedURLs: [URL] = []
    var recheckResult = CustomApiCheckView(accountId: "custom-1", label: "My Server", models: [])
    var homeAtResult: HomeAtAnswer = .started(
        address: "user@mac.local",
        name: "Mac",
        user: "user",
        lingerOff: false,
        waitsForLogin: false,
        isPrivate: true
    )
    var linkAtResult: LinkAtAnswer = .link(link: "infinitary://join?token=abc", host: "mac.local")

    func fetchFirstRun() async throws -> FirstRunView { firstRun }
    func fetchProviders() async throws -> [ProviderView] { providers }
    func fetchAccounts() async throws -> [AccountView] { accounts }
    func addAccount(providerId: String, authType: String, enterpriseHost: String?) async throws {
        addCalls.append((providerId, authType, enterpriseHost))
    }
    func replyAuthPrompt(promptId: String, value: String?) async throws {
        replyAuthPromptCalls.append((promptId, value))
    }
    func cancelAuth() async throws {}
    func refreshQuota() async throws {}
    func recheckCustomAccount(_ accountId: String) async throws -> CustomApiCheckView { recheckResult }
    func startNearbyDiscovery(_ active: Bool) async throws -> NearbyMacsView {
        NearbyMacsView(state: active ? .looking : .off, user: "tai", macs: [])
    }
    func setupHomeAt(address: String, options: [String: Any]) async throws -> HomeAtAnswer {
        homeAtResult
    }
    func cancelHomeAt(address: String) async throws {}
    func linkAt(address: String, options: [String: Any]) async throws -> LinkAtAnswer {
        linkAtResult
    }
    func bringWindowToFront() {}
    func openExternal(_ url: URL) -> Bool {
        openedURLs.append(url)
        return true
    }
}

@Suite("F12 FirstRunGate")
struct FirstRunGateTests {
    @MainActor
    @Test func gateChoiceNavigationAndBackReset() async {
        let transport = MockFirstRunTransport()
        let store = FirstRunGateStore(transport: transport)
        await store.refresh(reduceMotion: true)

        #expect(store.shown == true)
        #expect(store.isOpen == true)
        #expect(store.picked == nil)

        store.pick(.here)
        #expect(store.picked == .here)

        store.pick(.another)
        #expect(store.picked == .another)

        store.pick(nil)
        #expect(store.picked == nil)
    }

    @MainActor
    @Test func freshCheckOverridesChoicesAndReportsFailure() async {
        let transport = MockFirstRunTransport()
        let check = FreshCheck(accountId: "custom-1", label: "Local LLM", models: ["llama3"])
        transport.firstRun = FirstRunView(gateOpen: true, freshCheck: check)
        transport.recheckResult = CustomApiCheckView(
            accountId: "custom-1",
            label: "Local LLM",
            models: [CustomApiModelCheck(id: "llama3", failure: "Connection refused")]
        )

        let store = FirstRunGateStore(transport: transport)
        await store.refresh(reduceMotion: true)
        #expect(store.effectiveChoice == nil)

        await store.recheckFresh(check)
        #expect(store.freshCheckError == "llama3: Connection refused")
    }

    @MainActor
    @Test func gateDissolveKeepsShownUntilCompleteAndResetsPicked() async throws {
        let transport = MockFirstRunTransport()
        let store = FirstRunGateStore(transport: transport)
        await store.refresh(reduceMotion: false)
        store.pick(.here)
        #expect(store.shown == true)

        transport.firstRun = FirstRunView(welcomedAt: 1000, firstTurnAt: nil, gateOpen: false)
        await store.refresh(reduceMotion: false)

        #expect(store.isOpen == false)
        #expect(store.dissolving == true)
        #expect(store.shown == true)

        try await Task.sleep(for: .milliseconds(750))
        let deadline = ContinuousClock.now + .seconds(2)
        while store.dissolving, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.dissolving == false)
        #expect(store.shown == false)
        #expect(store.picked == nil)
    }

    @Test func decodesRealSharedCustomApiNearbyMacsHomeAtAndLinkAtPayloads() throws {
        let customJson = Data("""
        {
          "accountId": "fm-custom-0123456789abcdef",
          "label": "My Local Server",
          "baseUrl": "http://127.0.0.1:11434/v1",
          "mode": "local",
          "protocol": "openai-completions",
          "keyPresent": false,
          "noKey": true,
          "headers": [],
          "enabled": true,
          "allowStorageDefault": false,
          "certificates": [],
          "models": [
            {
              "id": "llama3",
              "context": 8192,
              "output": 4096,
              "checked": true,
              "state": "unreachable",
              "failure": "Connection refused"
            }
          ]
        }
        """.utf8)
        let custom = try JSONDecoder().decode(CustomApiCheckView.self, from: customJson)
        #expect(custom.accountId == "fm-custom-0123456789abcdef")
        #expect(custom.label == "My Local Server")
        #expect(custom.models.first?.failure == "Connection refused")

        let nearbyJson = Data("""
        {
          "state": "looking",
          "user": "tai",
          "macs": [{ "name": "Studio", "at": "studio.local" }]
        }
        """.utf8)
        let nearby = try JSONDecoder().decode(NearbyMacsView.self, from: nearbyJson)
        #expect(nearby.state == .looking)
        #expect(nearby.user == "tai")
        #expect(nearby.macs == [NearbyMacEntry(name: "Studio", at: "studio.local")])
        #expect(nearby.macs.first?.address(forUser: nearby.user) == "tai@studio.local")

        let confirmAnswer = try JSONDecoder().decode(
            HomeAtAnswer.self,
            from: Data(#"{"asks":"confirm","address":"tai@studio.local","line":"ssh-ed25519 AAAAC3"}"#.utf8)
        )
        #expect(confirmAnswer == .confirm(address: "tai@studio.local", line: "ssh-ed25519 AAAAC3"))

        let passwordAnswer = try JSONDecoder().decode(
            HomeAtAnswer.self,
            from: Data(#"{"asks":"password","address":"tai@studio.local","user":"tai","wrong":true}"#.utf8)
        )
        #expect(passwordAnswer == .password(address: "tai@studio.local", user: "tai", wrong: true))

        let accountAnswer = try JSONDecoder().decode(
            HomeAtAnswer.self,
            from: Data(#"{"asks":"account","address":"root@studio.local","name":"Studio"}"#.utf8)
        )
        #expect(accountAnswer == .account(address: "root@studio.local", name: "Studio"))

        let runsAnswer = try JSONDecoder().decode(
            HomeAtAnswer.self,
            from: Data(#"{"asks":"runs","address":"tai@studio.local","name":"Studio"}"#.utf8)
        )
        #expect(runsAnswer == .runs(address: "tai@studio.local", name: "Studio"))

        let refusedAnswer = try JSONDecoder().decode(
            HomeAtAnswer.self,
            from: Data(#"{"refused":"needs-tools","step":"look","name":"LinuxBox","missing":["git","xvfb"],"changed":true}"#.utf8)
        )
        #expect(refusedAnswer == .refused(reason: "needs-tools", step: "look", name: "LinuxBox", missing: ["git", "xvfb"], changed: true, reach: nil))

        let startedAnswer = try JSONDecoder().decode(
            HomeAtAnswer.self,
            from: Data(#"{"started":true,"address":"infinitary@studio.local","name":"Studio","user":"infinitary","lingerOff":false,"waitsForLogin":false,"private":true}"#.utf8)
        )
        #expect(startedAnswer == .started(address: "infinitary@studio.local", name: "Studio", user: "infinitary", lingerOff: false, waitsForLogin: false, isPrivate: true))

        let linkAnswer = try JSONDecoder().decode(
            LinkAtAnswer.self,
            from: Data(#"{"link":"infinitary://join?token=xyz","host":"studio.local"}"#.utf8)
        )
        #expect(linkAnswer == .link(link: "infinitary://join?token=xyz", host: "studio.local"))
    }

    @MainActor
    @Test func eventPushReadsTypeFieldAndLinkAtUpdatesStore() async throws {
        let transport = MockFirstRunTransport()
        let store = FirstRunGateStore(transport: transport)
        await store.refresh(reduceMotion: true)
        #expect(store.isOpen == true)

        transport.firstRun = FirstRunView(welcomedAt: 1000, firstTurnAt: nil, gateOpen: false)
        let eventPayload = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"{"type":"personalized","text":"Switched theme"}"#.utf8)
        )
        store.handlePush(channel: "inf:event", payload: eventPayload)

        let deadline = ContinuousClock.now + .seconds(2)
        while store.isOpen, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.isOpen == false)

        await store.linkAt(address: "tai@studio.local")
        #expect(store.joinAddress == "tai@studio.local")
        #expect(store.linkAtAnswer == .link(link: "infinitary://join?token=abc", host: "mac.local"))
    }

    @MainActor
    @Test func authPromptReplyPreservesNullSecondElementOnCancelAndStringOnSubmit() async throws {
        let nilArgs = LocalDoorFirstRunTransport.authPromptReplyArgs(promptId: "prompt-1", value: nil)
        #expect(nilArgs.count == 2)
        #expect((nilArgs[0] as? String) == "prompt-1")
        #expect(nilArgs[1] is NSNull)
        let nilJson = try JSONSerialization.data(withJSONObject: nilArgs)
        #expect(String(data: nilJson, encoding: .utf8) == #"["prompt-1",null]"#)

        let valueArgs = LocalDoorFirstRunTransport.authPromptReplyArgs(promptId: "prompt-1", value: "secret-code")
        #expect(valueArgs.count == 2)
        let valueJson = try JSONSerialization.data(withJSONObject: valueArgs)
        #expect(String(data: valueJson, encoding: .utf8) == #"["prompt-1","secret-code"]"#)

        let transport = MockFirstRunTransport()
        let store = FirstRunGateStore(transport: transport)
        let promptPayload = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"{"promptId":"p-cancel","providerId":"anthropic","kind":"text","message":"Paste code"}"#.utf8)
        )
        store.handlePush(channel: LocalDoorPush.authPrompt.rawValue, payload: promptPayload)
        #expect(store.prompt?.promptId == "p-cancel")

        await store.answerPrompt(nil)
        #expect(store.prompt == nil)
        try #require(transport.replyAuthPromptCalls.count == 1)
        #expect(transport.replyAuthPromptCalls[0].0 == "p-cancel")
        #expect(transport.replyAuthPromptCalls[0].1 == nil)

        let promptPayload2 = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"{"promptId":"p-submit","providerId":"anthropic","kind":"text","message":"Paste code"}"#.utf8)
        )
        store.handlePush(channel: LocalDoorPush.authPrompt.rawValue, payload: promptPayload2)
        await store.answerPrompt("secret-code")
        try #require(transport.replyAuthPromptCalls.count == 2)
        #expect(transport.replyAuthPromptCalls[1].0 == "p-submit")
        #expect(transport.replyAuthPromptCalls[1].1 == "secret-code")
    }

    @MainActor
    @Test func selectPromptDecodesOptionsAnswersSelectedIdAndOpensNoticeURL() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)

        let transport = MockFirstRunTransport()
        let store = FirstRunGateStore(transport: transport)
        await store.refresh(reduceMotion: true)
        store.pick(.here)

        let selectPayload = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"""
            {
              "promptId": "p-select",
              "providerId": "openai-codex",
              "kind": "select",
              "message": "Select OpenAI Codex login method:",
              "options": [
                { "id": "chatgpt", "label": "ChatGPT Plus/Pro" },
                { "id": "api_key", "label": "API Key", "description": "Pay per token" }
              ]
            }
            """#.utf8)
        )
        store.handlePush(channel: LocalDoorPush.authPrompt.rawValue, payload: selectPayload)
        let prompt = try #require(store.prompt)
        #expect(prompt.kind == "select")
        #expect(prompt.options == [
            AuthPromptOption(id: "chatgpt", label: "ChatGPT Plus/Pro"),
            AuthPromptOption(id: "api_key", label: "API Key", description: "Pay per token"),
        ])

        let hosting = NSHostingView(rootView: AnyView(FirstRunGateView(store: store)))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.displayIfNeeded()
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        defer {
            hosting.rootView = AnyView(EmptyView())
            hosting.layoutSubtreeIfNeeded()
            window.orderOut(nil)
            window.close()
        }

        let noticePayload = try JSONDecoder().decode(
            PhoneJSON.self,
            from: Data(#"{"providerId":"openai-codex","kind":"auth_url","message":"Sign in in browser","url":"https://auth.openai.com/authorize"}"#.utf8)
        )
        store.handlePush(channel: LocalDoorPush.authNotice.rawValue, payload: noticePayload)
        #expect(store.openAuthURL("https://auth.openai.com/authorize") == true)
        #expect(transport.openedURLs == [URL(string: "https://auth.openai.com/authorize")!])

        await store.answerPrompt("chatgpt")
        #expect(store.prompt == nil)
        try #require(transport.replyAuthPromptCalls.count == 1)
        #expect(transport.replyAuthPromptCalls[0].0 == "p-select")
        #expect(transport.replyAuthPromptCalls[0].1 == "chatgpt")

        store.handlePush(channel: LocalDoorPush.authPrompt.rawValue, payload: selectPayload)
        await store.answerPrompt(nil)
        try #require(transport.replyAuthPromptCalls.count == 2)
        #expect(transport.replyAuthPromptCalls[1].0 == "p-select")
        #expect(transport.replyAuthPromptCalls[1].1 == nil)
    }
}
