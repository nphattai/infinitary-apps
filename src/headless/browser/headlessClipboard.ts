import { hostPlatform } from "@core/platform";
import koffi from "koffi";
import type { PageClipboard } from "../../main/host/pageProtocol";

const MAC_TEXT_TYPE = "public.utf8-plain-text";
const MAC_HTML_TYPE = "public.html";
const MAC_RTF_TYPE = "public.rtf";
const MAC_PNG_TYPE = "public.png";
const MAC_TIFF_TYPE = "public.tiff";
const KEPT_MAC_TYPES = new Set([
  MAC_TEXT_TYPE,
  MAC_HTML_TYPE,
  MAC_RTF_TYPE,
  MAC_PNG_TYPE,
  MAC_TIFF_TYPE,
]);
const SECRET_MARKERS = new Set([
  "org.nspasteboard.ConcealedType",
  "org.nspasteboard.TransientType",
]);

/** No-op clipboard for platforms or isolated tests that must not touch the system pasteboard. */
export const NO_CLIPBOARD: PageClipboard = {
  readText: () => "",
  keep: () => undefined,
  clear: () => undefined,
  empty: () => true,
};

type MacPasteboardBinding = {
  readText: () => string;
  types: () => string[];
  readData: (typeName: string) => Buffer | null;
  writeEntries: (entries: Array<[string, Buffer]>) => void;
  clear: () => void;
};

let cachedBinding: MacPasteboardBinding | null | undefined;

function bindMacPasteboard(): MacPasteboardBinding | null {
  if (cachedBinding !== undefined) return cachedBinding;
  if (hostPlatform() !== "darwin") {
    cachedBinding = null;
    return null;
  }
  try {
    const objc = koffi.load("/usr/lib/libobjc.A.dylib");
    koffi.load("/System/Library/Frameworks/AppKit.framework/AppKit");
    const getClass = objc.func("objc_getClass", "void *", ["str"]);
    const selector = objc.func("sel_registerName", "void *", ["str"]);
    const send = objc.func("objc_msgSend", "void *", ["void *", "void *"]);
    const sendLong = objc.func("objc_msgSend", "long", ["void *", "void *"]);
    const sendObject = objc.func("objc_msgSend", "void *", ["void *", "void *", "void *"]);
    const sendCString = objc.func("objc_msgSend", "void *", ["void *", "void *", "str"]);
    const sendIndex = objc.func("objc_msgSend", "void *", ["void *", "void *", "ulong"]);
    const sendSetData = objc.func("objc_msgSend", "uint8", [
      "void *",
      "void *",
      "void *",
      "void *",
    ]);
    const sendDataWithBytes = objc.func("objc_msgSend", "void *", [
      "void *",
      "void *",
      "void *",
      "ulong",
    ]);
    const sendBytesPtr = objc.func("objc_msgSend", "void *", ["void *", "void *"]);
    const utf8 = objc.func("objc_msgSend", "str", ["void *", "void *"]);

    const NSString = getClass("NSString");
    const NSData = getClass("NSData");
    const NSPasteboard = getClass("NSPasteboard");
    const string = (text: string) =>
      sendCString(send(NSString, selector("alloc")), selector("initWithUTF8String:"), text);
    const release = (object: unknown) => {
      if (object != null) send(object, selector("release"));
    };
    const board = () => send(NSPasteboard, selector("generalPasteboard"));
    const nsTypes = new Map<string, unknown>();
    const nsType = (name: string) => {
      let cached = nsTypes.get(name);
      if (cached === undefined) {
        cached = string(name);
        nsTypes.set(name, cached);
      }
      return cached;
    };

    cachedBinding = {
      readText: () => {
        const value = sendObject(board(), selector("stringForType:"), nsType(MAC_TEXT_TYPE));
        if (value == null) return "";
        const raw = utf8(value, selector("UTF8String"));
        return typeof raw === "string" ? raw : "";
      },
      types: () => {
        const list = send(board(), selector("types"));
        const count = list == null ? 0 : Number(sendLong(list, selector("count")));
        const names: string[] = [];
        for (let at = 0; at < count; at += 1) {
          const item = sendIndex(list, selector("objectAtIndex:"), at);
          if (item != null) names.push(String(utf8(item, selector("UTF8String"))));
        }
        return names;
      },
      readData: (typeName: string) => {
        const data = sendObject(board(), selector("dataForType:"), nsType(typeName));
        if (data == null) return null;
        const length = Number(sendLong(data, selector("length")));
        if (!Number.isFinite(length) || length <= 0) return Buffer.alloc(0);
        const bytes = sendBytesPtr(data, selector("bytes"));
        if (bytes == null) return null;
        return Buffer.from(koffi.decode(bytes, koffi.array("uint8", length)) as number[]);
      },
      writeEntries: (entries: Array<[string, Buffer]>) => {
        const pb = board();
        sendLong(pb, selector("clearContents"));
        for (const [typeName, buf] of entries) {
          const nsData = sendDataWithBytes(
            NSData,
            selector("dataWithBytes:length:"),
            buf,
            buf.length,
          );
          if (nsData != null)
            sendSetData(pb, selector("setData:forType:"), nsData, nsType(typeName));
        }
      },
      clear: () => {
        sendLong(board(), selector("clearContents"));
      },
    };
    // Keep release helper referenced if needed later.
    void release;
    return cachedBinding;
  } catch {
    cachedBinding = null;
    return null;
  }
}

/**
 * Headless `PageClipboard`: uses AppKit `NSPasteboard` via `koffi` on macOS
 * (no Electron dependency) and falls back to `NO_CLIPBOARD` elsewhere.
 */
export function createHeadlessPageClipboard(): PageClipboard {
  const mac = bindMacPasteboard();
  if (!mac) return NO_CLIPBOARD;
  return {
    readText: () => mac.readText(),
    keep: () => {
      const types = mac.types();
      if (types.length === 0) return undefined;
      if (types.some((type) => SECRET_MARKERS.has(type))) return undefined;
      if (!types.every((type) => KEPT_MAC_TYPES.has(type))) return undefined;
      const saved: Array<[string, Buffer]> = [];
      for (const type of types) {
        const buf = mac.readData(type);
        if (buf !== null) saved.push([type, buf]);
      }
      if (saved.length === 0) return undefined;
      return () => mac.writeEntries(saved);
    },
    clear: () => mac.clear(),
    empty: () => mac.types().length === 0,
  };
}
