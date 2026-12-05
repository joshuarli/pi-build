// Codemode model admission in the packaged runtime: scripts run only the models that the global
// agent settings admit, in the CLI bundle and in the SDK. Offline: every provider is a loopback fixture.
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { join, relative, resolve, sep } from "node:path";
import { pathToFileURL } from "node:url";
import { IMPORT_LINE, OVERLAY_TARGET, REFUSAL, UNKNOWN, WRAP, planPatch } from "../tools/patch-codemode-admission.mjs";

const modules = resolve(process.argv[2] ?? "");
const pkg = join(modules, "@earendil-works/pi-coding-agent");
assert(existsSync(join(pkg, "package.json")), "usage: node tests/codemode-admission.test.mjs NODE_MODULES");
const patcher = resolve("tools/patch-codemode-admission.mjs");
const scratch = resolve(".work/tmp");
mkdirSync(scratch, { recursive: true });
const tmp = mkdtempSync(join(scratch, "codemode-admission-"));
const ADMITTED = "opencode-go/jev-1.14";
const OTHER = "opencode-go/gpt-6-luna-decision";
const IMAGE = "openrouter/openai/gpt-image-2";
const SCRIPT = `const refs = (list) => list.map((model) => model.provider + "/" + model.id).sort();
const attempt = async (run) => {
  try {
    const result = await run();
    return { stopReason: result.stopReason, answers: result.answers ?? null, error: result.errorMessage ?? null };
  } catch (error) {
    return { refused: error.message };
  }
};
const context = { state: { text: "admission fixture" }, questions: { verdict: { type: "choice", instructions: "Pick one.", criteria: { yes: "Yes.", no: "No." } } } };
const result = {
  classifiers: refs(await models.getModelsOfType("classifier")),
  available: refs(await models.getAvailableOfType("classifier")),
  images: refs(await models.getModelsOfType("image")),
  chat: refs(await models.getModelsOfType("chat")),
  admittedLookup: (await models.getModelOfType("classifier", "opencode-go", "jev-1.14"))?.id ?? null,
  otherLookup: (await models.getModelOfType("classifier", "opencode-go", "gpt-6-luna-decision"))?.id ?? null,
  admitted: await attempt(() => models.classify({ provider: "opencode-go", id: "jev-1.14" }, context)),
  other: await attempt(() => models.classify({ provider: "opencode-go", id: "gpt-6-luna-decision" }, context)),
  image: await attempt(() => models.generateImages({ provider: "openrouter", id: "openai/gpt-image-2" }, { input: [{ type: "text", text: "a dot" }] })),
};
return "ADMISSION " + JSON.stringify(result);`;

/** Model requests that reached the loopback providers, other than the scripted chat model's. */
let modelRequests = [];
let toolResults = [];
const chunk = (delta, finish = null) => `data: ${JSON.stringify({ id: "fixture", object: "chat.completion.chunk", choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
const server = createServer((request, response) => {
  let body = "";
  request.on("data", (data) => { body += data; });
  request.on("end", () => {
    const payload = body ? JSON.parse(body) : {};
    if (request.url === "/chat/v1/chat/completions") {
      // The scripted chat model calls codemode once, then ends the turn after the tool result.
      const last = payload.messages.at(-1);
      response.writeHead(200, { "content-type": "text/event-stream" });
      if (last.role === "tool") {
        toolResults.push(typeof last.content === "string" ? last.content : JSON.stringify(last.content));
        response.end(chunk({ role: "assistant", content: "done" }) + chunk({}, "stop") + "data: [DONE]\n\n");
      } else {
        const call = { index: 0, id: "call_admission", type: "function", function: { name: "codemode", arguments: JSON.stringify({ code: SCRIPT }) } };
        response.end(chunk({ role: "assistant", tool_calls: [call] }) + chunk({}, "tool_calls") + "data: [DONE]\n\n");
      }
      return;
    }
    modelRequests.push({ url: request.url, model: payload.model });
    if (request.url === "/go/systemone") {
      const answers = Object.fromEntries(Object.entries(payload.questions).map(([id, question]) => {
        const labels = Object.keys(question.criteria);
        return [id, { type: "choice", choice: labels[0], probabilities: Object.fromEntries(labels.map((label, index) => [label, index ? 0.1 : 0.9])), confidence: 0.9 }];
      }));
      response.writeHead(200, { "content-type": "application/json" });
      response.end(JSON.stringify({ id: "fixture", answers }));
      return;
    }
    response.writeHead(404, { "content-type": "application/json" });
    response.end("{}");
  });
});

const escape = (text) => text.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&");

function parseResult(text) {
  const match = /ADMISSION (\{.*\})/s.exec(text);
  assert(match, `codemode result without admission output: ${text}`);
  return JSON.parse(match[1]);
}

function assertNothingAdmitted(result, where) {
  for (const key of ["classifiers", "available", "images", "chat"]) assert.deepEqual(result[key], [], `${where}: ${key} listed`);
  assert.equal(result.admittedLookup, null, where);
  assert.equal(result.otherLookup, null, where);
  for (const [key, call, ref] of [["admitted", "classify", ADMITTED], ["other", "classify", OTHER], ["image", "generateImages", IMAGE]]) {
    assert.match(result[key].refused ?? "", new RegExp(`^models\\.${call}\\(\\) refused "${escape(ref)}" and sent no request: no model is admitted; .*codemode\\.admittedModels .*settings\\.json`), `${where}: ${key}`);
  }
  assert.deepEqual(modelRequests, [], `${where}: a model request reached a provider`);
}

function assertOnlyAdmitted(result, where) {
  assert.deepEqual(result.classifiers, [ADMITTED], where);
  assert.deepEqual(result.available, [ADMITTED], where);
  assert.deepEqual(result.images, [], where);
  assert.deepEqual(result.chat, [], where);
  assert.equal(result.admittedLookup, "jev-1.14", where);
  assert.equal(result.otherLookup, null, where);
  assert.equal(result.admitted.stopReason, "stop", `${where}: ${JSON.stringify(result.admitted)}`);
  assert.equal(result.admitted.answers.verdict.choice, "yes", where);
  assert.match(result.other.refused ?? "", new RegExp(`^models\\.classify\\(\\) refused "${escape(OTHER)}" and sent no request: it is not listed in codemode\\.admittedModels`), where);
  assert.match(result.image.refused ?? "", new RegExp(`^models\\.generateImages\\(\\) refused "${escape(IMAGE)}" and sent no request: it is not listed in codemode\\.admittedModels`), where);
  assert.deepEqual(modelRequests, [{ url: "/go/systemone", model: "jev-1.14" }], `${where}: only the admitted model's request may arrive`);
}

/** Every file in the runtime, apart from the overlay itself, that carries codemode model code. */
function executorCopies(dir) {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) return executorCopies(path);
    if (!entry.isFile() || !/\.[cm]?js$/.test(entry.name) || path.endsWith(sep + OVERLAY_TARGET.split("/").join(sep))) return [];
    const text = readFileSync(path, "utf8");
    return ["createModelGlobals", "runModelCall", '"models.classify"'].some((marker) => text.includes(marker)) ? [path] : [];
  });
}

/** Every file under dir with its digest, to show that a rejected patch wrote nothing. */
function snapshot(dir) {
  return Object.fromEntries(readdirSync(dir, { recursive: true, withFileTypes: true }).filter((entry) => entry.isFile()).map((entry) => {
    const path = join(entry.parentPath, entry.name);
    return [path, createHash("sha256").update(readFileSync(path)).digest("hex")];
  }));
}

try {
  await new Promise((resolveListen) => server.listen(0, "127.0.0.1", resolveListen));
  const base = `http://127.0.0.1:${server.address().port}`;
  const agentDir = join(tmp, "agent");
  const cwd = join(tmp, "project");
  mkdirSync(agentDir);
  mkdirSync(join(cwd, ".pi"), { recursive: true });
  writeFileSync(join(agentDir, "models.json"), JSON.stringify({ providers: {
    fixture: { baseUrl: `${base}/chat/v1`, api: "openai-completions", apiKey: "fixture-only", models: [{ id: "scripted", name: "Scripted", reasoning: false, input: ["text"], contextWindow: 32000, maxTokens: 1024, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 } }] },
    "opencode-go": { baseUrl: `${base}/go` },
    openrouter: { baseUrl: `${base}/openrouter` },
  } }));
  const globalSettings = (settings) => writeFileSync(join(agentDir, "settings.json"), JSON.stringify(settings));
  const env = { PATH: process.env.PATH, HOME: tmp, TMPDIR: tmp, PI_CODING_AGENT_DIR: agentDir, PI_OFFLINE: "1", NO_COLOR: "1", OPENCODE_API_KEY: "fixture-only", OPENROUTER_API_KEY: "fixture-only" };

  // The CLI bundle, end to end: the scripted chat model runs the script through the codemode tool.
  const cli = async (where, args) => {
    modelRequests = [];
    toolResults = [];
    const child = spawn(process.execPath, [join(pkg, "dist/bundle/cli.js"), "-p", "--no-session", "--provider", "fixture", "--model", "scripted", ...args, "run the script"], { cwd, env, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    child.stdout.on("data", (data) => { output += data; });
    child.stderr.on("data", (data) => { output += data; });
    const timer = setTimeout(() => child.kill("SIGKILL"), 60_000);
    const status = await new Promise((resolveExit) => child.on("close", resolveExit));
    clearTimeout(timer);
    assert.equal(status, 0, `${where}: ${output}`);
    assert.equal(toolResults.length, 1, `${where}: codemode did not run: ${output}`);
    assert.match(toolResults[0], /^Script completed/, where);
    return parseResult(toolResults[0]);
  };
  rmSync(join(agentDir, "settings.json"), { force: true });
  assertNothingAdmitted(await cli("CLI default", ["--tools", "codemode"]), "CLI default");
  globalSettings({ codemode: { admittedModels: [ADMITTED] } });
  assertOnlyAdmitted(await cli("CLI admitted", ["--tools", "codemode"]), "CLI admitted");
  // A trusted project's settings apply (they alone activate codemode here) but cannot admit models.
  globalSettings({});
  writeFileSync(join(cwd, ".pi/settings.json"), JSON.stringify({ defaultTools: ["codemode"], codemode: { admittedModels: [ADMITTED, OTHER, IMAGE] } }));
  assertNothingAdmitted(await cli("CLI project settings", ["--approve"]), "CLI project settings");
  rmSync(join(cwd, ".pi/settings.json"));
  console.log("ok: codemode CLI scripts run only globally admitted models; project settings cannot admit models");

  // Both executor copies in process, through the SDK model runtime.
  Object.assign(process.env, env);
  const sdk = await import(pathToFileURL(join(pkg, "dist/index.js")).href);
  const runtime = await sdk.ModelRuntime.create();
  const ctx = { modelRegistry: runtime, tools: [], sessionManager: { getSessionId: () => "admission", getBranch: () => [] }, executeTool: async () => { throw new Error("no tools"); } };
  const bundled = readdirSync(join(pkg, "dist/bundle/chunks")).find((file) => /^execute-[A-Z0-9]+\.js$/.test(file));
  for (const path of ["dist/extensions/codemode/execute.js", `dist/bundle/chunks/${bundled}`]) {
    const { executeCodemode } = await import(pathToFileURL(join(pkg, path)).href);
    const run = async () => {
      modelRequests = [];
      const outcome = await executeCodemode("admission", { code: SCRIPT }, undefined, undefined, ctx, { models: true });
      return parseResult(outcome.content.filter((item) => item.type === "text").map((item) => item.text).join("\n"));
    };
    rmSync(join(agentDir, "settings.json"), { force: true });
    assertNothingAdmitted(await run(), `${path} default`);
    globalSettings({ codemode: { admittedModels: [ADMITTED] } });
    assertOnlyAdmitted(await run(), `${path} admitted`);
    globalSettings({ codemode: { admittedModels: ["opencode-go/*"] } });
    const glob = await run();
    assert.deepEqual(glob.classifiers, []);
    assert.match(glob.admitted.refused, /codemode\.admittedModels in .* must be an array of exact "provider\/id" strings without globs, so no model is admitted/);
    assert.deepEqual(modelRequests, [], `${path}: a glob admitted a model`);
  }
  console.log("ok: both codemode executor copies refuse unadmitted models in process");

  // Every executor copy in the runtime, wherever it is, carries the admission wrapper.
  const copies = executorCopies(modules).map((path) => relative(pkg, path).split(sep).join("/")).sort();
  assert.equal(copies.length, 2, copies.join(", "));
  assert.match(copies[0], /^dist\/bundle\/chunks\/execute-[A-Z0-9]+\.js$/);
  assert.equal(copies[1], "dist/extensions/codemode/execute.js");
  for (const path of copies) {
    const text = readFileSync(join(pkg, path), "utf8");
    assert(text.startsWith(IMPORT_LINE) && text.split(WRAP).length === 2 && text.split(REFUSAL).length === 2, `${path} lacks model admission`);
  }
  assert(existsSync(join(pkg, OVERLAY_TARGET)));

  // The patcher fails closed: only the exact unpatched executor shape in every copy is accepted.
  const shipped = join(tmp, "shipped");
  cpSync(pkg, shipped, { recursive: true });
  assert.throws(() => planPatch(shipped), /owned-codemode-admission\.mjs already exists/);
  const pristine = join(tmp, "pristine");
  cpSync(shipped, pristine, { recursive: true });
  unlinkSync(join(pristine, OVERLAY_TARGET));
  assert.throws(() => planPatch(pristine), /unrecognized codemode executor dist\/bundle\/chunks\/execute-/);
  for (const path of copies) {
    const text = readFileSync(join(pristine, path), "utf8");
    writeFileSync(join(pristine, path), text.slice(IMPORT_LINE.length).replace(WRAP, "").replace(REFUSAL, UNKNOWN));
  }
  const plan = planPatch(pristine);
  assert.deepEqual(plan.map(({ path }) => path), copies);
  for (const { path, content } of plan) assert.equal(content, readFileSync(join(pkg, path), "utf8"), `${path} differs from the patcher's output`);
  const variants = [
    ...copies.map((path) => [`${path} with a changed refusal anchor`, (dir) => writeFileSync(join(dir, path), readFileSync(join(dir, path), "utf8").replace(UNKNOWN, UNKNOWN.replace("Unknown", "Unrecognized"))), /occurs 0 times, expected 1/]),
    ...copies.map((path) => [`${path} with a changed signature`, (dir) => writeFileSync(join(dir, path), readFileSync(join(dir, path), "utf8").replace(/addUsage,\s?addGeneratedImages\)/, "addGeneratedImages, addUsage)")), /createModelGlobals signature occurs 0 times/]),
    ["without the bundle copy", (dir) => unlinkSync(join(dir, copies[0])), /expected one codemode executor matching .*bundle.*, found 0/],
    ["with a third copy", (dir) => writeFileSync(join(dir, "dist/core/model-calls.js"), "export const runModelCall = 1;\n"), /unrecognized codemode model code in dist\/core\/model-calls\.js/],
  ];
  for (const [name, alter, error] of variants) {
    const altered = join(tmp, "altered");
    rmSync(altered, { recursive: true, force: true });
    cpSync(pristine, altered, { recursive: true });
    alter(altered);
    const before = snapshot(altered);
    const result = spawnSync(process.execPath, [patcher, altered], { encoding: "utf8" });
    assert.notEqual(result.status, 0, `patcher accepted input ${name}`);
    assert.equal(result.status, 1, name);
    assert.match(result.stderr, error, name);
    assert.match(result.stderr, /^patch-codemode-admission: .*; nothing was written\n$/, name);
    assert.deepEqual(snapshot(altered), before, `patcher wrote files for input ${name}`);
  }
  console.log(`ok: the admission patcher reproduces the shipped executors and rejects ${variants.length} altered inputs without writing`);
} finally {
  server.close();
  rmSync(tmp, { recursive: true, force: true });
}
