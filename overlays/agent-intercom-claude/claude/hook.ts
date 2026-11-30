import { closeSync, existsSync, openSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import type { InboxEntry } from "./inbox.ts";

for (const signal of ["SIGINT", "SIGTERM", "SIGHUP", "SIGQUIT"] as const) {
  process.once(signal, () => {
    process.removeAllListeners(signal);
    process.kill(process.pid, signal);
  });
}

function parseEntry(line: string): InboxEntry {
  const value: unknown = JSON.parse(line);
  if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("Invalid Intercom inbox entry");
  const entry = value as Record<string, unknown>;
  if (typeof entry.ts !== "number" || typeof entry.fromId !== "string" || typeof entry.messageId !== "string"
      || typeof entry.expectsReply !== "boolean" || typeof entry.text !== "string"
      || (entry.fromName !== undefined && typeof entry.fromName !== "string")
      || (entry.replyTo !== undefined && typeof entry.replyTo !== "string")) throw new Error("Invalid Intercom inbox entry");
  const attachments: NonNullable<InboxEntry["attachments"]> = [];
  if (entry.attachments !== undefined) {
    if (!Array.isArray(entry.attachments)) throw new Error("Invalid Intercom inbox attachment");
    for (const item of entry.attachments) {
      if (!item || typeof item !== "object" || Array.isArray(item)) throw new Error("Invalid Intercom inbox attachment");
      const attachment: Record<string, unknown> = item;
      const { type, name, content, language } = attachment;
      if ((type !== "file" && type !== "snippet" && type !== "context") || typeof name !== "string"
          || typeof content !== "string" || (language !== undefined && typeof language !== "string")) {
        throw new Error("Invalid Intercom inbox attachment");
      }
      attachments.push({ type, name, content, ...(language !== undefined ? { language } : {}) });
    }
  }
  return {
    ts: entry.ts, fromId: entry.fromId, messageId: entry.messageId, expectsReply: entry.expectsReply, text: entry.text,
    ...(typeof entry.fromName === "string" ? { fromName: entry.fromName } : {}),
    ...(typeof entry.replyTo === "string" ? { replyTo: entry.replyTo } : {}),
    ...(entry.attachments !== undefined ? { attachments } : {}),
  };
}

function formatMessage(entry: InboxEntry): string {
  const attachments = entry.attachments?.map((item) => `\nAttachment ${item.name}:\n${item.content}`).join("") || "";
  return `Intercom ${entry.expectsReply ? "ask" : "message"} ${entry.messageId} from ${entry.fromName || entry.fromId}:\n${entry.text}${attachments}`;
}

function runHook(path: string, event: string): Record<string, unknown> {
  if (!["PostToolUse", "UserPromptSubmit", "Stop"].includes(event)) throw new Error(`Unsupported hook event: ${event}`);
  const lock = `${path}.cursor.lock`;
  const deadline = Date.now() + 5000;
  let lockFd: number;
  for (;;) {
    try {
      lockFd = openSync(lock, "wx", 0o600);
      break;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "EEXIST" || Date.now() >= deadline) throw error;
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10);
    }
  }
  try {
    const content = readFileSync(path, "utf8");
    const complete = content.slice(0, content.lastIndexOf("\n") + 1);
    const lines = complete ? complete.slice(0, -1).split("\n") : [];
    const entries = lines.map(parseEntry);
    const cursorPath = `${path}.cursor`;
    const cursor = existsSync(cursorPath) ? Number(readFileSync(cursorPath, "utf8")) : 0;
    if (!Number.isSafeInteger(cursor) || cursor < 0 || cursor > entries.length) throw new Error("Invalid Intercom inbox cursor");
    const unseen = entries.slice(cursor);
    const repliedPath = `${path}.replies`;
    const replied = new Set(existsSync(repliedPath) ? readFileSync(repliedPath, "utf8").split("\n").filter(Boolean).map((line) => {
      const value: unknown = JSON.parse(line);
      if (typeof value !== "string") throw new Error("Invalid Intercom reply entry");
      return value;
    }) : []);
    const asks = event === "Stop" ? entries.filter((entry) => entry.expectsReply && !replied.has(entry.messageId)) : [];
    const byId = new Map([...unseen, ...asks].map((entry) => [entry.messageId, entry]));
    const messages = [...byId.values()].map(formatMessage).join("\n\n");
    if (unseen.length) {
      const temporary = `${cursorPath}.${randomUUID()}`;
      try {
        writeFileSync(temporary, String(entries.length), { mode: 0o600, flag: "wx" });
        renameSync(temporary, cursorPath);
      } finally {
        if (existsSync(temporary)) unlinkSync(temporary);
      }
    }
    if (!messages) return {};
    if (event === "Stop") return { decision: "block", reason: `${messages}\n\nReply to unanswered asks with intercom_reply before stopping.` };
    return { hookSpecificOutput: { hookEventName: event, additionalContext: messages } };
  } finally {
    closeSync(lockFd);
    unlinkSync(lock);
  }
}

const path = process.env.CLAUDE_INTERCOM_INBOX;
if (!path) throw new Error("CLAUDE_INTERCOM_INBOX must identify this Claude session's inbox");
const input: unknown = JSON.parse(readFileSync(0, "utf8"));
if (!input || typeof input !== "object" || !("hook_event_name" in input) || typeof input.hook_event_name !== "string") {
  throw new Error("Invalid Claude hook input");
}
process.stdout.write(`${JSON.stringify(runHook(path, input.hook_event_name))}\n`);
