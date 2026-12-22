// Adapted from getpaseo/paseo b24fc900, packages/client/src/daemon-client-core.ts
// (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra). Build-time adaptation of
// the npm 0.22.0 handshake to use a native signer. Each hook must match exactly once.
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

export const deviceAuthSDK = {
  name: "paseo-device-auth",
  setup(build) {
    // Authentication-bearing connection inputs from the same fixed reference. Relay and
    // WebSocket URL construction stay with the SDK and credentials are never in the socket URL.
    build.onLoad({ filter: /@getpaseo[\/]protocol[\/]dist[\/](host-target|connection-offer-wire|daemon-endpoints)\.js$/ }, async ({ path }) => {
      let source = await readFile(path, "utf8");
      function replace(before, after) {
        if (source.split(before).length !== 2) throw new Error(`DeviceAuth target hook changed: ${before}`);
        source = source.replace(before, after);
      }
      if (path.endsWith("/host-target.js")) {
        replace('        offer,\n        password,', '        offer,\n        password,\n        invite: offer.invite,');
        replace('        password: parts.password,', '        password: parts.password,\n        invite: parts.invite,');
        replace('    return { kind: "socket", url: url.toString(), password, description: url.origin };',
          '    const invite = url.searchParams.get("invite") || undefined;\n    url.searchParams.delete("invite");\n    return { kind: "socket", url: url.toString(), password, invite, description: url.origin };');
      } else if (path.endsWith("/connection-offer-wire.js")) {
        replace('const minimumSecurity = input.minimumSecurityMode', 'const invite = input.invite === undefined ? {} : { invite: input.invite };\n    const minimumSecurity = input.minimumSecurityMode');
        replace('            ...minimumSecurity,', '            ...minimumSecurity,\n            ...invite,');
        replace('        relay,\n        ...minimumSecurity,', '        relay,\n        ...minimumSecurity,\n        ...invite,');
        replace('const minimumSecurityMode = record.minimumSecurityMode ===', 'if (record.invite !== undefined && (typeof record.invite !== "string" || !record.invite || record.invite.length > 256)) throw new Error("Invalid connection offer invite");\n    const minimumSecurityMode = record.minimumSecurityMode ===');
        replace('        minimumSecurityMode,', '        minimumSecurityMode,\n        invite: record.invite,');
      } else {
        replace('        routeId,\n        ...(security', '        routeId,\n        invite: url.searchParams.get("invite") || undefined,\n        ...(security');
        replace('        useTls: parsed.searchParams.get("ssl") === "true",', '        useTls: parsed.searchParams.get("ssl") === "true",\n        invite: parsed.searchParams.get("invite") || undefined,');
      }
      return { contents: source, loader: "js" };
    });
    build.onLoad({ filter: /@getpaseo[\/]client[\/]dist[\/]daemon-client-core\.js$/ }, async ({ path }) => {
      let source = await readFile(path, "utf8");
      function replace(before, after) {
        if (source.split(before).length !== 2) throw new Error(`DeviceAuth SDK hook changed: ${before}`);
        source = source.replace(before, after);
      }
      const adapter = fileURLToPath(new URL("src/device-auth.ts", import.meta.url));
      source = `import { deviceRefusal } from ${JSON.stringify(adapter)};\n${source}`;
      replace(
        'function describeHelloRejection(rejection) {',
        'function describeHelloRejection(rejection) {\n    const refusal = deviceRefusal(rejection.reason, rejection.accepts);\n    if (refusal) return refusal;',
      );
      replace(
        '            this.sendJsonMessage("hello", "hello", {',
        `            const device = this.config.deviceAuth?.hello();
            if (device) capabilities.device_auth = true;
            await this.sendJsonMessage("hello", "hello", {
                ...device,`,
      );
      replace(
        '        const validationTrace = this.beginTraceSection("paseo.ws.validate");',
        `        if (parsedJson?.type === "hello.challenge") {
            if (this.connectionState.status !== "connecting" || !this.config.deviceAuth) return;
            try {
                const proof = this.config.deviceAuth.proof(parsedJson);
                const transport = this.transport;
                this.sendJsonMessage("hello.proof", "hello.proof", proof).catch((error) => {
                    if (this.transport === transport) this.failNativeDeviceAuth(error);
                });
            } catch (error) {
                this.failNativeDeviceAuth(error);
            }
            return;
        }
        const validationTrace = this.beginTraceSection("paseo.ws.validate");`,
      );
      replace(
        '                this.applyServerFrameNegotiation(serverInfo);',
        `                try {
                    this.config.deviceAuth?.accept(serverInfo.serverId, consumerMessage.payload.currentAccount != null);
                } catch (error) {
                    this.failNativeDeviceAuth(error);
                    return;
                }
                this.applyServerFrameNegotiation(serverInfo);`,
      );
      replace(
        '    disposeTransport(code = 1001, reason = "Reconnecting") {',
        `    failNativeDeviceAuth(error) {
        this.setReconnectEnabled(false);
        this.lastErrorValue = error instanceof Error ? error.message : "设备认证失败";
        this.disposeTransport(4401, "Device authentication failed");
        this.scheduleReconnect({ reason: this.lastErrorValue, event: "DAEMON_IDENTITY_MISMATCH" });
    }
    disposeTransport(code = 1001, reason = "Reconnecting") {`,
      );
      return { contents: source, loader: "js" };
    });
  },
};
