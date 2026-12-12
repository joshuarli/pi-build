// Adds codemode model admission to the locked Pi package (see overlays/pi-codemode/admission.mjs).
// Every copy of the codemode executor must have exactly the expected shape; anything else fails
// the build before a file is written.
import { copyFileSync, existsSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join, relative, resolve, sep } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = dirname(dirname(fileURLToPath(import.meta.url)));
export const OVERLAY = join(root, "overlays/pi-codemode/admission.mjs");
/** Where the overlay lands in the package; both executor copies sit two levels below dist/. */
export const OVERLAY_TARGET = "dist/owned-codemode-admission.mjs";
export const IMPORT_LINE = 'import { admitScriptModels as piBuildAdmitScriptModels } from "../../owned-codemode-admission.mjs";\n';
export const WRAP = "models = piBuildAdmitScriptModels(models);";
export const UNKNOWN = "`Unknown ${type} model \"${ref}\". ${listHint}`";
export const REFUSAL = "models.refusal(name, type, ref, listHint)";
const HEADER = /function createModelGlobals\(models,\s?toolCallId,\s?sessionId,\s?calls,\s?publish,\s?addUsage,\s?addGeneratedImages\)\s?\{/g;
/** Text that marks a codemode executor copy. A file with any of them must be a recognized copy. */
const MARKERS = ["createModelGlobals", "runModelCall", '"models.classify"', '"models.generateImages"', "owned-codemode-admission"];
/** Exact occurrence counts in an unpatched Pi 1.10 executor. */
const SHAPE = [
  ["createModelGlobals", 2],
  ["createModelGlobals(ctx.modelRegistry,", 1],
  ["modelRegistry", 1],
  ["runModelCall", 3],
  [UNKNOWN, 1],
  ['"models.getModelsOfType"', 1],
  ['"models.getAvailableOfType"', 1],
  ['"models.getModelOfType"', 1],
  ['"models.classify"', 2],
  ['"models.generateImages"', 2],
  ["owned-codemode-admission", 0],
  ["piBuildAdmitScriptModels", 0],
];
const EXECUTOR_COPIES = [/^dist\/extensions\/codemode\/execute\.js$/, /^dist\/bundle\/chunks\/execute-[A-Z0-9]+\.js$/];

/** The package is not the exact Pi code this patch was written for; the build must stop. */
export class UnrecognizedPackageError extends Error {}

function count(text, needle) {
  return text.split(needle).length - 1;
}

function scripts(dir) {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) return scripts(path);
    return entry.isFile() && /\.[cm]?js$/.test(entry.name) ? [path] : [];
  });
}

/** The new content of every executor copy in the package, or an error naming the first mismatch. */
export function planPatch(packageDir) {
  const pkg = resolve(packageDir);
  const config = join(pkg, "dist/config.js");
  if (!existsSync(config) || !readFileSync(config, "utf8").includes("export function getAgentDir(")) {
    throw new UnrecognizedPackageError("unrecognized pi package: dist/config.js does not export getAgentDir");
  }
  if (existsSync(join(pkg, OVERLAY_TARGET))) throw new UnrecognizedPackageError(`${OVERLAY_TARGET} already exists`);
  const copies = scripts(pkg)
    .filter((path) => MARKERS.some((marker) => readFileSync(path, "utf8").includes(marker)))
    .map((path) => relative(pkg, path).split(sep).join("/"))
    .sort();
  const unexpected = copies.filter((path) => !EXECUTOR_COPIES.some((pattern) => pattern.test(path)));
  if (unexpected.length) throw new UnrecognizedPackageError(`unrecognized codemode model code in ${unexpected.join(", ")}`);
  for (const pattern of EXECUTOR_COPIES) {
    const matches = copies.filter((path) => pattern.test(path));
    if (matches.length !== 1) throw new UnrecognizedPackageError(`expected one codemode executor matching ${pattern}, found ${matches.length}`);
  }
  return copies.map((path) => {
    const source = readFileSync(join(pkg, path), "utf8");
    for (const [needle, expected] of SHAPE) {
      const actual = count(source, needle);
      if (actual !== expected) throw new UnrecognizedPackageError(`unrecognized codemode executor ${path}: ${JSON.stringify(needle)} occurs ${actual} times, expected ${expected}`);
    }
    const headers = source.match(HEADER) ?? [];
    if (headers.length !== 1) throw new UnrecognizedPackageError(`unrecognized codemode executor ${path}: createModelGlobals signature occurs ${headers.length} times, expected 1`);
    const content = IMPORT_LINE + source.replace(HEADER, (header) => header + WRAP).replace(UNKNOWN, REFUSAL);
    return { path, content };
  });
}

export function patchPackage(packageDir) {
  const pkg = resolve(packageDir);
  const plan = planPatch(pkg);
  for (const { path, content } of plan) writeFileSync(join(pkg, path), content);
  copyFileSync(OVERLAY, join(pkg, OVERLAY_TARGET));
  return plan.map(({ path }) => path);
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const [packageDir] = process.argv.slice(2);
  if (!packageDir) throw new Error("usage: node tools/patch-codemode-admission.mjs PI_CODING_AGENT_PACKAGE");
  try {
    for (const path of patchPackage(packageDir)) console.log(`codemode model admission: patched ${path}`);
  } catch (error) {
    if (!(error instanceof UnrecognizedPackageError)) throw error;
    console.error(`patch-codemode-admission: ${error.message}; nothing was written`);
    process.exitCode = 1;
  }
}
