// Use the pinned protocol's runtime Zod schemas and the same unknown-variant
// handling as its AOT validator. The build adds the source revision's provider
// metadata field to the schema, so it survives both normal and compact snapshots.
import { WSOutboundMessageSchema } from "@getpaseo/protocol/messages";
import { safeParseSkippingUnknownVariants } from "@getpaseo/protocol/validation/unknown-variants";

export function validateWSOutboundMessage(value: unknown) {
  return safeParseSkippingUnknownVariants(WSOutboundMessageSchema, value);
}
