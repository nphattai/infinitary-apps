import Foundation
import InfinitaryKit
@preconcurrency import WebKit

/// INF-804 / INF-1338: whether a shown card's body stopped answering. The host looks every two seconds and pings;
/// three looks in a row that heard nothing since the one before are a stall.
public struct CardWatchdog: Equatable, Sendable {
    public enum Look: Equatable, Sendable { case wait, ping(Int), stalled }
    private var sent = 0
    private var heard = 0
    private var answered = 0
    private var missed = 0
    private var born = false
    private var running = false

    public init() {}

    public mutating func look(shown: Bool) -> Look {
        guard shown else { missed = 0; return .wait }
        // INF-2076: a loaded page that has run nothing yet is WebKit still starting it, as a page still loading is. On a
        // busy iPad the page waited 7.9 seconds for WebKit's own GPU process before it ran the card's mount or a ping.
        if running {
            // A stall is a card that answered nothing since the last look; a slow answer is still an answer.
            if heard >= sent || heard > answered { missed = 0 } else { missed += 1 }
            answered = heard
            if missed >= 3 { return .stalled }
        }
        sent += 1
        return .ping(sent)
    }

    /// The page ran the card's mount, which tells the host before it builds the body, so from here a card that stops
    /// answering is the card's own, a body whose script loops as it loads included.
    public mutating func pageMounted() { running = true }

    /// Until the body's frame can answer, the card's page answers each ping for it. A body still loading on a busy device
    /// is never counted, and one that wedges as it loads stops its page answering too, since the frame runs on its page's thread.
    public mutating func pageAnswered(_ seq: Int) { running = true; if !born { heard = max(heard, seq) } }

    /// The body's bridge is listening. Its first word answers every ping before it; from here only its own pongs count.
    public mutating func bodyReady() { running = true; born = true; heard = sent }

    public mutating func bodyAnswered(_ seq: Int) { heard = max(heard, seq) }
}

/// INF-3468: the body's focused text box, read in a content world of its own from every frame of the card's page, as
/// `CardClaims` reads its sideways controls, invisible to the body's own scripts. A box is an input that takes typed
/// words, a text area or an editable element; anything else that holds the focus reports none.
@MainActor public enum CardFocus {
    public static let world = WKContentWorld.world(name: "card-focus")
    public static let handler = "cardFocus"

    public static let script = WKUserScript(source: """
    (() => {
      if (window === window.top) return;
      const unTyped = new Set(["button", "checkbox", "color", "file", "hidden", "image", "radio", "range", "reset", "submit"]);
      const typed = (element) => !!element && (element.localName === "textarea" || element.isContentEditable
        || (element.localName === "input" && !unTyped.has(element.type)));
      let queued = false, last = "";
      const measure = () => {
        queued = false;
        const element = document.activeElement;
        let box = null;
        if (typed(element)) {
          const rect = element.getBoundingClientRect();
          // Rounded outward, so the box's reported foot is never above the edge the screen draws, which the margin is under.
          if (rect.width > 0 && rect.height > 0) {
            const left = Math.floor(rect.left), top = Math.floor(rect.top);
            box = [left, top, Math.ceil(rect.right) - left, Math.ceil(rect.bottom) - top];
          }
        }
        const said = JSON.stringify(box);
        if (said === last) return;
        last = said;
        try { window.webkit.messageHandlers.\(handler).postMessage(box ?? []); } catch {}
      };
      const queue = () => { if (!queued) { queued = true; requestAnimationFrame(measure); } };
      addEventListener("focusin", queue, true);
      addEventListener("focusout", queue, true);
      addEventListener("input", queue, true);
      new ResizeObserver(queue).observe(document.documentElement);
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: world)
}

@MainActor public final class CardFocusReader: NSObject, WKScriptMessageHandler {
    public override init() { super.init() }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !message.frameInfo.isMainFrame, let body = message.webView as? CardBodyView,
              let box = message.body as? [NSNumber] else { return }
        body.focusedBox = box.count == 4
            ? CGRect(x: box[0].doubleValue, y: box[1].doubleValue, width: box[2].doubleValue, height: box[3].doubleValue) : nil
    }
}

/// A closed file-name namespace, served from the bundle or pinned connection, never a path or URL fetch.
@MainActor public final class CardAssets: NSObject, WKURLSchemeHandler {
    private let session: ReadOnlySession
    private let resourceBundle: Bundle
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var cache: [String: (Data, String)] = [:]

    public init(session: ReadOnlySession, resourceBundle: Bundle = .main) {
        self.session = session
        self.resourceBundle = resourceBundle
        super.init()
    }

    public static func resourceURL(for name: String, withExtension ext: String, resourceBundle: Bundle = .main) -> URL? {
        resourceBundle.url(forResource: name, withExtension: ext)
            ?? Bundle.module.url(forResource: name, withExtension: ext)
            ?? Bundle.main.url(forResource: name, withExtension: ext)
    }

    public func cancel() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        cache.removeAll()
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        tasks.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        tasks[key] = Task {
            do {
                guard let url = urlSchemeTask.request.url, urlSchemeTask.request.httpMethod == "GET" else { throw PhoneError.invalidReply }
                let (data, type) = try await load(url)
                guard !Task.isCancelled, tasks[key] != nil else { return }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                    "Content-Type": type, "Content-Length": String(data.count), "Access-Control-Allow-Origin": "*", "X-Content-Type-Options": "nosniff",
                ])!
                urlSchemeTask.didReceive(response); urlSchemeTask.didReceive(data); urlSchemeTask.didFinish()
            } catch {
                if !Task.isCancelled, tasks[key] != nil { urlSchemeTask.didFailWithError(error) }
            }
            tasks.removeValue(forKey: key)
        }
    }

    public func load(_ url: URL) async throws -> (Data, String) {
        if let cached = cache[url.absoluteString] { return cached }
        guard url.scheme == "app-frame", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil, url.pathComponents.count == 2 else { throw PhoneError.invalidReply }
        let name = url.lastPathComponent
        let result: (Data, String)
        if url.host == "runtime", name == "CardHost.generated.js" {
            guard let file = Self.resourceURL(for: "CardHost.generated", withExtension: "js", resourceBundle: resourceBundle) else { throw PhoneError.invalidReply }
            result = (try Data(contentsOf: file), "text/javascript")
        } else if url.host == "fonts", name.range(of: "^[a-z0-9-]+\\.woff2$", options: .regularExpression) != nil {
            guard let file = Self.resourceURL(for: String(name.dropLast(6)), withExtension: "woff2", resourceBundle: resourceBundle) else { throw PhoneError.invalidReply }
            result = (try Data(contentsOf: file), "font/woff2")
        } else {
            let kind: PhoneCardRequest
            let extensions: String
            switch url.host {
            case "images": kind = .picture; extensions = "png|jpg|webp"
            case "typefaces": kind = .typeface; extensions = "woff2|woff|ttf|otf"
            // A demo recording, or a card's sound clip (docs/card-authoring.md "Sound clips").
            case "media": kind = .media; extensions = "mp4|gif|m4a|mp3|wav"
            // INF-3887: a proof log is named by its own SHA-256, so its name carries 64 hex digits.
            case "logs": kind = .log; extensions = "txt|log|json"
            default: throw PhoneError.invalidReply
            }
            let digits = kind == .log ? 64 : 32
            guard name.range(of: "^[A-Za-z0-9_-]{1,64}-[0-9a-f]{\(digits)}\\.(\(extensions))$", options: .regularExpression) != nil else { throw PhoneError.invalidReply }
            var bytes = Data()
            var contentType = ""
            if kind == .media {
                var size = 1
                while bytes.count < size {
                    try Task.checkCancellation()
                    let part = try await session.read(.media, [.string(name), .number(Double(bytes.count)), .number(1_048_576)])
                    guard let total = part["size"].numeric, total > 0, total <= 16 * 1024 * 1024,
                          let data = Data(base64Encoded: part["data"].text ?? ""), !data.isEmpty else { throw PhoneError.invalidReply }
                    if bytes.count > 0 && size != Int(total) { throw PhoneError.invalidReply }
                    size = Int(total); bytes.append(data); contentType = part["contentType"].text ?? ""
                    guard bytes.count <= size else { throw PhoneError.invalidReply }
                }
            } else {
                let file = try await session.read(kind, [.string(name)])
                guard let data = Data(base64Encoded: file["data"].text ?? ""), data.count <= 8 * 1024 * 1024 else { throw PhoneError.invalidReply }
                bytes = data; contentType = file["contentType"].text ?? ""
            }
            result = (bytes, contentType)
        }
        if cache.values.reduce(0, { $0 + $1.0.count }) + result.0.count <= 32 * 1024 * 1024 { cache[url.absoluteString] = result }
        return result
    }
}
