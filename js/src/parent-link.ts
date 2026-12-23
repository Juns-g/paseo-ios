/** Parent identities are opaque and can belong to another daemon. */
export function parentOf(agent: { parentAgentId?: unknown }, labels: Record<string, string>) {
  const nonempty = (value: unknown) => typeof value === "string" && value.trim() ? value : null;
  return {
    parentAgentId: nonempty(labels["paseo.parent-agent-id"]) ?? nonempty(labels["collab.by"])
      ?? nonempty(labels.parent_agent) ?? nonempty(agent.parentAgentId),
    parentServerId: nonempty(labels["paseo.parent-server-id"]) ?? nonempty(labels["collab.server"]),
  };
}
