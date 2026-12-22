// Web APIs the Paseo SDK needs that bare JavaScriptCore lacks. Swift installs
// `__native` (see PaseoCore/JSRuntime.swift) before this bundle is evaluated.

interface NativeHost {
  devicePublicKey(): string;
  signDeviceChallenge(transcript: Uint8Array): string;
  devicePin(scope: string, update: string): string;
  inviteDigest(invite: string): string;
  post(json: string): void;
  reply(id: number, error: string | null, json: string): void;
  log(level: string, message: string): void;
  timer(id: number, ms: number): void;
  cancelTimer(id: number): void;
  wsOpen(id: number, url: string, protocols: string[]): void;
  wsSend(id: number, data: string | ArrayBuffer | ArrayBufferView): void;
  wsClose(id: number, code: number, reason: string): void;
  randomFill(array: ArrayBufferView): void;
  utf8Encode(text: string): Uint8Array;
  utf8Decode(data: ArrayBuffer | ArrayBufferView): string;
  base64(data: ArrayBuffer | ArrayBufferView): string;
  /**
   * Terminal stream bytes straight to Swift (one native copy, no JSON or base64), off the
   * timeline's event channel. `kind`: "output", "restore" (redraw from scratch) or "exit"
   * (`data` is the reason as UTF-8, empty for a normal exit).
   */
  term(terminalId: string, kind: string, data: ArrayBuffer | ArrayBufferView): void;
}

export const native: NativeHost = (globalThis as any).__native;
const g = globalThis as any;
// tweetnacl and others detect the browser through `self`.
g.self ??= g;

// Timers: callbacks stay in JS; Swift only schedules ids on the JS thread.
const timers = new Map<number, { fn: () => void; ms: number; repeat: boolean }>();
let nextTimer = 1;
function addTimer(fn: (...a: unknown[]) => void, ms: unknown, repeat: boolean, args: unknown[]) {
  const id = nextTimer++;
  const delay = Math.max(0, Number(ms) || 0);
  timers.set(id, { fn: () => fn(...args), ms: delay, repeat });
  native.timer(id, delay);
  return id;
}
function clearTimer(id: unknown) {
  if (typeof id === "number" && timers.delete(id)) native.cancelTimer(id);
}
g.setTimeout = (fn: any, ms?: number, ...args: unknown[]) => addTimer(fn, ms, false, args);
g.setInterval = (fn: any, ms?: number, ...args: unknown[]) => addTimer(fn, ms, true, args);
g.clearTimeout = clearTimer;
g.clearInterval = clearTimer;
g.__paseoTimer = (id: number) => {
  const timer = timers.get(id);
  if (!timer) return;
  if (timer.repeat) native.timer(id, timer.ms);
  else timers.delete(id);
  timer.fn();
};
g.queueMicrotask ??= (fn: () => void) => void Promise.resolve().then(fn);

const consoleOf = (level: string) => (...args: unknown[]) =>
  native.log(level, args.map((a) => (typeof a === "string" ? a : safeJson(a))).join(" "));
function safeJson(value: unknown): string {
  if (value instanceof Error) return `${value.name}: ${value.message}`;
  try {
    return JSON.stringify(value);
  } catch {
    return String(value);
  }
}
g.console = {
  log: consoleOf("info"),
  info: consoleOf("info"),
  debug: consoleOf("debug"),
  warn: consoleOf("warn"),
  error: consoleOf("error"),
  trace: consoleOf("debug"),
};

g.performance ??= (() => {
  const origin = Date.now();
  return { now: () => Date.now() - origin, timeOrigin: origin };
})();

g.crypto ??= {};
g.crypto.getRandomValues ??= <T extends ArrayBufferView>(array: T): T => {
  native.randomFill(array);
  return array;
};
g.crypto.randomUUID ??= () => {
  const b = g.crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = Array.from(b, (x: number) => x.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
};

g.TextEncoder ??= class {
  readonly encoding = "utf-8";
  encode(text = "") {
    return native.utf8Encode(String(text));
  }
};
g.TextDecoder ??= class {
  readonly encoding = "utf-8";
  decode(data?: ArrayBuffer | ArrayBufferView) {
    return data ? native.utf8Decode(data) : "";
  }
};

const B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
g.btoa ??= (binary: string) => {
  let out = "";
  for (let i = 0; i < binary.length; i += 3) {
    const a = binary.charCodeAt(i), b = binary.charCodeAt(i + 1), c = binary.charCodeAt(i + 2);
    if (a > 255 || b > 255 || c > 255) throw new Error("btoa: invalid character");
    out += B64[a >> 2] + B64[((a & 3) << 4) | ((b || 0) >> 4)];
    out += i + 1 < binary.length ? B64[((b & 15) << 2) | ((c || 0) >> 6)] : "=";
    out += i + 2 < binary.length ? B64[c & 63] : "=";
  }
  return out;
};
g.atob ??= (encoded: string) => {
  const clean = String(encoded).replace(/[\s=]/g, "");
  let out = "", bits = 0, value = 0;
  for (const ch of clean) {
    const index = B64.indexOf(ch);
    if (index < 0) throw new Error("atob: invalid character");
    value = (value << 6) | index;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out += String.fromCharCode((value >> bits) & 255);
    }
  }
  return out;
};

// Minimal EventTarget used by AbortSignal and WebSocket.
class SimpleEventTarget {
  private listeners = new Map<string, Set<(event: any) => void>>();
  addEventListener(type: string, fn: (event: any) => void) {
    if (!this.listeners.has(type)) this.listeners.set(type, new Set());
    this.listeners.get(type)!.add(fn);
  }
  removeEventListener(type: string, fn: (event: any) => void) {
    this.listeners.get(type)?.delete(fn);
  }
  dispatchEvent(event: { type: string }) {
    const handler = (this as any)[`on${event.type}`];
    if (typeof handler === "function") handler.call(this, event);
    for (const fn of [...(this.listeners.get(event.type) ?? [])]) fn.call(this, event);
    return true;
  }
}
g.EventTarget ??= SimpleEventTarget;
g.Event ??= class {
  constructor(readonly type: string) {}
};

class AbortSignalPolyfill extends SimpleEventTarget {
  aborted = false;
  reason: unknown = undefined;
  onabort: ((event: unknown) => void) | null = null;
  throwIfAborted() {
    if (this.aborted) throw this.reason;
  }
  static abort(reason?: unknown) {
    const controller = new AbortControllerPolyfill();
    controller.abort(reason);
    return controller.signal;
  }
  static timeout(ms: number) {
    const controller = new AbortControllerPolyfill();
    g.setTimeout(() => controller.abort(new Error("TimeoutError")), ms);
    return controller.signal;
  }
}
class AbortControllerPolyfill {
  readonly signal = new AbortSignalPolyfill();
  abort(reason: unknown = new Error("AbortError")) {
    if (this.signal.aborted) return;
    this.signal.aborted = true;
    this.signal.reason = reason;
    this.signal.dispatchEvent({ type: "abort" });
  }
}
g.AbortSignal ??= AbortSignalPolyfill;
g.AbortController ??= AbortControllerPolyfill;

// WebSocket backed by URLSessionWebSocketTask (Swift `WebSocketHost`).
const sockets = new Map<number, WebSocketPolyfill>();
let nextSocket = 1;
class WebSocketPolyfill extends SimpleEventTarget {
  static readonly CONNECTING = 0;
  static readonly OPEN = 1;
  static readonly CLOSING = 2;
  static readonly CLOSED = 3;
  readonly CONNECTING = 0;
  readonly OPEN = 1;
  readonly CLOSING = 2;
  readonly CLOSED = 3;
  readonly id = nextSocket++;
  readyState = 0;
  binaryType = "arraybuffer";
  protocol = "";
  bufferedAmount = 0;
  onopen = null;
  onmessage = null;
  onclose = null;
  onerror = null;
  constructor(readonly url: string, protocols?: string | string[]) {
    super();
    sockets.set(this.id, this);
    const list = protocols === undefined ? [] : Array.isArray(protocols) ? protocols : [protocols];
    native.wsOpen(this.id, url, list);
  }
  send(data: string | ArrayBuffer | ArrayBufferView) {
    if (this.readyState !== 1) throw new Error(`WebSocket not open (readyState=${this.readyState})`);
    native.wsSend(this.id, data);
  }
  close(code = 1000, reason = "") {
    if (this.readyState >= 2) return;
    this.readyState = 2;
    native.wsClose(this.id, code, reason);
  }
}
g.WebSocket = WebSocketPolyfill;
g.__paseoWs = (id: number, type: string, data?: unknown, code?: number, reason?: string) => {
  const ws = sockets.get(id);
  if (!ws) return;
  if (type === "open") {
    ws.readyState = 1;
    ws.protocol = typeof data === "string" ? data : "";
    ws.dispatchEvent({ type: "open" });
  } else if (type === "message") {
    ws.dispatchEvent({ type: "message", data } as any);
  } else if (type === "error") {
    ws.dispatchEvent({ type: "error", message: String(data ?? "WebSocket error") } as any);
  } else if (type === "close") {
    sockets.delete(id);
    ws.readyState = 3;
    ws.dispatchEvent({ type: "close", code: code ?? 1006, reason: reason ?? "", wasClean: code === 1000 } as any);
  }
};

// URL / URLSearchParams: absolute URLs only (the SDK builds and parses ws(s)://,
// http(s)://, tcp://, relay:// and ssh:// URLs, never relative ones).
const DEFAULT_PORTS: Record<string, string> = { "http:": "80", "https:": "443", "ws:": "80", "wss:": "443" };
const URL_PATTERN =
  /^([a-zA-Z][a-zA-Z0-9+.-]*:)(?:\/\/(?:([^:@/?#]*)(?::([^@/?#]*))?@)?(\[[^\]]*\]|[^:/?#]*)(?::(\d*))?)?([^?#]*)(\?[^#]*)?(#.*)?$/;

class URLSearchParamsPolyfill {
  private pairs: [string, string][] = [];
  constructor(init: string | Record<string, string> | [string, string][] = "") {
    if (typeof init === "string") {
      for (const part of init.replace(/^\?/, "").split("&")) {
        if (!part) continue;
        const at = part.indexOf("=");
        const decode = (s: string) => decodeURIComponent(s.replace(/\+/g, " "));
        this.pairs.push(at < 0 ? [decode(part), ""] : [decode(part.slice(0, at)), decode(part.slice(at + 1))]);
      }
    } else {
      const entries = Array.isArray(init) ? init : Object.entries(init);
      this.pairs = entries.map(([k, v]) => [String(k), String(v)]);
    }
  }
  get(name: string) {
    return this.pairs.find(([k]) => k === name)?.[1] ?? null;
  }
  getAll(name: string) {
    return this.pairs.filter(([k]) => k === name).map(([, v]) => v);
  }
  has(name: string) {
    return this.pairs.some(([k]) => k === name);
  }
  set(name: string, value: string) {
    const index = this.pairs.findIndex(([k]) => k === name);
    if (index < 0) return void this.pairs.push([name, String(value)]);
    this.pairs[index] = [name, String(value)];
    this.pairs = this.pairs.filter(([k], i) => k !== name || i === index);
  }
  append(name: string, value: string) {
    this.pairs.push([name, String(value)]);
  }
  delete(name: string) {
    this.pairs = this.pairs.filter(([k]) => k !== name);
  }
  forEach(fn: (value: string, key: string) => void) {
    for (const [k, v] of this.pairs) fn(v, k);
  }
  entries() {
    return this.pairs[Symbol.iterator]();
  }
  keys() {
    return this.pairs.map(([k]) => k)[Symbol.iterator]();
  }
  values() {
    return this.pairs.map(([, v]) => v)[Symbol.iterator]();
  }
  [Symbol.iterator]() {
    return this.entries();
  }
  get size() {
    return this.pairs.length;
  }
  toString() {
    const encode = (s: string) => encodeURIComponent(s).replace(/%20/g, "+");
    return this.pairs.map(([k, v]) => `${encode(k)}=${encode(v)}`).join("&");
  }
}

class URLPolyfill {
  protocol = "";
  username = "";
  password = "";
  hostname = "";
  private portValue = "";
  pathname = "";
  hash = "";
  readonly searchParams: URLSearchParamsPolyfill;
  private hasAuthority = false;

  constructor(input: string | URLPolyfill, base?: string | URLPolyfill) {
    const text = String(input).trim();
    const match = URL_PATTERN.exec(text);
    if (!match) {
      if (base !== undefined) throw new TypeError("Relative URLs are not supported");
      throw new TypeError(`Invalid URL`);
    }
    const [, protocol, user, pass, host, port, path, search, hash] = match;
    this.protocol = protocol.toLowerCase();
    this.hasAuthority = text.slice(protocol.length).startsWith("//");
    this.username = user ?? "";
    this.password = pass ?? "";
    this.hostname = (host ?? "").toLowerCase();
    if (port && !/^\d{1,5}$/.test(port)) throw new TypeError("Invalid URL port");
    if (port && Number(port) > 65535) throw new TypeError("Invalid URL port");
    this.portValue = port && port !== DEFAULT_PORTS[this.protocol] ? String(Number(port)) : "";
    const special = this.protocol in DEFAULT_PORTS;
    if (special && !this.hostname) throw new TypeError("Invalid URL host");
    this.pathname = path || (special ? "/" : "");
    this.hash = hash && hash !== "#" ? hash : "";
    this.searchParams = new URLSearchParamsPolyfill(search ?? "");
  }
  get port() {
    return this.portValue;
  }
  set port(value: string) {
    const v = String(value);
    this.portValue = v && v !== DEFAULT_PORTS[this.protocol] ? v : "";
  }
  get host() {
    return this.portValue ? `${this.hostname}:${this.portValue}` : this.hostname;
  }
  set host(value: string) {
    const at = value.lastIndexOf(":");
    if (at > 0 && !value.endsWith("]")) {
      this.hostname = value.slice(0, at).toLowerCase();
      this.port = value.slice(at + 1);
    } else {
      this.hostname = value.toLowerCase();
    }
  }
  get search() {
    const query = this.searchParams.toString();
    return query ? `?${query}` : "";
  }
  set search(value: string) {
    const fresh = new URLSearchParamsPolyfill(value);
    for (const key of [...this.searchParams.keys()]) this.searchParams.delete(key);
    fresh.forEach((v, k) => this.searchParams.append(k, v));
  }
  get origin() {
    return this.protocol in DEFAULT_PORTS ? `${this.protocol}//${this.host}` : "null";
  }
  get href() {
    const auth = this.username || this.password
      ? `${this.username}${this.password ? `:${this.password}` : ""}@`
      : "";
    const authority = this.hasAuthority ? `//${auth}${this.host}` : "";
    return `${this.protocol}${authority}${this.pathname}${this.search}${this.hash}`;
  }
  toString() {
    return this.href;
  }
  toJSON() {
    return this.href;
  }
}
g.URL ??= URLPolyfill;
g.URLSearchParams ??= URLSearchParamsPolyfill;
