// Swift ↔ Paseo SDK facade. Swift calls `__paseo.call(id, method, argsJson)` and gets
// a JSON reply via `__native.reply`; already-shaped, coalesced events arrive via `__native.post`.
// Swift never sees raw protocol frames.
import { DeviceAuth } from "./device-auth";
import { native } from "./polyfills";
import { DaemonClient, DaemonHelloRejectedError, supportsUsageReports } from "@getpaseo/client/internal/daemon-client";
import { isRelayClientWebSocketUrl } from "@getpaseo/protocol/daemon-endpoints";
import { parseHostTarget } from "@getpaseo/protocol/host-target";
import { deriveAgentStateBucket } from "@getpaseo/protocol/agent-state-bucket";
import { parentOf } from "./parent-link";
import { CLIENT_CAPS } from "@getpaseo/protocol/client-capabilities";

declare const __SDK_VERSION__: string;

const TIMELINE_PAGE = 60;
const DIRECTORY_PAGE = 200;
const DIRECTORY_MAX_PAGES = 5;
const ARCHIVED_MAX_PAGES = 20;
/** Looking up a pinned workspace's conversation walks its project newest first, this far. */
const PINNED_PAGE = 50;
const PINNED_MAX_PAGES = 4;
const TIMELINE_FLUSH_MS = 100;
const DIRECTORY_FLUSH_MS = 250;
const TOOL_DETAIL_LIMIT = 4000;
const CONNECT_TIMEOUT_MS = 20000;

// Mirrors the monocode prototype: opt in only to what this client handles. Notification and
// plugin items are accepted because the daemon otherwise drops them from the seq stream,
// which would look like gaps; plugin items are simply not rendered.
const CAPABILITIES = {
  [CLIENT_CAPS.helloRejection]: true,
  [CLIENT_CAPS.ownedSubscriptions]: true,
  [CLIENT_CAPS.explicitEventSubscriptions]: true,
  [CLIENT_CAPS.allProviders]: true,
  [CLIENT_CAPS.projectlessWorkspaces]: true,
  [CLIENT_CAPS.backgroundAgents]: true, // Only requested by the folder inventory.
  [CLIENT_CAPS.providerSubagents]: true,
  [CLIENT_CAPS.projectedSubagentTimeline]: true,
  [CLIENT_CAPS.selectiveAgentTimeline]: true,
  [CLIENT_CAPS.reasoningMergeEnum]: true,
  [CLIENT_CAPS.timelineNotifications]: true,
  [CLIENT_CAPS.pluginTimelineItems]: true,
  [CLIENT_CAPS.timelineReplacementInvalidation]: true,
};

const silentLogger = {
  debug() {},
  info() {},
  warn(obj: object, msg?: string) {
    native.log("warn", `${msg ?? ""} ${safeMessage(obj)}`);
  },
  error(obj: object, msg?: string) {
    native.log("error", `${msg ?? ""} ${safeMessage(obj)}`);
  },
  trace() {},
  child() {
    return silentLogger;
  },
};

function safeMessage(value: unknown): string {
  if (value instanceof Error) return value.message;
  if (value && typeof value === "object" && "err" in value) return safeMessage((value as any).err);
  return "";
}

const emit = (event: object) => native.post(JSON.stringify(event));
const stamp = (value: string | null | undefined) => {
  const ms = value ? Date.parse(value) : NaN;
  return Number.isFinite(ms) ? ms : null;
};

// ---------------------------------------------------------------- agents

type Entry = { agent: any; project?: any };
type FolderProject = { projectKey?: string | null };

function folderValue(value: any) {
  if (!value || typeof value.id !== "string" || !value.id.trim() || value.id.length > 128 ||
    typeof value.name !== "string" || !value.name.trim() || value.name.trim().length > 80 ||
    !Number.isFinite(value.updatedAt) ||
    (value.colorIndex != null && (!Number.isInteger(value.colorIndex) || value.colorIndex < 1 || value.colorIndex > 8)) ||
    (value.customColor != null && (typeof value.customColor !== "string" ||
      value.customColor.length !== 7 || !/^#[0-9a-f]{6}$/i.test(value.customColor)))) return null;
  return {
    id: value.id, name: value.name.trim(), updatedAt: value.updatedAt,
    ...(value.colorIndex == null ? {} : { colorIndex: value.colorIndex }),
    ...(value.customColor == null ? {} : { customColor: value.customColor }),
  };
}

function folderProjectOf({ agent, project }: Entry, c: DaemonClient | null): FolderProject | null {
  if (typeof project?.projectKey === "string" && project.projectKey) return { projectKey: project.projectKey };
  if (project === null && agent.workspaceId && c && serverFeatures(c).projectlessWorkspaces === true) return {};
  return null;
}

function summarize({ agent, project }: Entry, remember = true) {
  const status = agent.activeTurn ? "running" : agent.status;
  const pending: any[] = agent.pendingPermissions ?? [];
  if (remember) rememberPermissions(agent.id, pending);
  const labels: Record<string, string> = agent.labels ?? {};
  const standalone = project === null && agent.workspaceId && client &&
    serverFeatures(client).projectlessWorkspaces === true;
  return {
    id: agent.id,
    // The agent's own title (usually its first prompt); the Paseo title is the workspace name.
    title: agent.title || null,
    provider: agent.provider,
    model: agent.model ?? null,
    folder: folderValue(agent.metadata?.monocodeFolder),
    folderProject: folderProjectOf({ agent, project }, client),
    cwd: agent.cwd,
    projectKey: standalone ? "paseo:standalone" : project?.projectKey ?? agent.cwd,
    projectName: standalone ? "独立工作区" : project?.projectName ?? agent.cwd.split("/").pop() ?? agent.cwd,
    workspaceName: project?.workspaceName ?? workspaceNames.get(agent.workspaceId) ?? null,
    status,
    bucket: deriveAgentStateBucket({
      status,
      pendingPermissionCount: pending.length,
      requiresAttention: agent.requiresAttention,
      attentionReason: agent.attentionReason,
    }),
    createdAt: stamp(agent.createdAt) ?? 0,
    updatedAt: stamp(agent.updatedAt) ?? 0,
    lastUserMessageAt: stamp(agent.lastUserMessageAt),
    lastError: agent.lastError ?? null,
    archivedAt: stamp(agent.archivedAt),
    workspaceId: remember ? rememberWorkspace(agent.id, agent.workspaceId ?? null) : agent.workspaceId ?? null,
    branch: project?.checkout?.currentBranch ?? null,
    // Paseo's own bookkeeping labels (parent agent, open tabs…) are not the user's tags.
    labels: Object.fromEntries(Object.entries(labels).filter(([key]) => !key.startsWith("paseo."))),
    ...parentOf(agent, labels),
    attentionReason: agent.requiresAttention ? agent.attentionReason ?? null : null,
    modeId: agent.currentModeId ?? null,
    modes: (agent.availableModes ?? []).map((m: any) => ({ id: m.id, label: m.label })),
    thinkingOptionId: agent.effectiveThinkingOptionId ?? agent.thinkingOptionId ?? null,
    contextUsedTokens: agent.lastUsage?.contextWindowUsedTokens ?? null,
    contextMaxTokens: agent.lastUsage?.contextWindowMaxTokens ?? null,
    pendingPermissions: pending.map(summarizePermission),
    // The provider's rewind support (official app: use-rewind-capabilities.ts `resolveRewindMenuItems`).
    rewindModes: [
      agent.capabilities?.supportsRewindConversation ? "conversation" : null,
      agent.capabilities?.supportsRewindFiles ? "files" : null,
      agent.capabilities?.supportsRewindBoth ? "both" : null,
    ].filter(Boolean),
  };
}

// The raw pending requests by agent, so a response can carry the original input and the provider's
// permission suggestions back without shipping them through the app.
const pendingRequests = new Map<string, Map<string, any>>();

function rememberPermissions(agentId: string, pending: any[]) {
  if (pending.length === 0) pendingRequests.delete(agentId);
  else pendingRequests.set(agentId, new Map(pending.map((p) => [p.id, p])));
}

const PERMISSION_INPUT_LIMIT = 6000;

function prettyInput(input: unknown): string | null {
  if (input == null || (typeof input === "object" && Object.keys(input as object).length === 0)) return null;
  let text: string;
  try {
    text = typeof input === "string" ? input : JSON.stringify(input, null, 2);
  } catch {
    return null;
  }
  return text.length > PERMISSION_INPUT_LIMIT ? `${text.slice(0, PERMISSION_INPUT_LIMIT)}\n…` : text;
}

// Mirrors the official app's parseQuestionFormQuestions (components/question-form-card-core.ts).
function parseQuestions(input: any): any[] | null {
  if (!input || !Array.isArray(input.questions)) return null;
  const questions: any[] = [];
  for (const q of input.questions) {
    if (!q || typeof q.question !== "string" || typeof q.header !== "string" || !Array.isArray(q.options)) return null;
    const options: any[] = [];
    for (const o of q.options) {
      if (!o || typeof o.label !== "string") return null;
      options.push({ label: o.label, description: typeof o.description === "string" ? o.description : null });
    }
    questions.push({
      header: q.header,
      question: q.question,
      options,
      multiSelect: q.multiSelect === true,
      allowOther: q.allowOther === true || q.isOther === true,
      allowEmpty: q.allowEmpty === true,
      placeholder: typeof q.placeholder === "string" ? q.placeholder : null,
      dismissLabel: typeof q.dismissLabel === "string" ? q.dismissLabel : null,
    });
  }
  return questions.length > 0 ? questions : null;
}

// Only Claude's "addRules" allow suggestions make "本次会话允许" mean what it says; its other
// suggestion types (setMode, addDirectories, replace/remove) are dropped or broader than one rule.
function sessionRules(p: any): any[] {
  const suggestions: any[] = Array.isArray(p?.suggestions) ? p.suggestions : [];
  return suggestions.filter((s) => s?.type === "addRules" && s?.behavior === "allow" && Array.isArray(s.rules) && s.rules.length > 0);
}

function sessionRuleText(p: any): string | null {
  const rules = sessionRules(p).flatMap((s) => s.rules);
  if (rules.length === 0) return null;
  return rules
    .map((r: any) => (typeof r?.ruleContent === "string" && r.ruleContent ? `${r.toolName}(${r.ruleContent})` : String(r?.toolName ?? "")))
    .filter(Boolean)
    .join("、");
}

function summarizePermission(p: any) {
  const questions = p.kind === "question" ? parseQuestions(p.input) : null;
  const plan = typeof p.metadata?.planText === "string" ? p.metadata.planText : p.input?.plan;
  return {
    id: p.id,
    kind: p.kind,
    title: p.title || p.name,
    description: p.description ?? null,
    actions: (p.actions ?? []).map((a: any) => ({
      id: a.id,
      label: a.label,
      behavior: a.behavior,
      variant: a.variant ?? null,
      intent: a.intent ?? null,
    })),
    name: p.name ?? null,
    inputText: questions || p.kind === "plan" ? null : prettyInput(p.input),
    planText: p.kind === "plan" && typeof plan === "string" ? plan : null,
    questions,
    canAllowForSession: sessionRules(p).length > 0,
    sessionRule: sessionRuleText(p),
  };
}

/** agentId → workspaceId, so a workspace's new title reaches its agents. */
const agentWorkspaces = new Map<string, string>();

function rememberWorkspace(agentId: string, workspaceId: string | null) {
  if (workspaceId) agentWorkspaces.set(agentId, workspaceId);
  else agentWorkspaces.delete(agentId);
  return workspaceId;
}

/**
 * A workspace title changed (a rename anywhere, or the title the daemon generates). Agent updates
 * carry it only when the agent itself changes, so patch the remembered placements and tell Swift.
 */
const workspaceNames = new Map<string, string>();

function applyWorkspaceName(workspaceId: string, name: unknown) {
  if (typeof name !== "string" || !name.trim() || workspaceNames.get(workspaceId) === name) return;
  workspaceNames.set(workspaceId, name);
  directoryRun?.workspaceNames.set(workspaceId, name);
  let changed = false;
  for (const [agentId, id] of agentWorkspaces) {
    if (id !== workspaceId) continue;
    const project = projects.get(agentId);
    if (project) projects.set(agentId, { ...project, workspaceName: name });
    const pending = pendingAgents.get(agentId);
    if (pending) pendingAgents.set(agentId, { ...pending, workspaceName: name });
    changed = true;
  }
  if (changed) emit({ type: "workspaceName", workspaceId, name });
}

// ---------------------------------------------------------------- timeline rows

type Row = {
  id: string;
  seq: number;
  kind: string;
  text: string;
  time: number;
  turnId?: string;
  messageId?: string;
  tool?: { name: string; kind: string; status: string; summary: string; detail: string; path?: string };
};

const clip = (text: unknown) => {
  const s = typeof text === "string" ? text : text == null ? "" : JSON.stringify(text);
  return s.length > TOOL_DETAIL_LIMIT ? `${s.slice(0, TOOL_DETAIL_LIMIT)}\n…` : s;
};

function toolSummary(item: any): string {
  const d = item.detail ?? {};
  const fromDetail: Record<string, unknown> = {
    shell: d.command,
    read: d.filePath,
    edit: d.filePath,
    write: d.filePath,
    search: d.query,
    fetch: d.url,
    worktree_setup: d.branchName,
    sub_agent: d.description ?? d.subAgentType,
    plain_text: d.label ?? d.text,
    plan: "计划",
  };
  const value = item.metadata?.title ?? fromDetail[d.type] ?? "";
  return String(value).split("\n")[0].slice(0, 200);
}

function toolDetail(item: any): string {
  const d = item.detail ?? {};
  const value =
    d.output ?? d.unifiedDiff ?? d.content ?? d.result ?? d.log ?? d.text ??
    (d.type === "unknown" ? d.output ?? d.input : undefined) ?? item.error;
  return clip(value);
}

function shapeRow(item: any, seq: number, time: number, turnId?: string): Row | null {
  const base = { id: String(seq), seq, time, ...(turnId ? { turnId } : {}) };
  switch (item.type) {
    case "user_message":
      // `messageId` is what `agent.rewind.request` names the prompt by.
      return { ...base, kind: "user", text: item.text ?? "", ...(item.messageId ? { messageId: item.messageId } : {}) };
    case "assistant_message":
      return { ...base, kind: "assistant", text: item.text ?? "" };
    case "reasoning":
      return { ...base, kind: "reasoning", text: item.text ?? "" };
    case "tool_call":
      return {
        ...base,
        kind: "tool",
        text: "",
        tool: {
          name: item.name,
          kind: item.detail?.type ?? "unknown",
          status: item.status,
          summary: toolSummary(item),
          detail: toolDetail(item),
          ...(typeof item.detail?.filePath === "string" ? { path: item.detail.filePath } : {}),
        },
      };
    case "todo":
      return {
        ...base,
        kind: "todo",
        text: (item.items ?? []).map((t: any) => `${t.completed ? "☑" : "☐"} ${t.text}`).join("\n"),
      };
    case "error":
      return { ...base, kind: "error", text: item.message ?? "" };
    case "notification":
      return { ...base, kind: item.level === "error" ? "error" : "notice", text: item.message ?? "" };
    case "compaction":
      return { ...base, kind: "notice", text: item.status === "loading" ? "正在压缩上下文…" : "上下文已压缩" };
    default:
      return null;
  }
}

/** Same rule as the daemon's tool-lifecycle projection: later fields win, a known detail beats "unknown". */
function mergeToolCall(existing: any, incoming: any) {
  const detail = incoming.detail?.type === "unknown" && existing.detail?.type !== "unknown" ? existing.detail : incoming.detail;
  return { ...existing, ...incoming, detail, metadata: { ...existing.metadata, ...incoming.metadata } };
}

interface Timeline {
  agentId: string;
  epoch: string;
  endSeq: number;
  startCursor: any;
  hasOlder: boolean;
  /** Last displayed row and its last source seq, for daemon-identical chunk merging. */
  last: { row: Row; item: any; turnId?: string; seqEnd: number } | null;
  tools: Map<string, { row: Row; item: any; turnId?: string }>;
  dirty: Map<string, Row>;
  flushTimer: number | null;
  loading: boolean;
  /** Bumped by every tail load, so an older page fetched across a reload is discarded. */
  generation: number;
  buffered: any[];
  subscription: any;
}

// ---------------------------------------------------------------- session

let client: DaemonClient | null = null;
let stopStatus: (() => void) | null = null;
type DirectorySubscription = ReturnType<DaemonClient["observeAgents"]>;
let directory: DirectorySubscription | null = null;
let pendingDirectory: DirectorySubscription | null = null;
let directoryVisible = false;
let directoryStarted = false;
let directoryRun: DirectoryRun | null = null;
let connectionGeneration = 0;
const detailReads = new Map<string, object>();
const projects = new Map<string, any>();
const pendingAgents = new Map<string, AgentSummary>();
const removedAgents = new Set<string>();
let directoryTimer: number | null = null;
let workspaceDirectory: any = null;
/** workspaceId → pinnedAt (ms) for pinned workspaces only. */
const pins = new Map<string, number>();
/** Pinned workspace id → its project key, for `pinnedAgents`. */
const pinProjects = new Map<string, string>();
const timelines = new Map<string, Timeline>();

function requireClient(): DaemonClient {
  if (!client) throw new Error("未连接");
  return client;
}

type ClientOptions = { target: string; clientId: string; appVersion?: string; reconnect?: boolean; serverId?: string };

/**
 * The HTTP origin of a direct route (`ws://h:p/ws` → `http://h:p`), where the daemon serves
 * `/api/files/download?token=…` (self-authenticating). Relay routes have none.
 */
function httpOrigin(wsUrl: string): string | null {
  const match = /^(wss?):\/\/([^/?#]+)/i.exec(wsUrl);
  if (!match) return null;
  const authority = match[2].replace(/^[^@]*@/, "");
  return `${match[1].toLowerCase() === "wss" ? "https" : "http"}://${authority}`;
}

/** Candidate slot / active client → its direct HTTP origin, for file downloads. */
const origins = new WeakMap<DaemonClient, string | null>();
const auth = new WeakMap<DaemonClient, DeviceAuth>();

function makeClient({ target, clientId, appVersion, reconnect, serverId }: ClientOptions) {
  const host = parseHostTarget(target);
  if (host.kind !== "socket" || host.socketPath) throw new Error("仅支持 host:port、ws(s):// 或配对链接");
  const offer = host.offer;
  if (!offer && isRelayClientWebSocketUrl(host.url)) throw new Error("请使用安全中继配对链接");
  const origin = offer ? null : httpOrigin(host.url);
  if (serverId && offer && serverId !== offer.serverId) throw new Error("配对链接属于另一台守护进程");
  const deviceAuth = new DeviceAuth(
    offer ? `relay:${offer.serverId}` : origin ?? host.url,
    serverId ?? offer?.serverId, offer?.daemonPublicKeyB64, host.invite ?? offer?.invite,
  );
  const modeScope = offer ? `relay-security:${offer.serverId}` : null;
  const protectedRelay = modeScope && native.devicePin(modeScope, "") === '"protected"';
  const next = new DaemonClient({
    deviceAuth,
    url: host.url,
    clientId,
    clientType: "mobile",
    appVersion,
    ...(host.password ? { password: host.password } : {}),
    ...(offer
      ? {
          e2ee: {
            enabled: true,
            daemonPublicKeyB64: offer.daemonPublicKeyB64,
            ...(protectedRelay || offer.minimumSecurityMode ? { minimumMode: "protected" } : {}),
            onSecurityMode: (mode: string) => {
              if (modeScope && mode === "protected") native.devicePin(modeScope, '"protected"');
            },
          },
        }
      : {}),
    suppressSendErrors: true,
    reconnect: { enabled: reconnect !== false, baseDelayMs: 500, maxDelayMs: 5000 },
    connectTimeoutMs: 15000,
    capabilities: CAPABILITIES,
    logger: silentLogger,
  } as any);
  origins.set(next as DaemonClient, origin);
  auth.set(next, deviceAuth);
  return { client: next as DaemonClient, transport: offer ? "relay" : "direct" };
}

/**
 * COMPAT(workspaceMultiplicity, creationLifecycle): as the official app's new-workspace screen, several
 * workspaces per project (join one, or cut a worktree) need daemon >= v0.1.97. And only with
 * `creationLifecycle` (v0.8.0) does the SDK keep the idempotency key on a create that carries a prompt
 * (creation/index.js `legacyAgent` strips it), so without it a retry after a lost ack makes a second agent.
 */
function canChooseWorkspace(features: any) {
  return features?.workspaceMultiplicity === true && features?.creationLifecycle === true;
}

function describe(next: DaemonClient, transport: string, connectMs: number | null) {
  const info: any = next.getLastServerInfoMessage();
  const features = info?.features ?? {};
  return {
    serverId: info?.serverId ?? null,
    version: info?.version ?? null,
    transport,
    sdkVersion: __SDK_VERSION__,
    endpoint: origins.get(next) ?? null,
    deviceAuthenticated: auth.get(next)?.authenticated === true,
    canPin: features.workspacePinning === true,
    canMarkUnread: features.workspaceMarkUnread === true,
    canWorkspaces: canChooseWorkspace(features),
    canStandalone: features.projectlessWorkspaces === true,
    hasServerQueue: features.agentMessageQueue === true,
    canEnqueue: features.agentMessageQueue === true && features.nonAgentMessageQueue === true,
    canProviderChildren: features.providerSubagents === true,
    supportsFolders: features.entityMetadata === true,
    folderWriteAllowed: canWriteFolderMetadata(next),
    connectMs,
  };
}

/** Routes of one host connecting side by side (LAN and relay race); the winner is adopted. */
type Candidate = { client: DaemonClient; transport: string; abort: (error: Error) => void };
const candidates = new Map<string, Candidate>();

/** Connects one route without making it the active client. */
async function attempt({ slot, ...options }: ClientOptions & { slot: string }) {
  dropAttempt({ slot });
  const started = Date.now();
  const { client: next, transport } = makeClient(options);
  let abort!: (error: Error) => void;
  const aborted = new Promise<never>((_, reject) => {
    abort = reject;
  });
  aborted.catch(() => {});
  candidates.set(slot, { client: next, transport, abort });
  let timer: number | undefined;
  try {
    await Promise.race([
      next.connect(),
      aborted,
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error("[timeout] " + (next.lastError ?? "连接超时"))), CONNECT_TIMEOUT_MS) as any;
      }),
    ]);
  } catch (error) {
    // Never leave a half-connected client retrying behind the caller's back.
    if (candidates.get(slot)?.client === next) candidates.delete(slot);
    void next.close().catch(() => {});
    throw error;
  } finally {
    clearTimeout(timer);
  }
  if (candidates.get(slot)?.client !== next) {
    void next.close().catch(() => {});
    throw new Error("已取消");
  }
  return describe(next, transport, Date.now() - started);
}

function dropAttempt({ slot }: { slot: string }) {
  const candidate = candidates.get(slot);
  if (!candidate) return {};
  candidates.delete(slot);
  candidate.abort(new Error("已取消"));
  void candidate.client.close().catch(() => {});
  return {};
}

function dropAttempts() {
  for (const slot of [...candidates.keys()]) dropAttempt({ slot });
  return {};
}

/**
 * Makes a connected attempt the active client (switching routes, or the first connect); every
 * other attempt is dropped. Swift then lists agents and reopens timelines on it.
 */
async function adopt({ slot, fallback }: { slot: string; fallback?: boolean }) {
  const chosen = candidates.get(slot);
  if (!chosen?.client.isConnected || (fallback && client?.isConnected)) {
    dropAttempt({ slot });
    throw new Error(fallback && client?.isConnected ? "原线路已恢复" : "[timeout] 线路已断开");
  }
  candidates.delete(slot);
  dropAttempts();
  await disconnect();
  const next = chosen.client;
  client = next;
  stopStatus = next.subscribeConnectionStatus((state: any) => {
    if (client !== next) return;
    connectionGeneration++;
    if (state.status !== "connected") {
      directoryRun = null;
      flushDirectory();
    } else if (pendingDirectory) {
      directoryRun = new DirectoryRun(connectionGeneration);
    }
    if (state.status === "connected") emit({ type: "serverInfo", info: describe(next, chosen.transport, null) });
    emit({ type: "connection", status: state.status, retrying: !!state.nextRetryAt, error: next.lastError ?? null });
  });
  return describe(next, chosen.transport, null);
}

/** Connects once to learn which daemon a target reaches (adding a host or a route), then closes. */
async function probe(options: ClientOptions) {
  const slot = `probe:${crypto.randomUUID()}`;
  try {
    return await attempt({ ...options, clientId: `${options.clientId}:${slot}`, reconnect: false, slot });
  } finally {
    dropAttempt({ slot });
  }
}

/** One route: attempt, then adopt (paseo-probe and single-route hosts). */
async function connect(options: ClientOptions) {
  await attempt({ ...options, slot: "connect" });
  return adopt({ slot: "connect" });
}

async function disconnect() {
  const current = client;
  if (!current) return {};
  client = null;
  connectionGeneration++;
  directoryRun = null;
  flushDirectory();
  directoryVisible = false;
  directoryStarted = false;
  detailReads.clear();
  stopStatus?.();
  stopStatus = null;
  // Release daemon-side subscriptions while the socket is still up; close() rejects in-flight RPCs.
  for (const stop of serverQueues.values()) stop();
  serverQueues.clear();
  const releases = [...timelines.values()].map(closeTimelineState);
  if (providerFeed) releases.push(providerFeed.release());
  providerFeed = null;
  providerParents.clear();
  for (const terminalId of [...terminals.keys()]) releases.push(releaseTerminal(terminalId));
  if (directory) releases.push(directory.release());
  if (pendingDirectory) releases.push(pendingDirectory.release());
  pendingDirectory = null;
  if (workspaceDirectory) releases.push(workspaceDirectory.release());
  timelines.clear();
  directory = null;
  workspaceDirectory = null;
  pins.clear();
  pinProjects.clear();
  // A dead route (the reason for a switch) may never answer; don't hold the new one up.
  await Promise.race([Promise.allSettled(releases), new Promise((done) => setTimeout(done, 1500))]);
  projects.clear();
  agentWorkspaces.clear();
  workspaceNames.clear();
  if (directoryTimer !== null) clearTimeout(directoryTimer);
  directoryTimer = null;
  pendingAgents.clear();
  removedAgents.clear();
  await current.close();
  return {};
}

type AgentSummary = ReturnType<typeof summarize>;

class DirectoryRun {
  readonly pages = new Map<string, AgentSummary>();
  readonly live = new Map<string, AgentSummary | null>();
  readonly details = new Map<string, AgentSummary>();
  readonly workspaceNames = new Map<string, string>();
  started = false;

  constructor(readonly generation: number, readonly canPreview = false) {}

  withWorkspaceName(agent: AgentSummary) {
    const name = agent.workspaceId ? this.workspaceNames.get(agent.workspaceId) : undefined;
    return name === undefined ? agent : { ...agent, workspaceName: name };
  }
}

async function listAgents({ hasVisibleAgents = false } = {}) {
  const c = requireClient();
  directoryVisible ||= hasVisibleAgents;
  directoryRun = new DirectoryRun(connectionGeneration, !directoryStarted && !directoryVisible);
  directoryStarted = true;
  void pendingDirectory?.release().catch(() => {});
  const query = { sort: [{ key: "updated_at", direction: "desc" }], page: { limit: DIRECTORY_PAGE } } as const;
  // Keep the old subscription until the replacement delivers its first page. Its updates
  // still reach Swift and overlay the in-flight snapshot. Attach the observer before ready
  // so bootstrap updates and the two subscriptions are processed in wire order.
  const next = c.observeAgents(query as any);
  pendingDirectory = next;
  let published: Promise<number> | undefined;
  next.subscribe({
    snapshot: (snapshot) => {
      if (client !== c) return;
      if (pendingDirectory === next) {
        const old = directory;
        pendingDirectory = null;
        directory = next;
        void old?.release().catch(() => {});
      } else if (directory !== next || pendingDirectory) {
        return;
      }
      const run = directoryRun?.generation === connectionGeneration && !directoryRun.started
        ? directoryRun : new DirectoryRun(connectionGeneration);
      run.started = true;
      directoryRun = run;
      // Allow synchronous bootstrap updates to reach the run before preview/final delivery.
      published = Promise.resolve().then(() => publishDirectory(c, query, snapshot, run));
      void published.catch((error) => native.log("warn", `directory refresh failed: ${safeMessage(error)}`));
    },
    update: (message) => {
      if (message.type === "agent_update" && client === c && directory === next) {
        updateDirectory(c, message.payload);
      }
    },
  });
  try {
    await next.ready;
    if (!published || directory !== next || client !== c) throw new Error("线路已切换");
    return { count: await published };
  } catch (error) {
    if (pendingDirectory === next) {
      pendingDirectory = null;
      directoryRun = null;
    }
    throw error;
  }
}

function updateDirectory(c: DaemonClient, p: any) {
  const id = p.kind === "upsert" ? p.agent.id : p.agentId;
  detailReads.delete(id);
  directoryRun?.details.delete(id);
  if (p.kind === "upsert" && !p.agent.internal) {
    if (p.project != null || (p.project === null && serverFeatures(c).projectlessWorkspaces)) projects.set(id, p.project);
    queueDirectoryAgent(summarize({ agent: p.agent, project: projects.get(id) }));
  } else {
    pendingAgents.delete(id);
    removedAgents.add(id);
    directoryRun?.live.set(id, null);
    directoryTimer ??= setTimeout(flushDirectory, DIRECTORY_FLUSH_MS) as any;
  }
}

function queueDirectoryAgent(agent: AgentSummary) {
  removedAgents.delete(agent.id);
  pendingAgents.set(agent.id, agent);
  directoryRun?.live.set(agent.id, agent);
  directoryTimer ??= setTimeout(flushDirectory, DIRECTORY_FLUSH_MS) as any;
}

async function publishDirectory(c: DaemonClient, query: object, first: any, run: DirectoryRun) {
  const current = () => client === c && directoryRun === run && run.generation === connectionGeneration;
  const take = (entries: Entry[]) => {
    const preview: AgentSummary[] = [];
    for (const entry of entries) {
      const id = entry.agent.id;
      if (entry.agent.internal || run.pages.has(id)) continue;
      const detail = run.details.get(id);
      // Never run summarize's bookkeeping on an older value after a live event or exact read.
      if (!run.live.has(id) && !detail) projects.set(id, entry.project);
      const agent = run.live.has(id) ? run.live.get(id)! : detail ?? summarize(entry);
      if (agent) {
        run.pages.set(id, agent);
        if (run.canPreview && !directoryVisible && !agent.archivedAt) preview.push(run.withWorkspaceName(agent));
      }
    }
    if (!directoryVisible && preview.length) {
      directoryVisible = true;
      emit({ type: "agents", reset: false, upserts: preview, removals: [] });
    }
  };
  let count = 0;
  let page = first;
  try {
    for (let n = 0; n < DIRECTORY_MAX_PAGES && current(); n++) {
      count += page.entries.length;
      take(page.entries);
      if (n + 1 === DIRECTORY_MAX_PAGES || !page.pageInfo?.hasMore || !page.pageInfo.nextCursor) break;
      page = await c.fetchAgents({ ...query, page: { limit: DIRECTORY_PAGE, cursor: page.pageInfo.nextCursor } } as any);
    }
    if (!current()) return count;
    // Keep wire order for paged IDs. Live-only IDs follow in their arrival order.
    for (const [id, agent] of run.live) {
      if (agent) run.pages.set(id, agent);
      else run.pages.delete(id);
    }
    flushDirectory();
    directoryVisible = true;
    emit({ type: "agents", reset: true, upserts: [...run.pages.values()].map(a => run.withWorkspaceName(a)), removals: [] });
    return count;
  } finally {
    if (directoryRun === run) directoryRun = null;
  }
}

function flushDirectory() {
  if (directoryTimer !== null) clearTimeout(directoryTimer);
  directoryTimer = null;
  if (!pendingAgents.size && !removedAgents.size) return;
  if ([...pendingAgents.values()].some(agent => !agent.archivedAt)) directoryVisible = true;
  emit({ type: "agents", reset: false, upserts: [...pendingAgents.values()], removals: [...removedAgents] });
  pendingAgents.clear();
  removedAgents.clear();
}

// ---------------------------------------------------------------- pins

/**
 * The daemon pins workspaces, not agents; on a typical host each conversation has its own
 * workspace. Only pinned ids reach Swift: a full set after paging, then single changes.
 */
async function listPins() {
  const c = requireClient();
  void workspaceDirectory?.release().catch(() => {});
  const query = { page: { limit: DIRECTORY_PAGE } };
  const first: any = await c.fetchWorkspaces({ ...query, subscribe: {} } as any);
  if (client !== c) {
    await first.subscription.release();
    throw new Error("线路已切换");
  }
  workspaceDirectory = first.subscription;
  const live = new Set<string>();
  const setPin = (id: string, pinnedAt: number | null) => {
    if ((pins.get(id) ?? null) === pinnedAt) return false;
    if (pinnedAt === null) pins.delete(id);
    else pins.set(id, pinnedAt);
    return true;
  };
  let initial = true;
  workspaceDirectory.subscribe({
    snapshot: (snapshot: any) => {
      if (initial) return;
      void publishPins(c, query, snapshot, live).catch((error) =>
        native.log("warn", `pin refresh failed: ${safeMessage(error)}`),
      );
    },
    update: (message: any) => {
      if (message.type !== "workspace_update") return;
      const p = message.payload;
      const id = p.kind === "upsert" ? p.workspace.id : p.id;
      live.add(id);
      const pinnedAt = p.kind === "upsert" ? stamp(p.workspace.pinnedAt) : null;
      if (p.kind === "upsert") {
        applyWorkspaceName(id, p.workspace.name);
        rememberPinProject(p.workspace);
      }
      if (setPin(id, pinnedAt)) emit({ type: "pins", reset: false, pins: { [id]: pinnedAt } });
    },
  });
  initial = false;
  await publishPins(c, query, first, live);
  return { count: pins.size };

  async function publishPins(c: DaemonClient, query: any, first: any, live: Set<string>) {
    live.clear();
    const paged = new Map<string, number>();
    // Each page's pins go out as soon as it arrives (relay pages take seconds each); nothing is
    // removed until the final reconcile below, so earlier values (cache, last session) stay up.
    const take = (entries: any[]) => {
      const fresh: Record<string, number> = {};
      for (const w of entries) {
        if (w.projectId === null && !live.has(w.id)) applyWorkspaceName(w.id, w.name);
        if (!w.pinnedAt) continue;
        rememberPinProject(w);
        const at = stamp(w.pinnedAt) ?? 0;
        paged.set(w.id, at);
        if (!live.has(w.id) && pins.get(w.id) !== at) {
          pins.set(w.id, at);
          fresh[w.id] = at;
        }
      }
      if (Object.keys(fresh).length) emit({ type: "pins", reset: false, pins: fresh });
    };
    take(first.entries);
    let page = first;
    for (let n = 1; n < DIRECTORY_MAX_PAGES && page.pageInfo?.hasMore && page.pageInfo.nextCursor; n++) {
      page = await c.fetchWorkspaces({ ...query, page: { limit: DIRECTORY_PAGE, cursor: page.pageInfo.nextCursor } } as any);
      if (client !== c) return;
      take(page.entries);
    }
    // Live updates seen while paging are newer than the pages.
    for (const id of [...pins.keys()]) if (!live.has(id)) pins.delete(id);
    for (const [id, at] of paged) if (!live.has(id)) pins.set(id, at);
    emit({ type: "pins", reset: true, pins: Object.fromEntries(pins) });
  }
}

function rememberPinProject(w: any) {
  const key = w.project?.projectKey ?? w.projectId;
  if (w.pinnedAt && key) pinProjects.set(w.id, key);
}

/**
 * The newest conversation (archived too) of each pinned workspace the listed pages lack: past
 * them, or with only archived ones. The daemon filters agents by project, not workspace, so
 * each project is walked newest first, a few small pages at most, all projects at once.
 */
async function pinnedAgents({ workspaceIds }: { workspaceIds: string[] }) {
  const c = requireClient();
  const byProject = new Map<string, Set<string>>();
  for (const id of workspaceIds) {
    const key = pinProjects.get(id);
    if (!key) continue;
    if (!byProject.has(key)) byProject.set(key, new Set());
    byProject.get(key)!.add(id);
  }
  const agents: any[] = [];
  await Promise.all(
    [...byProject].map(async ([key, wanted]) => {
      let cursor: string | undefined;
      for (let n = 0; n < PINNED_MAX_PAGES && wanted.size; n++) {
        const page: any = await c.fetchAgents({
          filter: { projectKeys: [key], includeArchived: true },
          sort: [{ key: "updated_at", direction: "desc" }],
          page: { limit: PINNED_PAGE, ...(cursor ? { cursor } : {}) },
        } as any);
        for (const e of page.entries) {
          if (e.agent.internal || !wanted.delete(e.agent.workspaceId)) continue;
          projects.set(e.agent.id, e.project);
          agents.push(summarize(e));
        }
        if (!page.pageInfo?.hasMore || !page.pageInfo.nextCursor) break;
        cursor = page.pageInfo.nextCursor;
      }
    }),
  );
  return { agents };
}

/** Archived agents are outside the live directory; fetched on demand. */
async function listArchived({ preview = false } = {}) {
  const c = requireClient();
  const generation = connectionGeneration;
  const agents: any[] = [];
  let cursor: string | undefined;
  // Live and archived agents page together, so this walks further than the live list.
  for (let n = 0; n < ARCHIVED_MAX_PAGES; n++) {
    const page: any = await c.fetchAgents({
      filter: { includeArchived: true },
      sort: [{ key: "updated_at", direction: "desc" }],
      page: { limit: DIRECTORY_PAGE, ...(cursor ? { cursor } : {}) },
    } as any);
    if (c !== client || generation !== connectionGeneration) throw new Error("线路已切换");
    for (const e of page.entries) if (e.agent.archivedAt && !e.agent.internal) agents.push(summarize(e));
    if (!page.pageInfo?.hasMore || !page.pageInfo.nextCursor) return { agents };
    // Offer a single early page pair while long archives continue loading over the relay.
    if (preview && n === 1 && agents.length) emit({ type: "archivePreview", upserts: agents });
    cursor = page.pageInfo.nextCursor;
  }
  native.log("warn", `archived list capped at ${ARCHIVED_MAX_PAGES} pages`);
  return { agents };
}

// ---------------------------------------------------------------- shared agent folders

function canWriteFolderMetadata(c: DaemonClient) {
  const permissions = c.getLastServerInfoMessage()?.permissions;
  return permissions === undefined || permissions.includes("workspace.write");
}

function folderClient(writable: boolean, generation = connectionGeneration) {
  if (writable !== true) throw new Error("只读模式：无法修改文件夹");
  const c = requireClient();
  if (!c.isConnected || generation !== connectionGeneration) throw new Error("主机连接已更改");
  if (serverFeatures(c).entityMetadata !== true) throw new Error("这台主机不支持文件夹");
  if (!canWriteFolderMetadata(c)) throw new Error("此连接对工作区只读");
  return c;
}

/** Exhaust the scoped directory independently of the sidebar's page cap. Creation order
 * keeps cursor positions stable across metadata and activity updates. */
async function folderAgents({ scope, writable }: { scope: FolderProject; writable: boolean }) {
  const c = folderClient(writable);
  const generation = connectionGeneration;
  const agents = new Map<string, ReturnType<typeof summarize>>();
  const cursors = new Set<string>();
  let cursor: string | undefined;
  do {
    const page = await c.fetchAgents({
      filter: { includeArchived: true, ...(scope.projectKey ? { projectKeys: [scope.projectKey] } : {}) },
      ...(serverFeatures(c).backgroundWorkspaces === true ? { includeBackground: true } : {}),
      sort: [{ key: "created_at", direction: "desc" }],
      page: { limit: DIRECTORY_PAGE, ...(cursor ? { cursor } : {}) },
    });
    folderClient(writable, generation);
    for (const entry of page.entries) {
      const placement = folderProjectOf(entry, c);
      if (!entry.agent.internal && placement && (placement.projectKey ?? null) === (scope.projectKey ?? null)) {
        agents.set(entry.agent.id, summarize(entry, false));
      }
    }
    if (!page.pageInfo.hasMore) return { generation, agents: [...agents.values()] };
    cursor = page.pageInfo.nextCursor ?? undefined;
    if (!cursor || cursors.has(cursor)) throw new Error("无法读取完整的文件夹会话列表");
    cursors.add(cursor);
  } while (cursor);
}

/** Exact-ID read for an open conversation or a post-write reconciliation. A directory
 * upsert/removal received during the read already provides a newer view of this agent. */
async function getAgentDetail({ agentId }: { agentId: string }) {
  const c = requireClient();
  const generation = connectionGeneration;
  const marker = {};
  detailReads.set(agentId, marker);
  try {
    const entry = await c.fetchAgent(agentId);
    if (client !== c || generation !== connectionGeneration) throw new Error("主机连接已更改");
    if (detailReads.get(agentId) !== marker) return {};
    if (!entry || entry.agent.internal) throw new Error("找不到会话");
    projects.set(agentId, entry.project);
    const agent = summarize(entry);
    // Protect a newer exact read from a page still in flight.
    if (directoryRun) {
      directoryRun.details.set(agentId, agent);
      if (directoryRun.pages.has(agentId)) directoryRun.pages.set(agentId, agent);
      if (directoryRun.live.get(agentId)) directoryRun.live.set(agentId, agent);
    }
    if (pendingAgents.has(agentId)) pendingAgents.set(agentId, agent);
    emit({ type: "agentDetail", agent });
    return {};
  } finally {
    if (detailReads.get(agentId) === marker) detailReads.delete(agentId);
  }
}

type FolderWrite = {
  folder: unknown; generation: number; writable: boolean; scope: FolderProject; expectedFolderID: string | null;
};

async function setAgentFolders({
  agentIds, folder, generation, writable, scope, expectedFolderID,
}: FolderWrite & { agentIds: string[] }) {
  const c = folderClient(writable, generation);
  if (!Number.isSafeInteger(generation) || !scope ||
    (expectedFolderID !== null && typeof expectedFolderID !== "string")) throw new Error("缺少文件夹读取状态");
  if (!agentIds.length || new Set(agentIds).size !== agentIds.length ||
    agentIds.some((id) => typeof id !== "string" || !id.trim())) throw new Error("无效的会话列表");
  const value = folderValue(folder);
  if (folder !== null && value === null) throw new Error("文件夹信息无效");
  const succeeded: string[] = [];
  const failed: { id: string; error: string }[] = [];
  const refreshFailed: typeof failed = [];
  for (const agentId of agentIds) {
    let shouldReconcile = false;
    try {
      folderClient(writable, generation);
      shouldReconcile = true;
      const current = await c.fetchAgent(agentId);
      folderClient(writable, generation);
      const placement = current && folderProjectOf(current, c);
      if (!current || current.agent.id !== agentId || current.agent.internal ||
        !placement || (placement.projectKey ?? null) !== (scope.projectKey ?? null) ||
        (folderValue(current.agent.metadata?.monocodeFolder)?.id ?? null) !== expectedFolderID) {
        throw new Error("会话的项目或文件夹已更改");
      }
      await c.setAgentMetadata(agentId, { monocodeFolder: value });
      succeeded.push(agentId);
    } catch (error) {
      failed.push({ id: agentId, error: safeMessage(error) || "文件夹更新失败" });
    }
    if (shouldReconcile) {
      try {
        folderClient(writable, generation);
        await getAgentDetail({ agentId });
      } catch (error) {
        refreshFailed.push({ id: agentId, error: safeMessage(error) || "无法读取会话" });
      }
    }
  }
  return { succeeded, failed, refreshFailed };
}

function setAgentFolder({ agentId, ...write }: FolderWrite & { agentId: string }) {
  return setAgentFolders({ ...write, agentIds: [agentId] });
}

// ---------------------------------------------------------------- timeline ops

function fetchPage(agentId: string, extra: object) {
  return requireClient().fetchAgentTimeline(agentId, {
    projection: "projected",
    wholeTurns: true,
    limit: TIMELINE_PAGE,
    ...extra,
  } as any) as Promise<any>;
}

function shapeEntries(entries: any[]): Row[] {
  const rows: Row[] = [];
  for (const e of entries) {
    const row = shapeRow(e.item, e.seqStart, stamp(e.timestamp) ?? 0, e.turnId);
    if (row) rows.push(row);
  }
  return rows;
}

/** Fetch the tail and rebase live merge state on it. Stream events seen meanwhile are replayed. */
async function loadTail(t: Timeline) {
  t.loading = true;
  t.generation++;
  try {
    const page = await fetchPage(t.agentId, { direction: "tail" });
    if (page.error) throw new Error(page.error);
    t.epoch = page.epoch;
    t.startCursor = page.startCursor;
    t.hasOlder = page.hasOlder;
    t.endSeq = Math.max(page.endCursor?.seq ?? 0, ...page.entries.map((e: any) => e.seqEnd));
    t.tools.clear();
    t.dirty.clear();
    t.last = null;
    const rows = shapeEntries(page.entries);
    for (const e of page.entries) {
      const row = rows.find((r) => r.seq === e.seqStart);
      if (!row) continue;
      if (e.item.type === "tool_call") t.tools.set(e.item.callId, { row, item: e.item, turnId: e.turnId });
      t.last = { row, item: e.item, turnId: e.turnId, seqEnd: e.seqEnd };
    }
    return { epoch: t.epoch, rows, hasOlder: t.hasOlder };
  } finally {
    t.loading = false;
    const replay = t.buffered.splice(0);
    for (const payload of replay) applyStream(t, payload);
  }
}

function reload(t: Timeline) {
  if (t.loading) return;
  void loadTail(t)
    .then((page) => {
      if (timelines.get(t.agentId) === t) emit({ type: "timeline", agentId: t.agentId, reset: true, ...page });
    })
    .catch((error) => emit({ type: "timelineError", agentId: t.agentId, error: safeMessage(error) }));
}

function applyStream(t: Timeline, payload: any) {
  const { event, seq, epoch, timestamp } = payload;
  if (event.type !== "timeline" || typeof seq !== "number") return;
  if (t.loading) return void t.buffered.push(payload);
  if (!t.epoch) return; // the first tail load failed; only an explicit reopen retries
  if (epoch && epoch !== t.epoch) return reload(t);
  if (seq <= t.endSeq) return;
  if (seq > t.endSeq + 1) return reload(t);
  t.endSeq = seq;

  const item = event.item;
  const turnId: string | undefined = event.turnId;
  const time = stamp(timestamp) ?? Date.now();
  const last = t.last;
  const chunk = item.type === "assistant_message" || item.type === "reasoning";
  const tool = item.type === "tool_call" ? t.tools.get(item.callId) : undefined;
  if (
    chunk && last && last.item.type === item.type && last.turnId === turnId && last.seqEnd + 1 === seq &&
    (item.type !== "assistant_message" || item.messageId === undefined || item.messageId === last.item.messageId)
  ) {
    last.row.text += item.text ?? "";
    last.row.time = time;
    last.seqEnd = seq;
    t.dirty.set(last.row.id, last.row);
  } else if (tool && tool.turnId === turnId) {
    tool.item = mergeToolCall(tool.item, item);
    const merged = shapeRow(tool.item, tool.row.seq, time, turnId)!;
    Object.assign(tool.row, merged);
    if (last?.row === tool.row) last.seqEnd = seq;
    t.dirty.set(tool.row.id, tool.row);
  } else {
    const row = shapeRow(item, seq, time, turnId);
    if (!row) return;
    if (item.type === "tool_call") t.tools.set(item.callId, { row, item, turnId });
    t.last = { row, item, turnId, seqEnd: seq };
    t.dirty.set(row.id, row);
  }
  t.flushTimer ??= setTimeout(() => flushTimeline(t), TIMELINE_FLUSH_MS) as any;
}

function flushTimeline(t: Timeline) {
  t.flushTimer = null;
  if (!t.dirty.size || timelines.get(t.agentId) !== t) return;
  emit({ type: "timeline", agentId: t.agentId, epoch: t.epoch, reset: false, rows: [...t.dirty.values()] });
  t.dirty.clear();
}

async function openTimeline({ agentId }: { agentId: string }) {
  const c = requireClient();
  const existing = timelines.get(agentId);
  if (existing) void closeTimelineState(existing).catch(() => {});
  const t: Timeline = {
    agentId,
    epoch: "",
    endSeq: 0,
    startCursor: null,
    hasOlder: false,
    last: null,
    tools: new Map(),
    dirty: new Map(),
    flushTimer: null,
    loading: true,
    generation: 0,
    buffered: [],
    subscription: null,
  };
  timelines.set(agentId, t);
  // Subscribe first so nothing between the tail read and live delivery is lost.
  t.subscription = c.subscribeAgentTimeline(agentId, (message: any) => {
    if (timelines.get(agentId) !== t) return;
    if (message.type === "agent_stream") applyStream(t, message.payload);
    else if (message.type === "agent.timeline.replacement" || message.type === "agent.timeline.subscription_restored") reload(t);
    else if (message.type === "agent.timeline.error") emit({ type: "timelineError", agentId, error: message.payload.error });
  });
  await t.subscription.ready;
  const page = await loadTail(t);
  emit({ type: "timeline", agentId, reset: true, ...page });
  return { count: page.rows.length };
}

async function loadOlder({ agentId }: { agentId: string }) {
  const t = timelines.get(agentId);
  if (!t) throw new Error("会话未打开");
  if (!t.hasOlder || !t.startCursor) return { epoch: t.epoch, rows: [], hasOlder: false };
  const generation = t.generation;
  const page = await fetchPage(agentId, { direction: "before", cursor: t.startCursor });
  if (page.error) throw new Error(page.error);
  if (generation !== t.generation) return { epoch: t.epoch, rows: [], hasOlder: t.hasOlder };
  if (page.epoch !== t.epoch || page.reset || page.staleCursor) {
    reload(t);
    return { epoch: t.epoch, rows: [], hasOlder: t.hasOlder };
  }
  t.startCursor = page.startCursor;
  t.hasOlder = page.hasOlder;
  return { epoch: t.epoch, rows: shapeEntries(page.entries), hasOlder: t.hasOlder };
}

function closeTimelineState(t: Timeline): Promise<void> {
  if (t.flushTimer !== null) clearTimeout(t.flushTimer);
  return t.subscription?.release() ?? Promise.resolve();
}

async function closeTimeline({ agentId }: { agentId: string }) {
  const t = timelines.get(agentId);
  if (t) {
    timelines.delete(agentId);
    await closeTimelineState(t);
  }
  return {};
}

// ---------------------------------------------------------------- actions

type FollowUpBehavior = "steer" | "interrupt" | "queue";

async function sendMessage({ agentId, text, behavior, messageId, images, attachments, legacyAutoSend }: {
  agentId: string;
  text: string;
  behavior: FollowUpBehavior;
  messageId: string;
  images?: Array<{ data: string; mimeType: string }>;
  attachments?: string[];
  legacyAutoSend?: boolean;
}) {
  const c = requireClient();
  if (legacyAutoSend && serverFeatures(c).agentMessageQueue === true) {
    throw new Error("主机已启用服务端队列，请检查这条本机消息后手动发送。");
  }
  return c.sendAgentMessage(agentId, text, {
    messageId,
    activeTurnBehavior: behavior,
    ...(images?.length ? { images } : {}),
    ...(attachments?.length ? { attachments: attachments.map(item => JSON.parse(item)) } : {}),
  });
}

// Use the SDK's server-owned collection, which resubscribes and replaces stale state on reconnect.
const serverQueues = new Map<string, () => void>();

async function watchQueue({ agentId }: { agentId: string }) {
  const c = requireClient();
  if (!serverFeatures(c).agentMessageQueue) return {};
  unwatchQueue({ agentId });
  const store = c.agentQueue(agentId);
  const publish = () => {
    if (client !== c) return;
    const { status, data, error } = store.getSnapshot();
    emit({
      type: "serverQueue",
      agentId,
      queue: {
        status,
        error: error?.message,
        held: data?.meta.held === true,
        items: (data?.items ?? []).map(item => ({
          id: item.id,
          text: item.text,
          dispatching: item.state === "dispatching",
          attachmentCount: item.attachments?.length ?? 0,
          sender: item.sender.kind === "user" ? null :
            item.sender.kind === "change_request_update" ? "变更请求更新" :
              item.sender.title || item.sender.agentId,
          providerSwitch: item.providerSwitch?.provider,
        })),
      },
    });
  };
  serverQueues.set(agentId, store.subscribe(publish));
  publish();
  return {};
}

function unwatchQueue({ agentId }: { agentId: string }) {
  serverQueues.get(agentId)?.();
  serverQueues.delete(agentId);
  return {};
}

async function withdrawQueue({ agentId, messageId, edit }: { agentId: string; messageId: string; edit: boolean }) {
  const c = requireClient();
  if (edit) {
    const item = c.agentQueue(agentId).getSnapshot().data?.byId.get(messageId);
    if (!item || item.sender.kind !== "user" || item.providerSwitch) {
      throw new Error("无法编辑这条排队消息");
    }
  }
  const reply = await c.withdrawAgentQueueItem(agentId, messageId);
  if (!reply.withdrawn) throw new Error("该消息已离开队列或正在发送");
  return {
    text: reply.item.text,
    attachments: (reply.item.attachments ?? []).map(item => JSON.stringify(item)),
  };
}

async function promoteQueue({ agentId, messageId, behavior }: { agentId: string; messageId: string; behavior: "steer" | "interrupt" }) {
  const reply = await requireClient().promoteAgentQueueItem(agentId, messageId, behavior);
  if (!reply.promoted) throw new Error("该消息已离开队列或正在发送");
  return {
    // Older queue hosts acknowledge promotion before dispatch.
    deliveryStatus: !reply.dispatchedIds?.includes(messageId) ? "queued" : undefined,
  };
}

// ---------------------------------------------------------------- provider-native children (read only)
// The keys remain (parent id, provider child id) on this client's host, separate from agent IDs.
// Event topic and resnapshot follow packages/app/src/contexts/session-context.tsx (Apache-2.0).

type ProviderChild = Awaited<ReturnType<DaemonClient["listProviderSubagents"]>>["subagents"][number];
type ProviderParent = {
  children: Map<string, ProviderChild>;
  loading: boolean;
  error?: string;
  updates: Map<string, ProviderChild | null>;
};

const providerParents = new Map<string, ProviderParent>();
let providerFeed: ReturnType<DaemonClient["observeEvents"]> | null = null;

function publishProviderChildren(parentId: string, parent: ProviderParent) {
  emit({ type: "providerChildren", parentId, children: [...parent.children.values()], loading: parent.loading, error: parent.error });
}

async function refreshProviderChildren(c: DaemonClient, parentId: string, parent: ProviderParent) {
  parent.loading = true;
  parent.error = undefined;
  const updates = new Map<string, ProviderChild | null>();
  parent.updates = updates;
  publishProviderChildren(parentId, parent);
  const current = () => client === c && providerParents.get(parentId) === parent && parent.updates === updates;
  try {
    const response = await c.listProviderSubagents(parentId);
    if (!current()) return;
    if (response.parentAgentId !== parentId) throw new Error("子任务列表归属不一致");
    parent.children = new Map(response.subagents.filter(child => child.parentAgentId === parentId).map(child => [child.id, child]));
    for (const [id, child] of updates) {
      if (child) parent.children.set(id, child);
      else parent.children.delete(id);
    }
    emit({ type: "providerChildChanged", parentId });
  } catch (error) {
    if (current()) parent.error = safeMessage(error);
  } finally {
    if (current()) {
      parent.loading = false;
      updates.clear();
      publishProviderChildren(parentId, parent);
    }
  }
}

async function watchProviderChildren({ parentId }: { parentId: string }) {
  const c = requireClient();
  if (!serverFeatures(c).providerSubagents) return {};
  const parent = providerParents.get(parentId) ?? { children: new Map(), updates: new Map(), loading: true };
  providerParents.set(parentId, parent);
  if (!providerFeed) {
    const feed = c.observeEvents(["agent.provider_subagents.update"]);
    providerFeed = feed;
    feed.subscribe({
      snapshot: () => {
        if (client !== c || providerFeed !== feed) return;
        for (const [id, entry] of providerParents) void refreshProviderChildren(c, id, entry);
      },
      update: (message) => {
        if (client !== c || providerFeed !== feed || message.type !== "agent.provider_subagents.update") return;
        const update = message.payload;
        const parentId = update.kind === "upsert" ? update.subagent.parentAgentId : update.parentAgentId;
        const entry = providerParents.get(parentId);
        if (!entry) return;
        const id = update.kind === "upsert" ? update.subagent.id : update.subagentId;
        if (update.kind !== "timeline") {
          const child = update.kind === "upsert" ? update.subagent : null;
          if (entry.loading) entry.updates.set(id, child);
          if (child) entry.children.set(id, child);
          else entry.children.delete(id);
          publishProviderChildren(parentId, entry);
        }
        emit({ type: "providerChildChanged", parentId, childId: id });
      },
    });
    // The SDK may serve a legacy event feed locally. A list remains available if setup fails.
    void feed.ready.catch(() => {
      if (client === c && providerFeed === feed) void refreshProviderChildren(c, parentId, parent);
    });
  } else {
    void refreshProviderChildren(c, parentId, parent);
  }
  return {};
}

async function unwatchProviderChildren({ parentId }: { parentId: string }) {
  providerParents.delete(parentId);
  if (providerParents.size === 0 && providerFeed) {
    const feed = providerFeed;
    providerFeed = null;
    await feed.release();
  }
  return {};
}

async function providerChildTimeline({ parentId, childId, direction, cursor }: {
  parentId: string;
  childId: string;
  direction: "tail" | "before" | "after";
  cursor?: string;
}) {
  const page = await requireClient().fetchProviderSubagentTimeline(parentId, childId, {
    direction,
    ...(cursor ? { cursor: JSON.parse(cursor) } : {}),
    limit: TIMELINE_PAGE,
  });
  if (page.parentAgentId !== parentId || page.subagentId !== childId) throw new Error("子任务记录归属不一致");
  return {
    epoch: page.epoch,
    reset: page.reset || page.staleCursor || page.gap,
    start: page.startCursor ? JSON.stringify(page.startCursor) : null,
    end: page.endCursor ? JSON.stringify(page.endCursor) : null,
    hasOlder: page.hasOlder,
    hasNewer: page.hasNewer,
    rows: shapeEntries(page.rows.map(row => ({ ...row, seqStart: row.seqStart ?? row.seq }))),
  };
}

const done = async (work: Promise<unknown>) => {
  await work;
  return {};
};

const agentActions = {
  archiveAgent: ({ agentId }: { agentId: string }) => done(requireClient().archiveAgent(agentId)),
  // There is no unarchive request: refreshing an archived agent clears archivedAt (as the official app does).
  // Refresh also interrupts a running agent, so only refresh one that is still archived.
  unarchiveAgent: async ({ agentId }: { agentId: string }) => {
    const c = requireClient();
    const current: any = await c.fetchAgent(agentId);
    if (current?.agent?.archivedAt) await c.refreshAgent(agentId);
    return {};
  },
  deleteAgent: ({ agentId }: { agentId: string }) => done(requireClient().deleteAgent(agentId)),
  renameAgent: ({ agentId, name }: { agentId: string; name: string }) => done(requireClient().updateAgent(agentId, { name })),
  // The Paseo title shown in lists is the workspace's; the official app renames it this way.
  renameWorkspace: ({ workspaceId, title }: { workspaceId: string; title: string }) =>
    done(requireClient().setWorkspaceTitle(workspaceId, title)),
  // Labels merge as a patch on the daemon; there is no way to remove one over the wire.
  addLabels: ({ agentId, labels }: { agentId: string; labels: Record<string, string> }) =>
    done(requireClient().updateAgent(agentId, { labels })),
  setPinned: ({ workspaceId, pinned }: { workspaceId: string; pinned: boolean }) =>
    done(requireClient().setWorkspacePinned(workspaceId, pinned)),
  markRead: ({ agentId }: { agentId: string }) => done(requireClient().clearAgentAttention(agentId)),
  markUnread: ({ workspaceId }: { workspaceId: string }) => done(requireClient().markWorkspaceUnread(workspaceId)),
  setMode: ({ agentId, id }: { agentId: string; id: string }) => done(requireClient().setAgentMode(agentId, id)),
  setModel: ({ agentId, id }: { agentId: string; id: string }) => done(requireClient().setAgentModel(agentId, id)),
  setThinking: ({ agentId, id }: { agentId: string; id: string }) => done(requireClient().setAgentThinkingOption(agentId, id)),
};

// ---------------------------------------------------------------- images

/**
 * A host file as the official app reads Markdown images: the daemon's read-only binary file read
 * (`readFile`, what its file explorer uses), capped at `maxBytes`. Only images come back.
 */
async function readImage({ cwd, path, maxBytes }: { cwd: string; path: string; maxBytes: number }) {
  const file = await requireClient().readFile(cwd, path, undefined, maxBytes);
  if (file.kind !== "image") throw new Error("不是图片");
  return { mime: file.mime, size: file.size, base64: native.base64(file.bytes) };
}

/** An oversized file's size, from its directory's listing (the read itself only says it's too large). */
async function fileSize({ cwd, path }: { cwd: string; path: string }) {
  const slash = path.lastIndexOf("/");
  const directory = await requireClient().listDirectory(cwd, slash > 0 ? path.slice(0, slash) : slash === 0 ? "/" : ".");
  const name = path.slice(slash + 1);
  const entry = directory.entries.find((e: any) => e.name === name);
  return { size: typeof entry?.size === "number" ? entry.size : null };
}

async function ping() {
  const pong = await requireClient().ping();
  return { rttMs: Math.round(pong.rttMs) };
}

// ---------------------------------------------------------------- new conversation

/** Projects to start in, plus the daemon's launch profiles (适用场景 lives in `notes`). */
async function launchOptions() {
  const c = requireClient();
  const [projects, config]: any[] = await Promise.all([
    c.listProjects(),
    c.getDaemonConfig().catch(() => null),
  ]);
  return {
    projects: projects.projects.map((p: any) => ({
      id: p.projectId,
      key: p.projectKey ?? null,
      name: p.projectDisplayName,
      path: p.projectRootPath,
      kind: p.projectKind,
    })),
    profiles: (config?.config?.agentProfiles ?? []).map((p: any) => ({
      id: p.id,
      name: p.name,
      provider: p.provider,
      model: p.model ?? null,
      modeId: p.modeId ?? null,
      thinkingOptionId: p.thinkingOptionId ?? null,
      notes: p.notes ?? null,
    })),
  };
}

/** Providers with their models, modes and thinking options, as resolved for a directory. */
async function providers({ cwd }: { cwd?: string }) {
  const snapshot: any = await requireClient().getProvidersSnapshot(cwd ? { cwd } : {});
  return {
    providers: (snapshot.entries ?? []).map((e: any) => ({
      id: e.provider,
      label: e.label ?? e.provider,
      baseProvider: e.extends ?? null,
      status: e.status,
      enabled: e.enabled !== false,
      defaultModeId: e.defaultModeId ?? null,
      modes: (e.modes ?? []).map((m: any) => ({ id: m.id, label: m.label })),
      models: (e.models ?? []).map((m: any) => ({
        id: m.id,
        label: m.label,
        aliases: m.aliases ?? null,
        isDefault: m.isDefault === true,
        defaultThinkingOptionId: m.defaultThinkingOptionId ?? null,
        thinkingOptions: (m.thinkingOptions ?? []).map((t: any) => ({ id: t.id, label: t.label })),
      })),
    })),
  };
}

// ---------------------------------------------------------------- workspace choice
// Adapted from monocode-native/crates/monocode-gpui/paseo-prototype/host-adapter.mjs (`workspaceChoices`,
// `create`) and worktrees.mjs (`validateWorktreeSpec`, `listProjectWorktrees`) (MIT, Copyright (c) 2026
// Nick and contributors); request shapes from the official app's screens/new-workspace-screen.tsx
// (Apache-2.0).

const WORKSPACE_CHOICE_LIMIT = 20;
const MAX_BRANCH_SUGGESTIONS = 30;
const BRANCH_RE = /^(?!\/)(?!-)(?!.*\.\.)(?!.*\/\/)(?!.*@\{)(?!.*[\s~^:?*\[\\])(?!.*\/$)(?!.*\.$)(?!.*\.lock$).{1,128}$/;

function normalizePath(value: string) {
  return String(value ?? "").replace(/\/+$/, "") || "/";
}

/** Live workspaces of one project, newest activity first (each chat usually has its own). */
async function fetchWorkspaceChoices(projectId: string, limit = WORKSPACE_CHOICE_LIMIT) {
  const page: any = await requireClient().fetchWorkspaces({
    filter: { projectId },
    sort: [{ key: "activity_at", direction: "desc" }],
    page: { limit: 100 },
  } as any);
  const choices = (page.entries ?? [])
    .filter((w: any) => w.projectId === projectId && !w.archivingAt && !w.archivedAt && !w.internal)
    .map((w: any) => ({
      id: w.id as string,
      title: (w.title || w.name || w.id) as string,
      cwd: (w.workspaceDirectory || w.projectRootPath) as string,
      kind: w.workspaceKind as string,
      branch: (w.gitRuntime?.currentBranch ?? null) as string | null,
      activityAt: stamp(w.activityAt ?? w.createdAt),
    }));
  choices.sort((a: any, b: any) => (b.activityAt ?? 0) - (a.activityAt ?? 0) || a.id.localeCompare(b.id));
  return choices.slice(0, limit);
}

async function workspaceChoices({ projectId }: { projectId: string }) {
  return { workspaces: await fetchWorkspaceChoices(projectId) };
}

/** What a new conversation can start in: the checkout, its Paseo worktrees and branches to cut from. */
async function worktreeOptions({ cwd }: { cwd: string }) {
  const c = requireClient();
  const [status, worktrees, branches] = await Promise.allSettled([
    c.getCheckoutStatus(cwd),
    c.getPaseoWorktreeList({ cwd }),
    c.getBranchSuggestions({ cwd, limit: MAX_BRANCH_SUGGESTIONS }),
  ]);
  const s: any = status.status === "fulfilled" ? status.value : null;
  const w: any = worktrees.status === "fulfilled" ? worktrees.value : null;
  const b: any = branches.status === "fulfilled" ? branches.value : null;
  return {
    isGit: s?.isGit === true,
    currentBranch: s?.currentBranch ?? null,
    baseRef: s?.baseRef ?? null,
    worktrees: (w?.worktrees ?? []).map((x: any) => ({
      path: x.worktreePath,
      branchName: x.branchName ?? null,
      createdAt: stamp(x.createdAt),
    })),
    branches: (b?.branches ?? []).slice(0, MAX_BRANCH_SUGGESTIONS),
  };
}

type WorkspaceChoice =
  | { kind: "standalone" }
  | { kind: "workspace"; workspaceId: string }
  | { kind: "existingWorktree"; path: string }
  | { kind: "newWorktree"; branchName?: string; baseBranch?: string };

function validateWorktreeSpec(spec: { branchName?: string; baseBranch?: string }) {
  const branchName = spec.branchName?.trim() || undefined;
  const baseBranch = spec.baseBranch?.trim() || undefined;
  if (branchName && !BRANCH_RE.test(branchName)) throw new Error("分支名称格式无效，请检查后重试。");
  if (baseBranch && !BRANCH_RE.test(baseBranch)) throw new Error("基线分支名称格式无效，请检查后重试。");
  return {
    action: "branch-off" as const,
    ...(branchName ? { branchName } : {}),
    ...(baseBranch ? { baseBranch, refName: baseBranch } : {}),
  };
}

/** A worktree slug from the send's idempotency key, so a retry names the same worktree. */
function worktreeSlug(key: string) {
  return `mobile-${key.replace(/[^a-zA-Z0-9]/g, "").slice(0, 10).toLowerCase()}`;
}

/**
 * The official app's request: a workspace plus its first agent. `workspace` picks where it starts
 * (absent: the project directory, as before). The idempotency key comes from the phone, once per
 * send, so a retry of the same send never makes a second workspace, worktree or agent.
 */
async function createConversation(args: {
  projectId?: string;
  path?: string;
  provider: string;
  model?: string;
  modeId?: string;
  thinkingOptionId?: string;
  prompt: string;
  idempotencyKey?: string;
  workspace?: WorkspaceChoice;
  images?: Array<{ data: string; mimeType: string }>;
}) {
  const c = requireClient();
  const key = args.idempotencyKey || crypto.randomUUID();
  const choice = args.workspace;
  const standalone = choice?.kind === "standalone";
  const features = serverFeatures(c);
  if (standalone ? (args.projectId != null || args.path != null) : (!args.projectId || !args.path)) {
    throw new Error("工作区与项目选择不一致");
  }
  if (choice && !["standalone", "workspace", "existingWorktree", "newWorktree"].includes(choice.kind)) {
    throw new Error("不支持的工作区选择");
  }
  if (choice && !(standalone ? features.projectlessWorkspaces === true : canChooseWorkspace(features))) {
    throw new Error("该主机暂不支持所选工作区");
  }
  const NO_REPLAY = "守护进程的确认不完整或与所选工作区不一致，请刷新列表确认，不要重试";
  const images = args.images?.length ? { images: args.images } : {};
  const config = (cwd?: string) => ({
    provider: args.provider,
    ...(cwd === undefined ? {} : { cwd }),
    ...(args.model ? { model: args.model } : {}),
    ...(args.modeId ? { modeId: args.modeId } : {}),
    ...(args.thinkingOptionId ? { thinkingOptionId: args.thinkingOptionId } : {}),
  });

  if (choice?.kind === "workspace") {
    // Joining: the workspace must still be a live one of this project; never fall back to another.
    const all = await fetchWorkspaceChoices(args.projectId, 100);
    const selected = all.find((w: any) => w.id === choice.workspaceId);
    if (!selected) throw new Error("所选工作区不存在或不属于当前项目；不会自动选择其他工作区。");
    const agent: any = await c.createAgent({
      workspaceId: selected.id,
      config: config(selected.cwd),
      initialPrompt: args.prompt,
      clientMessageId: `${key}:initial-message`,
      idempotencyKey: key,
      ...images,
    } as any);
    if (!agent?.id || agent.workspaceId !== selected.id) throw new Error(NO_REPLAY);
    return { agentId: agent.id };
  }

  let source: any;
  let cwd = args.path;
  if (standalone) {
    source = { kind: "managed_directory" };
  } else if (choice?.kind === "existingWorktree") {
    // The worktrees are listed for the project's root as the daemon knows it, never a path we were handed.
    const projects: any = await c.listProjects();
    const project = (projects?.projects ?? []).find((p: any) => p.projectId === args.projectId);
    if (!project || normalizePath(project.projectRootPath) !== normalizePath(args.path)) {
      throw new Error("项目目录与守护进程记录的不一致；不会新建会话。");
    }
    const listed: any = await c.getPaseoWorktreeList({ cwd: project.projectRootPath });
    const target = normalizePath(choice.path);
    const matched = (listed?.worktrees ?? []).find((w: any) => normalizePath(w.worktreePath) === target);
    if (!matched) throw new Error("工作目录不属于该项目的 Paseo worktree；不会新建会话。");
    cwd = matched.worktreePath;
    source = { kind: "directory", path: cwd, projectId: args.projectId };
  } else if (choice?.kind === "newWorktree") {
    source = {
      kind: "worktree",
      cwd: args.path,
      projectId: args.projectId,
      worktreeSlug: worktreeSlug(key),
      ...validateWorktreeSpec(choice),
    };
  } else {
    source = { kind: "directory", path: args.path, projectId: args.projectId };
  }

  const result: any = await c.createWorkspace({
    idempotencyKey: key,
    source,
    firstAgentContext: { prompt: args.prompt, attachments: [] },
    agent: {
      config: config(cwd),
      initialPrompt: args.prompt,
      clientMessageId: `${key}:initial-message`,
      ...images,
    },
  } as any);
  if (result.error) throw new Error(result.error);
  if (!result.agent?.id) throw new Error("守护进程没有返回新会话");
  if (choice) {
    const w = result.workspace;
    const dir = w?.workspaceDirectory ? normalizePath(w.workspaceDirectory) : null;
    const ok =
      !!w?.id &&
      result.agent.workspaceId === w.id &&
      (standalone
        ? w.projectId === null && dir !== null && normalizePath(result.agent.cwd) === dir
        : w.projectId == null || w.projectId === args.projectId) &&
      (choice.kind !== "newWorktree" ||
        (dir !== null && dir !== normalizePath(args.path) &&
          (w.projectRootPath == null || dir !== normalizePath(w.projectRootPath)))) &&
      (choice.kind !== "existingWorktree" || dir === normalizePath(cwd));
    if (!ok) throw new Error(NO_REPLAY);
    if (standalone && client === c) {
      applyWorkspaceName(w.id, w.name);
      if (!agentWorkspaces.has(result.agent.id)) {
        projects.set(result.agent.id, null);
        queueDirectoryAgent(summarize({ agent: result.agent, project: null }));
      }
    }
  }
  return { agentId: result.agent.id };
}

// ---------------------------------------------------------------- changes (read only)

async function checkoutStatus({ cwd }: { cwd: string }) {
  const s: any = await requireClient().getCheckoutStatus(cwd);
  return {
    isGit: s?.isGit === true,
    currentBranch: s?.currentBranch ?? null,
    baseRef: s?.baseRef ?? null,
    isDirty: s?.isDirty ?? null,
    ahead: s?.aheadBehind?.ahead ?? null,
    behind: s?.aheadBehind?.behind ?? null,
    error: s?.error?.message ?? null,
  };
}

async function checkoutDiff({ cwd, mode }: { cwd: string; mode: "uncommitted" | "base" }) {
  const d: any = await requireClient().getCheckoutDiff(cwd, { mode });
  if (d?.error) throw new Error(d.error.message ?? "无法读取改动");
  return {
    files: (d?.files ?? []).map((f: any) => ({
      path: f.path,
      oldPath: f.oldPath ?? null,
      isNew: f.isNew === true,
      isDeleted: f.isDeleted === true,
      additions: f.additions ?? 0,
      deletions: f.deletions ?? 0,
      status: f.status ?? "ok",
      hunks: (f.hunks ?? []).map((h: any) => ({
        oldStart: h.oldStart,
        oldCount: h.oldCount,
        newStart: h.newStart,
        newCount: h.newCount,
        lines: (h.lines ?? []).map((l: any) => ({ type: l.type, content: l.content ?? "" })),
      })),
    })),
  };
}

/** Rewinds to a prompt (`agent.rewind.request`); the SDK throws with the daemon's error when refused. */
async function rewindAgent({ agentId, messageId, mode }: { agentId: string; messageId: string; mode: "conversation" | "files" | "both" }) {
  await requireClient().rewindAgent(agentId, messageId, mode);
  return {};
}

async function cancelAgent({ agentId }: { agentId: string }) {
  await requireClient().cancelAgent(agentId);
  return {};
}

// Response shapes follow the official app: agent-stream/view.tsx (actions: `selectedActionId`, deny
// message "Denied by user") and components/question-form-card.tsx (`updatedInput: {...input, answers}`;
// skipping denies with "Dismissed by user", or submits empty answers when every question allows it).
async function respondToPermission(args: {
  agentId: string;
  requestId: string;
  behavior: "allow" | "deny";
  actionId?: string;
  message?: string;
  answers?: Record<string, string>;
  forSession?: boolean;
  timeoutMs?: number;
}) {
  // Not listed yet (a notification answered right after connecting): `updatedInput` is just the answers.
  const request = pendingRequests.get(args.agentId)?.get(args.requestId);
  let response: Record<string, unknown>;
  if (args.behavior === "deny") {
    response = {
      behavior: "deny",
      ...(args.actionId ? { selectedActionId: args.actionId } : {}),
      message: args.message ?? "Denied by user",
    };
  } else {
    response = { behavior: "allow", ...(args.actionId ? { selectedActionId: args.actionId } : {}) };
    if (args.answers) response.updatedInput = { ...(request?.input ?? {}), answers: args.answers };
    if (args.forSession) {
      // The provider's own allow rules (Claude's "always allow" suggestions), kept for this session only.
      const rules = sessionRules(request);
      if (rules.length === 0) throw new Error("这个请求不支持“本次会话允许”，请重新加载后再试");
      response.updatedPermissions = rules.map((suggestion) => ({ ...suggestion, destination: "session" }));
    }
  }
  // As the official app: wait for the daemon to resolve it, so a dropped send or a rejection surfaces.
  await requireClient().respondToPermissionAndWait(args.agentId, args.requestId, response as any, args.timeoutMs ?? 15000);
  pendingRequests.get(args.agentId)?.delete(args.requestId);
  return {};
}

// ---------------------------------------------------------------- terminals
// Request shapes and the attach order (claim the size, then subscribe with a visible-snapshot
// restore) follow the official app's terminal/runtime/terminal-stream-controller.ts and
// terminal-restore-options.ts (Apache-2.0). Stream bytes go to Swift through `native.term`,
// never through `emit` (the timeline's JSON event channel).

const TERMINAL_SCROLLBACK_LINES = 500;
const encoder = new TextEncoder();

/** terminalId → its observation on the active client. */
const terminals = new Map<string, { subscription: any }>();

function shapeTerminal(t: any) {
  return { id: t.id, name: t.name ?? "", title: t.title ?? null, cwd: t.cwd ?? null };
}

function serverFeatures(c: DaemonClient): any {
  return (c.getLastServerInfoMessage() as any)?.features ?? {};
}

async function listTerminals({ cwd, workspaceId }: { cwd: string; workspaceId?: string }) {
  const reply: any = await requireClient().listTerminals(cwd, undefined, workspaceId ? { workspaceId } : undefined);
  return { terminals: (reply.terminals ?? []).map(shapeTerminal) };
}

async function createTerminal(args: { cwd: string; workspaceId?: string; rows?: number; cols?: number }) {
  const reply: any = await requireClient().createTerminal(args.cwd, undefined, undefined, {
    ...(args.workspaceId ? { workspaceId: args.workspaceId } : {}),
    ...(args.rows && args.cols ? { size: { rows: args.rows, cols: args.cols } } : {}),
  });
  if (reply.error || !reply.terminal) throw new Error(reply.error ?? "无法创建终端");
  return { terminal: shapeTerminal(reply.terminal) };
}

/** A daemon without restore modes (< v0.1.81) sends a cell grid; draw its text. */
function gridToAnsi(state: any): Uint8Array {
  const rows: any[][] = [...(state.scrollback ?? []), ...(state.grid ?? [])];
  const text = rows.map((cells) => cells.map((c: any) => c?.char || " ").join("").replace(/\s+$/, "")).join("\r\n");
  const row = (state.cursor?.row ?? 0) + 1;
  const col = (state.cursor?.col ?? 0) + 1;
  return encoder.encode(`${text}\x1b[${row};${col}H`);
}

/**
 * Attaches (or re-attaches, after a reconnect or a route switch) to a terminal: every restore
 * redraws it from scratch, then live output follows. The SDK re-sends the same request when its
 * own socket reconnects, and that restore arrives the same way.
 */
async function attachTerminal({ terminalId, rows, cols }: { terminalId: string; rows?: number; cols?: number }) {
  const c = requireClient();
  await releaseTerminal(terminalId);
  const features = serverFeatures(c);
  const size = rows && cols ? { rows, cols } : null;
  if (size) {
    c.sendTerminalInput(terminalId, {
      type: "resize",
      ...size,
      ...(features["terminal-size-ownership"] === true ? { intent: "claim" } : {}),
    } as any);
  }
  const restore = features["terminal-restore-modes"] === true
    ? { mode: "visible-snapshot" as const, scrollbackLines: TERMINAL_SCROLLBACK_LINES, ...(size ? { size } : {}) }
    : undefined;
  const subscription = c.observeTerminal(
    terminalId,
    (event: any) => {
      if (terminals.get(terminalId)?.subscription !== subscription) return;
      if (event.type === "output") native.term(terminalId, "output", event.data);
      else if (event.type === "restore") native.term(terminalId, "restore", event.data);
      else if (event.type === "snapshot") native.term(terminalId, "restore", gridToAnsi(event.state));
    },
    restore ? { restore } : undefined,
  );
  terminals.set(terminalId, { subscription });
  subscription.subscribe({
    snapshot: () => {},
    update: (message: any) => {
      if (message.type !== "terminal_stream_exit" || terminals.get(terminalId)?.subscription !== subscription) return;
      terminals.delete(terminalId);
      native.term(terminalId, "exit", encoder.encode(message.payload?.error ?? ""));
    },
  });
  const payload: any = await subscription.ready;
  if (payload?.error) {
    if (terminals.get(terminalId)?.subscription === subscription) terminals.delete(terminalId);
    void subscription.release().catch(() => {});
    throw new Error(payload.error);
  }
  return {};
}

function releaseTerminal(terminalId: string): Promise<void> {
  const entry = terminals.get(terminalId);
  if (!entry) return Promise.resolve();
  terminals.delete(terminalId);
  return Promise.resolve(entry.subscription.release()).catch(() => {});
}

async function detachTerminal({ terminalId }: { terminalId: string }) {
  await releaseTerminal(terminalId);
  return {};
}

async function killTerminal({ terminalId }: { terminalId: string }) {
  await releaseTerminal(terminalId);
  const reply: any = await requireClient().killTerminal(terminalId);
  if (reply?.success === false) throw new Error("终端没有结束");
  return {};
}

/** Fire-and-forget, as the SDK's own send: no reply crosses back to Swift. */
function terminalInput(terminalId: string, data: string) {
  if (!client || !data) return;
  client.sendTerminalInput(terminalId, { type: "input", data });
}

function terminalResize(terminalId: string, rows: number, cols: number) {
  if (!client || !(rows > 0) || !(cols > 0)) return;
  client.sendTerminalInput(terminalId, { type: "resize", rows, cols } as any);
}

// ---------------------------------------------------------------- files (read only)

async function listDirectory({ cwd, path }: { cwd: string; path: string }) {
  const d: any = await requireClient().listDirectory(cwd, path || ".");
  return {
    path: d.path ?? path,
    entries: (d.entries ?? []).map((e: any) => ({
      name: e.name,
      path: e.path,
      kind: e.kind,
      size: typeof e.size === "number" ? e.size : null,
      modifiedAt: stamp(e.modifiedAt),
    })),
  };
}

/** A whole file, capped at `maxBytes` (the daemon refuses a larger one). */
async function readFile({ cwd, path, maxBytes }: { cwd: string; path: string; maxBytes: number }) {
  const file = await requireClient().readFile(cwd, path, undefined, maxBytes, 0);
  if (file.bytes.byteLength !== file.size) throw new Error("文件读取不完整");
  return { kind: file.kind, mime: file.mime, size: file.size, base64: native.base64(file.bytes) };
}

/** A one-time download link; `url` only on a direct route (relay hosts read over the socket). */
async function downloadToken({ cwd, path }: { cwd: string; path: string }) {
  const c = requireClient();
  const t: any = await c.requestDownloadToken(cwd, path);
  if (t.error || !t.token) throw new Error(t.error ?? "无法获取下载链接");
  const origin = origins.get(c) ?? null;
  return {
    fileName: t.fileName ?? null,
    mimeType: t.mimeType ?? null,
    size: t.size ?? null,
    url: origin ? `${origin}/api/files/download?token=${encodeURIComponent(t.token)}` : null,
  };
}

// ---------------------------------------------------------------- host overview (read only)

/**
 * Machine stats from the daemon's `host-overview` plugin (a built-in in the user's fork; other daemons
 * don't have it and this rejects). Uses the SDK's existing public plugin RPC; no protocol change.
 */
async function hostOverview() {
  const output: any = await requireClient().invokePluginRpc("host-overview", "host.overview", {});
  if (!output || typeof output !== "object" || !output.host) throw new Error("这台主机没有概况插件");
  return { overview: output };
}

// ---------------------------------------------------------------- usage (read only)

/**
 * Each provider's quota windows, as the daemon reports them (the SDK falls back to the older
 * `provider.usage.list` on daemons without `usageSources`). `supported: false` on daemons with neither.
 */
async function usageReports({ forceRefresh }: { forceRefresh?: boolean }) {
  const c = requireClient();
  if (!supportsUsageReports((c.getLastServerInfoMessage() as any)?.features)) return { supported: false, reports: [] };
  const payload = await c.listUsageReports(forceRefresh ? { forceRefresh: true } : {});
  return { supported: true, reports: payload.reports };
}

// ---------------------------------------------------------------- push tokens

/**
 * The SDK's own `register_push_token` (fire-and-forget; the daemon keeps a lease and renews it on each
 * register). The user's fork accepts `apns:<env>:<hex>` device tokens and `apns-la:<env>:<activityId>:<hex>`
 * Live Activity tokens beside Expo ones; other daemons ignore what they can't parse.
 */
async function registerPushToken({ token }: { token: string }) {
  const current = requireClient();
  // A fire-and-forget call on a dead socket is not a successful registration.
  if (!current.isConnected) throw new Error("等待主机重新连接");
  current.registerPushToken(token, token.startsWith("apns:") ? {
    enabled: true,
    events: { agentPermission: true, agentFinished: true, agentError: true,
      terminalNeedsInput: true, terminalFinished: true },
    plugins: { enabled: true, muted: [] },
  } : undefined);
  return {};
}

async function unregisterPushToken({ token }: { token: string }) {
  await requireClient().unregisterPushToken(token);
  return {};
}

const methods: Record<string, (args: any) => Promise<unknown>> = {
  connect,
  attempt,
  adopt,
  dropAttempt: async (args: { slot: string }) => dropAttempt(args),
  dropAttempts: async () => dropAttempts(),
  probe,
  resumeConnection: async () => {
    // A suspended transport may still look OPEN. The SDK probes first, resets
    // stale heartbeat deadlines and only replaces a silent transport.
    requireClient().ensureConnected({ verify: true });
    return {};
  },
  disconnect,
  listAgents,
  openTimeline,
  loadOlder,
  closeTimeline,
  listPins,
  listArchived,
  pinnedAgents,
  sendMessage,
  watchQueue,
  unwatchQueue: async (args) => unwatchQueue(args),
  withdrawQueue,
  promoteQueue,
  watchProviderChildren,
  unwatchProviderChildren,
  providerChildTimeline,
  cancelAgent,
  rewindAgent,
  respondToPermission,
  ping,
  readImage,
  fileSize,
  launchOptions,
  providers,
  createConversation,
  workspaceChoices,
  worktreeOptions,
  checkoutStatus,
  checkoutDiff,
  listTerminals,
  createTerminal,
  attachTerminal,
  detachTerminal,
  killTerminal,
  listDirectory,
  readFile,
  downloadToken,
  hostOverview,
  usageReports,
  registerPushToken,
  unregisterPushToken,
  folderAgents,
  getAgentDetail,
  setAgentFolder,
  setAgentFolders,
  ...agentActions,
};

(globalThis as any).__paseo = {
  terminalInput,
  terminalResize,
  call(id: number, method: string, argsJson: string) {
    const fn = methods[method];
    Promise.resolve()
      .then(() => {
        if (!fn) throw new Error(`unknown method ${method}`);
        return fn(JSON.parse(argsJson || "{}"));
      })
      .then(
        (value) => native.reply(id, null, JSON.stringify(value ?? {})),
        (error) => {
          const message = error instanceof Error ? error.message : String(error);
          const refusal = error instanceof DaemonHelloRejectedError && error.reason !== "incompatible_protocol";
          native.reply(id, refusal ? `[auth] ${message}` : message, "");
        },
      );
  },
};
