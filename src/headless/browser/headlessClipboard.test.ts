import koffi from "koffi";
import { describe, expect, it } from "vitest";
import {
  createPageClipboardFromBinding,
  decodeNativeBytes,
  type MacPasteboardBinding,
  NO_CLIPBOARD,
} from "./headlessClipboard";

function createMemoryBinding(): MacPasteboardBinding & {
  store: Map<string, Buffer>;
} {
  const store = new Map<string, Buffer>();
  return {
    store,
    readText: () => store.get("public.utf8-plain-text")?.toString("utf8") ?? "",
    types: () => [...store.keys()],
    readData: (typeName: string) => {
      const value = store.get(typeName);
      return value ? Buffer.from(value) : null;
    },
    writeEntries: (entries) => {
      store.clear();
      for (const [typeName, buf] of entries) {
        store.set(typeName, Buffer.from(buf));
      }
    },
    clear: () => store.clear(),
  };
}

describe("headlessClipboard (S11)", () => {
  it("NO_CLIPBOARD is an inert no-op implementation", () => {
    expect(NO_CLIPBOARD.readText()).toBe("");
    expect(NO_CLIPBOARD.empty()).toBe(true);
    expect(NO_CLIPBOARD.keep()).toBeUndefined();
    expect(() => NO_CLIPBOARD.clear()).not.toThrow();
  });

  it("round-trips text and binary pasteboard entries across keep(), clear(), and restore", () => {
    const binding = createMemoryBinding();
    const clipboard = createPageClipboardFromBinding(binding);

    const pngBytes = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0xff]);
    const textBytes = Buffer.from("harbor-clipboard-text", "utf8");
    binding.writeEntries([
      ["public.utf8-plain-text", textBytes],
      ["public.png", pngBytes],
    ]);

    expect(clipboard.empty()).toBe(false);
    expect(clipboard.readText()).toBe("harbor-clipboard-text");

    const restore = clipboard.keep();
    expect(restore).toBeTypeOf("function");

    clipboard.clear();
    expect(clipboard.empty()).toBe(true);
    expect(clipboard.readText()).toBe("");

    restore?.();
    expect(clipboard.empty()).toBe(false);
    expect(clipboard.readText()).toBe("harbor-clipboard-text");
    expect(binding.readData("public.png")).toEqual(pngBytes);
  });

  it("refuses concealed, transient, or unsupported pasteboard types in keep()", () => {
    const binding = createMemoryBinding();
    const clipboard = createPageClipboardFromBinding(binding);

    binding.writeEntries([
      ["public.utf8-plain-text", Buffer.from("secret")],
      ["org.nspasteboard.ConcealedType", Buffer.alloc(0)],
    ]);
    expect(clipboard.keep()).toBeUndefined();

    binding.writeEntries([
      ["public.utf8-plain-text", Buffer.from("one-time")],
      ["org.nspasteboard.TransientType", Buffer.alloc(0)],
    ]);
    expect(clipboard.keep()).toBeUndefined();

    binding.writeEntries([["com.example.custom-type", Buffer.from([1, 2, 3])]]);
    expect(clipboard.keep()).toBeUndefined();

    binding.writeEntries([
      ["public.utf8-plain-text", Buffer.from("report.pdf")],
      ["public.file-url", Buffer.from("file:///tmp/report.pdf")],
      ["NSFilenamesPboardType", Buffer.from("plist")],
    ]);
    expect(clipboard.keep()).toBeUndefined();
  });

  it("ignores synthesized AppKit bridge aliases in keep() and restores only canonical UTIs", () => {
    const binding = createMemoryBinding();
    const clipboard = createPageClipboardFromBinding(binding);
    const pngBytes = Buffer.from([0x89, 0x50, 0x4e, 0x47]);

    binding.writeEntries([
      ["public.utf8-plain-text", Buffer.from("harbor-clipboard-text", "utf8")],
      ["NSStringPboardType", Buffer.from("legacy-string")],
      ["public.html", Buffer.from("<b>harbor</b>", "utf8")],
      ["Apple HTML pasteboard type", Buffer.from("legacy-html")],
      ["public.rtf", Buffer.from("{\\rtf1 harbor}", "utf8")],
      ["NeXT Rich Text Format v1.0 pasteboard type", Buffer.from("legacy-rtf")],
      ["public.utf16-external-plain-text", Buffer.from("utf16-ext")],
      ["CorePasteboardFlavorType 0x75743136", Buffer.from("flavor")],
      ["public.png", pngBytes],
      ["Apple PNG pasteboard type", Buffer.from("legacy-png")],
      ["NeXT TIFF v4.0 pasteboard type", Buffer.from("legacy-tiff")],
    ]);

    const restore = clipboard.keep();
    expect(restore).toBeTypeOf("function");
    clipboard.clear();
    expect(clipboard.empty()).toBe(true);

    restore?.();
    expect(binding.types()).toEqual([
      "public.utf8-plain-text",
      "public.html",
      "public.rtf",
      "public.png",
    ]);
    expect(clipboard.readText()).toBe("harbor-clipboard-text");
    expect(binding.readData("public.png")).toEqual(pngBytes);
  });

  it.runIf(process.platform === "darwin")(
    "decodes Foundation NSData bytes directly inside objc_autoreleasePoolPush/Pop without JS array boxing",
    () => {
      const objc = koffi.load("/usr/lib/libobjc.A.dylib");
      koffi.load("/System/Library/Frameworks/Foundation.framework/Foundation");
      const poolPush = objc.func("objc_autoreleasePoolPush", "void *", []);
      const poolPop = objc.func("objc_autoreleasePoolPop", "void", ["void *"]);
      const getClass = objc.func("objc_getClass", "void *", ["str"]);
      const selector = objc.func("sel_registerName", "void *", ["str"]);
      const sendLong = objc.func("objc_msgSend", "long", ["void *", "void *"]);
      const sendDataWithBytes = objc.func("objc_msgSend", "void *", [
        "void *",
        "void *",
        "void *",
        "ulong",
      ]);
      const sendBytesPtr = objc.func("objc_msgSend", "void *", ["void *", "void *"]);
      const NSData = getClass("NSData");

      expect(decodeNativeBytes(Buffer.alloc(0), 0)).toEqual(Buffer.alloc(0));

      for (const payload of [
        Buffer.from([0x2a]),
        Buffer.from([0x00, 0x89, 0x50, 0x4e, 0x47, 0xff, 0x7f, 0x01]),
      ]) {
        const pool = poolPush();
        let decoded: Buffer;
        try {
          const nsData = sendDataWithBytes(
            NSData,
            selector("dataWithBytes:length:"),
            payload,
            payload.length,
          );
          const length = Number(sendLong(nsData, selector("length")));
          const ptr = sendBytesPtr(nsData, selector("bytes"));
          decoded = decodeNativeBytes(ptr, length);
        } finally {
          poolPop(pool);
        }
        expect(Buffer.isBuffer(decoded)).toBe(true);
        expect(decoded).toEqual(payload);
      }
    },
  );
});
