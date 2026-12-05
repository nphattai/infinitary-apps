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
/** Legacy Cocoa/Carbon pasteboard aliases synthesized automatically by AppKit beside canonical UTIs. */
const KEPT_MAC_ALIAS_TYPES = new Set([
  "NSStringPboardType",
  "public.utf16-external-plain-text",
  "public.utf16-plain-text",
  "CorePasteboardFlavorType 0x75743136",
  "Apple HTML pasteboard type",
  "NSHTMLPboardType",
  "NeXT Rich Text Format v1.0 pasteboard type",
  "NSRTFPboardType",
  "Apple PNG pasteboard type",
  "NeXT TIFF v4.0 pasteboard type",
  "NSTIFFPboardType",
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

export type MacPasteboardBinding = {
  readText: () => string;
  types: () => string[];
  readData: (typeName: string) => Buffer | null;
  writeEntries: (entries: Array<[string, Buffer]>) => void;
  clear: () => void;
};

/** Decodes native byte pointer directly to a Node `Buffer` via `Uint8Array` without boxing `number[]`. */
export function decodeNativeBytes(bytes: unknown, length: number): Buffer {
  if (!Number.isFinite(length) || length <= 0) return Buffer.alloc(0);
  const raw = koffi.decode(bytes, "uint8", length) as Uint8Array;
  return Buffer.from(raw.buffer, raw.byteOffset, raw.byteLength);
}

type MacObjCRuntime = {
  withPool: <T>(fn: () => T) => T;
  NSPasteboard: unknown;
  selector: (name: string) => unknown;
  send: (target: unknown, sel: unknown) => unknown;
  bindBoard: (board: () => unknown) => MacPasteboardBinding;
};

let cachedRuntime: MacObjCRuntime | null | undefined;
let cachedBinding: MacPasteboardBinding | null | undefined;

function loadMacObjCRuntime(): MacObjCRuntime | null {
  if (cachedRuntime !== undefined) return cachedRuntime;
  if (hostPlatform() !== "darwin") {
    cachedRuntime = null;
    return null;
  }
  try {
    const objc = koffi.load("/usr/lib/libobjc.A.dylib");
    koffi.load("/System/Library/Frameworks/AppKit.framework/AppKit");
    const poolPush = objc.func("objc_autoreleasePoolPush", "void *", []);
    const poolPop = objc.func("objc_autoreleasePoolPop", "void", ["void *"]);
    const withPool = <T>(fn: () => T): T => {
      const pool = poolPush();
      try {
        return fn();
      } finally {
        poolPop(pool);
      }
    };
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
    const selAlloc = selector("alloc");
    const selInitWithUTF8String = selector("initWithUTF8String:");
    const selStringForType = selector("stringForType:");
    const selUTF8String = selector("UTF8String");
    const selTypes = selector("types");
    const selCount = selector("count");
    const selObjectAtIndex = selector("objectAtIndex:");
    const selDataForType = selector("dataForType:");
    const selLength = selector("length");
    const selBytes = selector("bytes");
    const selClearContents = selector("clearContents");
    const selDataWithBytesLength = selector("dataWithBytes:length:");
    const selSetDataForType = selector("setData:forType:");

    const string = (text: string) =>
      sendCString(send(NSString, selAlloc), selInitWithUTF8String, text);
    const nsTypes = new Map<string, unknown>();
    const nsType = (name: string) => {
      let cached = nsTypes.get(name);
      if (cached === undefined) {
        cached = string(name);
        nsTypes.set(name, cached);
      }
      return cached;
    };

    const bindBoard = (board: () => unknown): MacPasteboardBinding => ({
      readText: () =>
        withPool(() => {
          const pb = board();
          if (pb == null) return "";
          const value = sendObject(pb, selStringForType, nsType(MAC_TEXT_TYPE));
          if (value == null) return "";
          const raw = utf8(value, selUTF8String);
          return typeof raw === "string" ? raw : "";
        }),
      types: () =>
        withPool(() => {
          const pb = board();
          if (pb == null) return [];
          const list = send(pb, selTypes);
          const count = list == null ? 0 : Number(sendLong(list, selCount));
          if (!Number.isFinite(count) || count <= 0) return [];
          const names: string[] = [];
          for (let at = 0; at < count; at += 1) {
            const item = sendIndex(list, selObjectAtIndex, at);
            if (item == null) continue;
            const raw = utf8(item, selUTF8String);
            if (typeof raw === "string" && raw.length > 0) names.push(raw);
          }
          return names;
        }),
      readData: (typeName: string) =>
        withPool(() => {
          const pb = board();
          if (pb == null) return null;
          const data = sendObject(pb, selDataForType, nsType(typeName));
          if (data == null) return null;
          const length = Number(sendLong(data, selLength));
          if (!Number.isFinite(length) || length <= 0) return Buffer.alloc(0);
          const bytes = sendBytesPtr(data, selBytes);
          if (bytes == null) return null;
          return decodeNativeBytes(bytes, length);
        }),
      writeEntries: (entries: Array<[string, Buffer]>) =>
        withPool(() => {
          const pb = board();
          if (pb == null) return;
          sendLong(pb, selClearContents);
          for (const [typeName, buf] of entries) {
            const nsData = sendDataWithBytes(NSData, selDataWithBytesLength, buf, buf.length);
            if (nsData != null) sendSetData(pb, selSetDataForType, nsData, nsType(typeName));
          }
        }),
      clear: () =>
        withPool(() => {
          const pb = board();
          if (pb != null) sendLong(pb, selClearContents);
        }),
    });

    cachedRuntime = { withPool, NSPasteboard, selector, send, bindBoard };
    return cachedRuntime;
  } catch {
    cachedRuntime = null;
    return null;
  }
}

function bindMacPasteboard(): MacPasteboardBinding | null {
  if (cachedBinding !== undefined) return cachedBinding;
  const runtime = loadMacObjCRuntime();
  if (!runtime) {
    cachedBinding = null;
    return null;
  }
  const selGeneralPasteboard = runtime.selector("generalPasteboard");
  cachedBinding = runtime.bindBoard(() => runtime.send(runtime.NSPasteboard, selGeneralPasteboard));
  return cachedBinding;
}

export function createPageClipboardFromBinding(mac: MacPasteboardBinding): PageClipboard {
  return {
    readText: () => mac.readText(),
    keep: () => {
      const types = mac.types();
      if (types.length === 0) return undefined;
      if (types.some((type) => SECRET_MARKERS.has(type))) return undefined;
      if (!types.every((type) => KEPT_MAC_TYPES.has(type) || KEPT_MAC_ALIAS_TYPES.has(type))) {
        return undefined;
      }
      const saved: Array<[string, Buffer]> = [];
      for (const type of types) {
        if (!KEPT_MAC_TYPES.has(type)) continue;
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

/**
 * Headless `PageClipboard`: uses AppKit `NSPasteboard` via `koffi` on macOS
 * (no Electron dependency) and falls back to `NO_CLIPBOARD` elsewhere.
 */
export function createHeadlessPageClipboard(): PageClipboard {
  const mac = bindMacPasteboard();
  if (!mac) return NO_CLIPBOARD;
  return createPageClipboardFromBinding(mac);
}

/**
 * Isolated macOS `NSPasteboard.pasteboardWithUniqueName()` instance for tests
 * so pasteboard round-trips never mutate the user's real general pasteboard.
 */
export function createIsolatedMacClipboardForTest(): {
  clipboard: PageClipboard;
  binding: MacPasteboardBinding;
  dispose: () => void;
} | null {
  const runtime = loadMacObjCRuntime();
  if (!runtime) return null;
  const selUnique = runtime.selector("pasteboardWithUniqueName");
  const selRetain = runtime.selector("retain");
  const selRelease = runtime.selector("release");
  const selReleaseGlobally = runtime.selector("releaseGlobally");
  const pb = runtime.withPool(() => {
    const created = runtime.send(runtime.NSPasteboard, selUnique);
    if (created != null) runtime.send(created, selRetain);
    return created;
  });
  if (pb == null) return null;
  let disposed = false;
  const binding = runtime.bindBoard(() => (disposed ? null : pb));
  return {
    clipboard: createPageClipboardFromBinding(binding),
    binding,
    dispose: () => {
      if (disposed) return;
      disposed = true;
      runtime.withPool(() => {
        runtime.send(pb, selReleaseGlobally);
        runtime.send(pb, selRelease);
      });
    },
  };
}
