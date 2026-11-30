import type { Message, SessionInfo } from "../types.ts";

export function channelNotification(from: SessionInfo, message: Message): Record<string, unknown> {
  return {
    jsonrpc: "2.0",
    method: "notifications/claude/channel",
    params: {
      content: JSON.stringify({ from, message }),
      meta: { message_id: message.id, sender: from.name || from.id, expects_reply: String(Boolean(message.expectsReply)) },
    },
  };
}
