import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { once } from "node:events";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import net from "node:net";
import { join, resolve } from "node:path";
import { test } from "node:test";
import { createInterface } from "node:readline";
import { pathToFileURL } from "node:url";

const packages = resolve(process.env.INTERCOM_TEST_PACKAGES);
const claude = join(packages, "agent-intercom-claude/claude");

test("Claude channel capability and one notification per inbound message", async () => {
  const work = mkdtempSync(resolve(".work/tmp/u-"));
  const priorInbox = process.env.CLAUDE_INTERCOM_INBOX;
  process.env.CLAUDE_INTERCOM_INBOX = join(work, "inbox");
  try {
    const { ClaudeIntercomRuntime } = await import(pathToFileURL(join(claude, "runtime.js")));
    const { handleMcpRequest } = await import(pathToFileURL(join(claude, "mcp-protocol.js")));
    const { channelNotification } = await import(pathToFileURL(join(claude, "channel.js")));
    const notifications = [];
    const runtime = new ClaudeIntercomRuntime({ sessionId: "unit", name: "unit", cwd: work, model: "test", startedAt: 1 },
      (from, message) => notifications.push(channelNotification(from, message)));
    const initialized = await handleMcpRequest({ id: 1, method: "initialize" }, runtime);
    assert.deepEqual(initialized.result.capabilities.experimental["claude/channel"], {});
    const from = { id: "sender", cwd: work, model: "test", pid: process.pid, startedAt: 1, lastActivity: 1 };
    const message = { id: "one", timestamp: 1, content: { text: "hello" } };
    runtime.handleIncomingMessage(from, message);
    runtime.handleIncomingMessage(from, message);
    runtime.handleIncomingMessage(from, { ...message, id: "two", expectsReply: true });
    assert.deepEqual(notifications.map((item) => item.method), ["notifications/claude/channel", "notifications/claude/channel"]);
    assert.deepEqual(notifications.map((item) => item.params.meta.message_id), ["one", "two"]);
  } finally {
    if (priorInbox === undefined) delete process.env.CLAUDE_INTERCOM_INBOX;
    else process.env.CLAUDE_INTERCOM_INBOX = priorInbox;
    rmSync(work, { recursive: true, force: true });
  }
});

test("Claude server surfaces mid-turn messages and unresolved asks", { timeout: 15000 }, async () => {
  const work = mkdtempSync(resolve(".work/tmp/c-"));
  const agent = join(work, "a");
  const inbox = join(work, "inbox.jsonl");
  const socketPath = join(agent, "intercom/broker.sock");
  mkdirSync(join(agent, "intercom"), { recursive: true });
  let client;
  let registrationCount = 0;
  let acknowledgments = 0;
  let registered;
  const registration = new Promise((resolve) => { registered = resolve; });
  const sockets = new Set();
  const broker = net.createServer((socket) => {
    sockets.add(socket);
    socket.on("close", () => sockets.delete(socket));
    let buffer = Buffer.alloc(0);
    socket.on("data", (chunk) => {
      buffer = Buffer.concat([buffer, chunk]);
      while (buffer.length >= 4 && buffer.length >= 4 + buffer.readUInt32BE(0)) {
        const length = buffer.readUInt32BE(0);
        const frame = JSON.parse(buffer.subarray(4, 4 + length));
        buffer = buffer.subarray(4 + length);
        if (frame.type === "health") send(socket, { type: "health_ok", requestId: frame.requestId, protocol: "pi-intercom", version: 3 });
        if (frame.type === "register") {
          client = socket;
          registrationCount += 1;
          registered();
        }
        if (frame.type === "list") send(socket, { type: "sessions", requestId: frame.requestId, sessions: [peer] });
        if (frame.type === "message_received") acknowledgments += 1;
        if (frame.type === "send") {
          send(socket, { type: "delivery_accepted", messageId: frame.message.id, deliveryId: "reply-delivery" });
          send(socket, { type: "delivered", messageId: frame.message.id, deliveryId: "reply-delivery" });
        }
      }
    });
  });
  function send(socket, frame) {
    const body = Buffer.from(JSON.stringify(frame));
    const header = Buffer.alloc(4);
    header.writeUInt32BE(body.length);
    socket.write(Buffer.concat([header, body]));
  }
  const peer = { id: "peer", name: "sender", cwd: work, model: "test", pid: process.pid, startedAt: 1, lastActivity: 1 };
  const env = { ...process.env, PI_CODING_AGENT_DIR: agent, CLAUDE_INTERCOM_INBOX: inbox };
  delete env.AGENT_INTERCOM_REMOTE_ENDPOINT;
  delete env.AGENT_INTERCOM_ACCESS_CREDENTIAL_PATH;
  await new Promise((resolve, reject) => broker.listen(socketPath, resolve).once("error", reject));
  const server = spawn(process.execPath, [join(claude, "server.js")], { env, stdio: ["pipe", "pipe", "pipe"] });
  const lines = createInterface({ input: server.stdout });
  const output = [];
  lines.on("line", (line) => output.push(JSON.parse(line)));
  let stderr = "";
  server.stderr.on("data", (chunk) => { stderr += chunk; });
  async function waitFor(predicate) {
    const deadline = Date.now() + 5000;
    while (!predicate()) {
      if (Date.now() > deadline) throw new Error(`timed out: ${stderr}`);
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
  }
  function request(id, method, params = {}) {
    server.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
  }
  function deliver(id, text, expectsReply = false) {
    send(client, { type: "message", deliveryId: `delivery-${id}`, from: peer, message: { id, timestamp: Date.now(), expectsReply, content: { text } } });
  }
  function hook(event) {
    const result = spawnSync(process.execPath, [join(claude, "hook.js")], { env, input: JSON.stringify({ hook_event_name: event, session_id: "session" }), encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    return result.stdout.trim() ? JSON.parse(result.stdout) : {};
  }
  try {
    request(1, "initialize");
    await waitFor(() => output.some((item) => item.id === 1));
    assert.deepEqual(output.find((item) => item.id === 1).result.capabilities.experimental["claude/channel"], {});
    await registration;
    request(3, "tools/call", { name: "intercom_whoami", arguments: {} });
    request(4, "ping");
    await waitFor(() => output.some((item) => item.id === 4));
    send(client, { type: "registered", protocol: "pi-intercom", version: 3, sessionId: "claude-test" });
    await waitFor(() => output.some((item) => item.id === 3));
    assert.equal(registrationCount, 1);
    deliver("message-1", "mid-turn message");
    await waitFor(() => output.some((item) => item.method === "notifications/claude/channel"));
    const first = hook("PostToolUse");
    assert.match(first.hookSpecificOutput.additionalContext, /mid-turn message/);
    assert.deepEqual(hook("PostToolUse"), {});
    assert.deepEqual(hook("UserPromptSubmit"), {});
    deliver("message-1", "mid-turn message");
    await waitFor(() => acknowledgments === 2);
    assert.equal(output.filter((item) => item.method === "notifications/claude/channel").length, 1);
    assert.deepEqual(hook("PostToolUse"), {});
    deliver("ask-1", "please answer", true);
    await waitFor(() => output.filter((item) => item.method === "notifications/claude/channel").length === 2);
    const stop = hook("Stop");
    assert.equal(stop.decision, "block");
    assert.match(stop.reason, /please answer/);
    assert.equal(hook("Stop").decision, "block");
    request(2, "tools/call", { name: "intercom_reply", arguments: { message: "done", reply_to: "ask-1" } });
    await waitFor(() => output.some((item) => item.id === 2));
    assert.equal(output.find((item) => item.id === 2).result.isError, undefined);
    assert.notEqual(hook("Stop").decision, "block");
    deliver("ask-2", "cancelled request", true);
    await waitFor(() => output.filter((item) => item.method === "notifications/claude/channel").length === 3);
    assert.match(hook("UserPromptSubmit").hookSpecificOutput.additionalContext, /cancelled request/);
    assert.equal(hook("Stop").decision, "block");
    send(client, { type: "ask_cancelled", messageId: "ask-2", fromSessionId: "peer", reason: "cancelled" });
    await waitFor(() => readFileSync(`${inbox}.replies`, "utf8").includes("ask-2"));
    assert.notEqual(hook("Stop").decision, "block");
    assert.equal(output.filter((item) => item.method === "notifications/claude/channel").length, 3);
    assert.equal(statSync(inbox).mode & 0o777, 0o600);
    assert.match(readFileSync(inbox, "utf8"), /mid-turn message/);
  } finally {
    server.stdin.end();
    if (server.exitCode === null) await once(server, "exit");
    lines.close();
    for (const socket of sockets) socket.destroy();
    await new Promise((resolve) => broker.close(resolve));
    rmSync(work, { recursive: true, force: true });
  }
});
