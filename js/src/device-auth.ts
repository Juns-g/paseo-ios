// DeviceAuth wire contract from getpaseo/paseo b24fc900 (Apache-2.0).
// The released npm SDK predates these handshake frames. The build hooks them into
// the SDK's existing endpoint transport, after relay decryption and before session dispatch.
import { native } from "./polyfills";

// Adapted from packages/protocol/src/device-auth-transcript.ts
// Copyright (c) 2025-present Mohamed Boudra. Apache-2.0. Modified for a native signer.
export function buildDeviceAuthTranscript(serverId: string, daemonKey: string, nonce: string) {
  return new TextEncoder().encode(`paseo-device-auth/1\0${serverId}\0${daemonKey}\0${nonce}`);
}

type Pin = { serverId: string; publicKey: string; inviteDigest?: string };

export class DeviceAuth {
  authenticated = false;
  private challenge: Pin | null = null;
  private seenServerId: string | undefined;
  private pin: Pin | null;
  private readonly inviteDigest: string | undefined;

  constructor(
    private readonly key: string,
    private readonly expectedServerId?: string,
    private readonly relayKey?: string,
    private readonly invite?: string,
  ) {
    this.pin = readPin(key) ?? (expectedServerId ? readPin(`daemon:${expectedServerId}`) : null);
    if (invite && invite.length > 256) throw new Error("主机邀请无效");
    this.inviteDigest = invite ? native.inviteDigest(invite) : undefined;
  }

  private get pendingInvite() {
    return this.inviteDigest === this.pin?.inviteDigest ? undefined : this.invite;
  }

  hello() {
    this.challenge = null;
    this.authenticated = false;
    const publicKeyB64 = native.devicePublicKey();
    if (!publicKeyB64) throw new Error("无法读取此安装的设备身份");
    return {
      device: { alg: "ed25519", publicKeyB64, label: "Paseo iOS" },
      ...(this.pendingInvite ? { invite: this.pendingInvite } : {}),
    };
  }

  proof(frame: Record<string, unknown>) {
    const serverId = frame.serverId ?? this.expectedServerId ?? this.pin?.serverId;
    const daemonKey = frame.daemonPublicKeyB64;
    const nonce = frame.nonce;
    if (this.challenge || !validField(serverId, 256) || !validField(daemonKey, 512) || !validField(nonce, 1024)) {
      throw new Error("无效的设备认证挑战");
    }
    this.checkIdentity(serverId, daemonKey);
    const signatureB64 = native.signDeviceChallenge(buildDeviceAuthTranscript(serverId, daemonKey, nonce));
    if (!signatureB64) throw new Error("无法签署设备认证挑战");
    this.challenge = { serverId, publicKey: daemonKey };
    return { type: "hello.proof", alg: "ed25519", signatureB64 };
  }

  accept(serverId: string, hasAccount: boolean) {
    this.checkIdentity(serverId);
    if (this.authenticated) return;
    if (!this.challenge) {
      if (this.pin || readPin(`daemon:${serverId}`) || this.pendingInvite) throw new Error("主机未完成所需的设备认证");
      this.seenServerId = serverId;
      return;
    }
    if (this.challenge.serverId !== serverId) throw new Error("守护进程的身份与认证挑战不一致");
    if (this.pendingInvite && !hasAccount) throw new Error("主机未确认此设备的邀请");
    const pin = { ...this.challenge, inviteDigest: this.inviteDigest ?? this.pin?.inviteDigest };
    native.devicePin(this.key, JSON.stringify(pin));
    native.devicePin(`daemon:${serverId}`, JSON.stringify(pin));
    this.seenServerId = serverId;
    this.pin = pin;
    this.authenticated = true;
  }

  private checkIdentity(serverId: string, daemonKey?: string) {
    if ([this.expectedServerId, this.seenServerId, this.pin?.serverId].some(id => id && id !== serverId) ||
        (daemonKey && [this.relayKey, this.pin?.publicKey, readPin(`daemon:${serverId}`)?.publicKey]
          .some(key => key && key !== daemonKey))) {
      throw new Error("守护进程身份与已保存的连接不一致");
    }
  }
}

function readPin(scope: string): Pin | null {
  return JSON.parse(native.devicePin(scope, ""));
}

function validField(value: unknown, maxLength: number): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= maxLength && !value.includes("\0");
}

export function deviceRefusal(reason: string, accepts: string[]): string | undefined {
  switch (reason) {
    case "auth_required":
    case "invalid_credential":
    case "account_revoked": {
      const title = {
        auth_required: "主机要求设备认证",
        invalid_credential: "主机拒绝了设备凭据",
        account_revoked: "主机已撤销此设备的账户",
      }[reason];
      const recovery = accepts.includes("invite") ? "请向主机管理员索取邀请链接。"
        : accepts.includes("password") ? "请使用主机密码重新连接。" : "请联系主机管理员。";
      return `${title}。${recovery}`;
    }
    case "invalid_invite":
    case "invite_expired":
      return "主机拒绝了此邀请或邀请已过期，请索取新的邀请。";
  }
}
