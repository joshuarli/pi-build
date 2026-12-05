// Codemode model admission, added to the locked Pi package by tools/patch-codemode-admission.mjs.
// Pi gives codemode scripts a `models` global that runs classifier and image models with the
// session's credentials, and no Pi setting limits it. The patched createModelGlobals() wraps the
// model registry with admitScriptModels(), so scripts see and run only the exact "provider/id"
// models listed in `codemode.admittedModels` of the global agent settings. Project settings are
// never read here, so a repository cannot widen admission.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { getAgentDir } from "./config.js";

export const ADMISSION_SETTING = "codemode.admittedModels";
// One provider ID without "/", then the model ID; whitespace and glob characters are rejected.
const MODEL_REF = /^[^\s/*?[\]]+\/[^\s*?[\]]+$/;

/** The admitted refs from the global agent settings file, or why none are admitted. */
function readAdmission() {
  const path = join(getAgentDir(), "settings.json");
  let settings;
  try {
    settings = JSON.parse(readFileSync(path, "utf8").replace(/^\uFEFF/, ""));
  } catch (error) {
    if (error?.code === "ENOENT") return { path, admitted: new Set() };
    return { path, admitted: new Set(), problem: `${path} could not be read (${error instanceof Error ? error.message : String(error)})` };
  }
  const value = settings?.codemode?.admittedModels;
  if (value === undefined) return { path, admitted: new Set() };
  if (!Array.isArray(value) || !value.every((ref) => typeof ref === "string" && MODEL_REF.test(ref))) {
    return { path, admitted: new Set(), problem: `${ADMISSION_SETTING} in ${path} must be an array of exact "provider/id" strings without globs` };
  }
  return { path, admitted: new Set(value) };
}

/**
 * The model registry as codemode scripts may use it: listings and lookups return only admitted
 * models, and classify() and generateImages() throw before any request for any other model.
 * The setting is read once per script.
 */
export function admitScriptModels(models) {
  const { path, admitted, problem } = readAdmission();
  const isAdmitted = (model) =>
    typeof model?.provider === "string" &&
    typeof model.id === "string" &&
    !model.provider.includes("/") &&
    admitted.has(`${model.provider}/${model.id}`);
  const refusal = (name, ref) => {
    const reason = problem
      ? `${problem}, so no model is admitted`
      : admitted.size === 0
        ? `no model is admitted; add its exact "provider/id" to the ${ADMISSION_SETTING} array in ${path}`
        : `it is not listed in ${ADMISSION_SETTING} in ${path}, which admits ${[...admitted].join(", ")}`;
    return `${name}() refused "${ref}" and sent no request: ${reason}. Project settings cannot admit models.`;
  };
  const guard = (name, run) => (model, ...rest) => {
    if (!isAdmitted(model)) throw new Error(refusal(name, `${model?.provider}/${model?.id}`));
    return run(model, ...rest);
  };
  return {
    getModelsOfType: (type, provider) => models.getModelsOfType(type, provider).filter(isAdmitted),
    getAvailableOfType: async (type, provider, options) =>
      (await models.getAvailableOfType(type, provider, options)).filter(isAdmitted),
    getModelOfType: (type, provider, id) => {
      const model = models.getModelOfType(type, provider, id);
      return isAdmitted(model) ? model : undefined;
    },
    classify: guard("models.classify", (model, context, options) => models.classify(model, context, options)),
    generateImages: guard("models.generateImages", (model, context, options) => models.generateImages(model, context, options)),
    /** The message for a requested model that did not resolve to an admitted model of the type. */
    refusal: (name, type, ref, listHint) =>
      !problem && admitted.has(ref) ? `Unknown ${type} model "${ref}". ${listHint}` : refusal(name, ref),
  };
}
