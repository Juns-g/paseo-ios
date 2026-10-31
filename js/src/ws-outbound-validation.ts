// Replaces the SDK's 10 MB zod-aot validator with the same official runtime Zod
// schema (as the monocode prototype does). Validation is not weakened.
import { WSOutboundMessageSchema } from "@getpaseo/protocol/messages";

export function validateWSOutboundMessage(value: unknown) {
  return WSOutboundMessageSchema.safeParse(value);
}
