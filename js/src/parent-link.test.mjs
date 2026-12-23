import assert from "node:assert/strict";
import test from "node:test";
import { parentOf } from "./parent-link.ts";

test("canonical labels take precedence and preserve cross-daemon identities", () => {
  assert.deepEqual(parentOf({ parentAgentId: "wire" }, {
    "paseo.parent-agent-id": " agent-on-remote ",
    "paseo.parent-server-id": "remote",
    "collab.by": "collaborator",
    "collab.server": "other",
    parent_agent: "legacy",
  }), { parentAgentId: " agent-on-remote ", parentServerId: "remote" });
});

test("empty labels fall through collaborator, legacy and wire parents in order", () => {
  const agent = { parentAgentId: "wire" };
  assert.deepEqual(parentOf(agent, {
    "paseo.parent-agent-id": " ",
    "paseo.parent-server-id": "",
    "collab.by": "collaborator",
    "collab.server": "remote",
    parent_agent: "legacy",
  }), { parentAgentId: "collaborator", parentServerId: "remote" });
  assert.deepEqual(parentOf(agent, { "collab.by": "", parent_agent: "legacy" }),
    { parentAgentId: "legacy", parentServerId: null });
  assert.deepEqual(parentOf(agent, { parent_agent: "\t" }),
    { parentAgentId: "wire", parentServerId: null });
  assert.deepEqual(parentOf({}, {}), { parentAgentId: null, parentServerId: null });
});
