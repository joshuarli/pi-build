##! Build, fetch, package and record immutable Pi runtime archives.

use archive_lib
use common
use hashing
use ordered_json
use pack_lib
use vendor_lib

const TARGETS = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]
const PROFILES = ["full", "headless-usr"]
const BUILD_TOOL_FILES = [
  "tools/headless.mjs", "tools/compile-devin.mjs", "tools/patch-codemode-admission.mjs",
  "overlays/pi-codemode/admission.mjs", "bootstrap/buildlib-tasks.lock",
]

## SHA-256 over every XSH tool file, the build helper scripts and the bootstrap lock.
export proc builder_tools_digest(root: Path) -> Result[Str, Error] {
  var paths: List[Path] = []
  let xsh = (root / "tools").glob("*.xsh")? |> collect()
  paths += xsh
  for relative in BUILD_TOOL_FILES {
    paths += [root / relative]
  }
  paths = paths |> sort-by { |path| path.display() } |> collect()
  var blobs: List[Bytes] = []
  for path in paths {
    blobs += [path.read_bytes()?]
  }
  Ok(hash.sha256(bytes.concat(blobs)).hex())
}

proc pinned_tool(tools: Map[Any], name: Str) -> Result[Str, Error] {
  match common.field(tools, name) {
    value is Str if value != "" => Ok(value)
    else => { fail f"bootstrap.lock.json tools.{name} must be a nonempty string" }
  }
}

proc version_text(command: List[Str], env_map: Map[Bytes]?) -> Result[Str, Error] {
  let result = common.run_stdout(command, env_map: env_map)?
  Ok(common.trim_newlines(result.stdout))
}

proc copy_file_mode(source: Path, target: Path) -> Result[Unit, Error] {
  let info = fs.stat(source, follow_symlinks: true)?
  let _ = fs.copy_file(source, target, overwrite: true, mode: info.mode.bit_and(0o777))?
  Ok()
}

proc files_equal(first: Path, second: Path) -> Bool {
  if !common.is_file(first) or !common.is_file(second) {
    return false
  }
  match first.read_bytes() {
    Ok(left) => match second.read_bytes() {
      Ok(right) => left == right
      Err(_) => false
    }
    Err(_) => false
  }
}

proc runtime_package(version: Str) -> Str {
  var lines: List[Str] = [
    "{",
    "  \"name\": \"usr-pi-offline-runtime\",",
    "  \"private\": true,",
    f"  \"version\": \"{version}\",",
    "  \"type\": \"module\",",
    "  \"dependencies\": {",
    f"    \"@earendil-works/pi-coding-agent\": \"{version}\",",
    f"    \"@earendil-works/pi-ai\": \"{version}\",",
    f"    \"@earendil-works/pi-tui\": \"{version}\",",
    f"    \"@earendil-works/pi-agent-core\": \"{version}\",",
    "    \"pi-subagents\": \"file:tars/subagents.tgz\",",
    "    \"pi-muse-subscription\": \"file:tars/muse.tgz\",",
    "    \"tsx\": \"4.20.6\",",
    "    \"typebox\": \"1.3.27\",",
    "    \"yaml\": \"2.8.3\"",
    "  },",
    "  \"overrides\": {",
    "    \"@types/node\": \"24.19.2\",",
    "    \"encodeurl\": \"2.0.1\",",
    "    \"undici-types\": \"7.24.6\"",
    "  }",
    "}",
  ]
  lines.join(separator: "\n") + "\n"
}

proc provenance_matches(text: Str, revision: Str, profile: Str, version: Str, source: Str) -> Result[Map[Any]?, Error] {
  match json.decode(text) {
    Ok(decoded) => match decoded {
      map is Map[Any] => {
        let matches = common.field(map, "builder_revision") == revision
          and common.field(map, "profile") == profile
          and common.field(map, "version") == version
          and common.field(map, "sources_sha256") == source
        if matches {
          Ok(map)
        } else {
          Ok(null)
        }
      }
      else => Ok(null)
    }
    Err(_) => Ok(null)
  }
}

## Run the complete build pipeline for one target and profile.
export proc build(
  root: Path, target: Str, profile: Str, work_arg: Str, output_arg: Str, version: Str,
) -> Result[Int, Error] {
  let resolved_root = root.resolve()?
  let work = common.resolve_loose(resolved_root / work_arg)?
  let output = common.resolve_loose(resolved_root / output_arg)?
  let allowed_work = common.resolve_loose(resolved_root / ".work")?
  let allowed_dist = common.resolve_loose(resolved_root / "dist")?
  if !common.path_within(work, allowed_work) {
    eprint f"build path escapes .work: {work}"
    return Ok(1)
  }
  if !common.path_within(output, allowed_dist) and !common.path_within(output, allowed_work) {
    eprint f"output path escapes dist/.work: {output}"
    return Ok(1)
  }
  if !(profile in PROFILES) {
    eprint f"unsupported profile: {profile}"
    return Ok(2)
  }
  if !(target in TARGETS) {
    eprint f"unsupported target: {target}"
    return Ok(2)
  }
  let product = f"pi-{profile}"
  let lockdir = resolved_root / "locks" / target
  let bootstrap = common.read_json(resolved_root / "bootstrap.lock.json")?
  let bootstrap_map = match bootstrap {
    value is Map[Any] => value
    else => { fail "bootstrap.lock.json must be an object" }
  }
  let tools = common.field_map(bootstrap_map, "tools")
  let pinned_node = pinned_tool(tools, "node")?
  let pinned_npm = pinned_tool(tools, "npm")?
  let pinned_jaq = pinned_tool(tools, "jaq")?
  if version_text(["node", "--version"], null)? != f"v{pinned_node}" {
    eprint f"builder Node must be {pinned_node}"
    return Ok(2)
  }
  if version_text(["npm", "--version"], null)? != pinned_npm {
    eprint f"builder npm must be {pinned_npm}"
    return Ok(2)
  }
  if version_text(["jaq", "--version"], null)? != f"jaq {pinned_jaq}" {
    eprint f"builder jaq must be {pinned_jaq}"
    return Ok(2)
  }
  let host = system.uname()?
  let host_key = f"{host.sysname}:{host.machine}"
  let native = if host_key == "Darwin:arm64" {
    "aarch64-apple-darwin"
  } else if host_key == "Linux:x86_64" {
    "x86_64-unknown-linux-musl"
  } else if host_key == "Linux:aarch64" {
    "aarch64-unknown-linux-musl"
  } else {
    ""
  }
  if native == "" {
    eprint "unsupported build host"
    return Ok(2)
  }
  if target != native {
    eprint f"TARGET {target} requires native host {target}"
    return Ok(2)
  }
  let manifest = match vendor_lib.load(resolved_root) {
    Ok(value) => value
    Err(failure) => {
      eprint f"pi-vendor: {failure.message}"
      return Ok(1)
    }
  }
  match vendor_lib.check_manifest(manifest, resolved_root) {
    Ok(_) => {}
    Err(failure) => {
      eprint f"pi-vendor: {failure.message}"
      return Ok(1)
    }
  }
  for directory in [
    work / "packages", work / "runtime", work / "tars", work / "raw", work / "archive-root",
  ] {
    common.remove_path(directory)?
  }
  output.parent().mkdir(parents: true)?
  work.mkdir(parents: true)?
  (work / "home").mkdir(parents: true)?
  (work / "npm-cache").mkdir(parents: true)?
  (work / "packages").mkdir(parents: true)?
  (work / "tars").mkdir(parents: true)?
  (work / "raw").mkdir(parents: true)?
  (work / "runtime").mkdir(parents: true)?
  (lockdir / "tars").mkdir(parents: true)?
  var base_env = common.current_environment()?
  let home_text = (work / "home").display()
  let tmp_text = (work / "tmp").display()
  let cache_text = (work / "npm-cache").display()
  var environment = common.environment_set(base_env, "HOME", home_text)
  environment = common.environment_set(environment, "TMPDIR", tmp_text)
  environment = common.environment_set(environment, "npm_config_cache", cache_text)
  (work / "tmp").mkdir(parents: true)?
  vendor_lib.materialize_loaded(manifest, work / "packages", resolved_root)?
  let patch_root = resolved_root / "patches"
  for patch_command in [
    {cwd: work / "packages", args: ["patch", "--silent", "--batch", "--forward", "--fuzz=0", "-p1"], input: patch_root / "drop-windows.patch"},
    {cwd: work / "packages" / "pi-muse-subscription", args: ["patch", "--silent", "-p1"], input: patch_root / "muse-offline-catalog.patch"},
    {cwd: work / "packages" / "pi-muse-subscription", args: ["patch", "--silent", "-p1"], input: patch_root / "muse-host-trust.patch"},
  ] {
    let patch_code = common.run_inherited(patch_command.args, cwd: patch_command.cwd, env_map: environment, stdin: patch_command.input)?
    if patch_code != 0 {
      return Ok(patch_code)
    }
  }
  let prepare_locks = common.environment_text(environment, "PREPARE_LOCKS", "0") == "1"
  let tsc_lock = resolved_root / "locks" / "tsc-build" / "package-lock.json"
  let tsc_manifest = resolved_root / "locks" / "tsc-build" / "package.json"
  if prepare_locks {
    let tsc_install_code = common.run_inherited(
      ["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund"],
      cwd: resolved_root / "locks" / "tsc-build", env_map: environment,
    )?
    if tsc_install_code != 0 {
      return Ok(tsc_install_code)
    }
  } else if !common.is_file(tsc_lock) or !common.is_file(tsc_manifest) {
    eprint "missing tsc build lock; run make prepare explicitly"
    return Ok(2)
  }
  (work / "tsc").mkdir(parents: true)?
  for file in ["package.json", "package-lock.json", ".npmrc"] {
    let _ = copy_file_mode(resolved_root / "locks" / "tsc-build" / file, work / "tsc" / file)?
  }
  let tsc_ci_code = common.run_inherited(
    ["npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"],
    cwd: work / "tsc", env_map: environment,
  )?
  if tsc_ci_code != 0 {
    return Ok(tsc_ci_code)
  }
  let tsc = work / "tsc" / "node_modules" / "typescript" / "lib" / "typescript.js"
  for pair in [
    {package: "pi-subagents", tar: "subagents"},
    {package: "pi-muse-subscription", tar: "muse"},
  ] {
    let packed_result = common.run_stdout(
      ["npm", "pack", "--silent", "--ignore-scripts", "--pack-destination", (work / "raw").display()],
      cwd: work / "packages" / pair.package, env_map: environment,
    )?
    if packed_result.code != 0 {
      return Ok(packed_result.code)
    }
    let packed = common.trim_newlines(packed_result.stdout)
    let packed_output = work / "tars" / f"{pair.tar}.tgz"
    pack_lib.pack(work / "raw" / packed, packed_output)?
    if prepare_locks {
      let _ = copy_file_mode(packed_output, lockdir / "tars" / f"{pair.tar}.tgz")?
    } else if !files_equal(packed_output, lockdir / "tars" / f"{pair.tar}.tgz") {
      eprint f"local package {pair.package} differs from locked build input"
      return Ok(2)
    }
  }
  let runtime_package_json = work / "runtime" / "package.json"
  runtime_package_json.write_atomic(runtime_package(version))?
  if prepare_locks {
    let _ = copy_file_mode(runtime_package_json, lockdir / "package.json")?
    let lock_file = lockdir / "package-lock.json"
    if common.exists(lock_file) or common.lstat_exists(lock_file) {
      lock_file.remove(missing_ok: true)?
    }
    let lock_prepare_code = common.run_inherited(
      ["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund", "--install-strategy=hoisted"],
      cwd: lockdir, env_map: environment,
    )?
    if lock_prepare_code != 0 {
      return Ok(lock_prepare_code)
    }
  } else if !common.is_file(lockdir / "package-lock.json") or !common.is_file(lockdir / "package.json") {
    eprint "missing production lock; run make prepare explicitly"
    return Ok(2)
  }
  if !files_equal(runtime_package_json, lockdir / "package.json") {
    eprint f"production lock manifest differs from requested runtime; run make prepare for {target}"
    return Ok(2)
  }
  for file in ["package.json", "package-lock.json", ".npmrc"] {
    let _ = copy_file_mode(lockdir / file, work / "runtime" / file)?
  }
  (work / "runtime" / "tars").mkdir(parents: true)?
  let tarballs = (lockdir / "tars").glob("*.tgz")? |> sort-by { |path| path.name() } |> collect()
  if tarballs.len() == 0 {
    let tarball_dir = lockdir / "tars"
    fail f"missing package tarballs in {tarball_dir}"
  }
  for tarball in tarballs {
    let _ = copy_file_mode(tarball, work / "runtime" / "tars" / tarball.name())?
  }
  let runtime_ci_code = common.run_inherited(
    ["npm", "ci", "--omit=dev", "--ignore-scripts", "--no-audit", "--no-fund", "--install-strategy=hoisted"],
    cwd: work / "runtime", env_map: environment,
  )?
  if runtime_ci_code != 0 {
    return Ok(runtime_ci_code)
  }
  let coding_agent = work / "runtime" / "node_modules" / "@earendil-works" / "pi-coding-agent"
  for script in [
    resolved_root / "tools" / "patch-pi-help.mjs",
    resolved_root / "tools" / "patch-codemode-admission.mjs",
  ] {
    let patch_script_code = common.run_inherited(
      ["node", script.display(), coding_agent.display()], env_map: environment,
    )?
    if patch_script_code != 0 {
      return Ok(patch_script_code)
    }
  }
  let devin_source = work / "packages" / "pi-devin-local"
  let devin_target = work / "runtime" / "node_modules" / "pi-devin-local"
  let _ = fs.copy_tree(devin_source, devin_target, parents: true, overwrite: true, follow_symlinks: false)?
  let devin_compile_code = common.run_inherited(
    ["node", (resolved_root / "tools" / "compile-devin.mjs").display(), devin_target.display(), tsc.display()],
    env_map: environment,
  )?
  if devin_compile_code != 0 {
    return Ok(devin_compile_code)
  }
  if profile == "headless-usr" {
    let headless_code = common.run_inherited(
      ["node", (resolved_root / "tools" / "headless.mjs").display(), (work / "runtime").display(), tsc.display()],
      env_map: environment,
    )?
    if headless_code != 0 {
      return Ok(headless_code)
    }
  }
  let cli = work / "runtime" / "node_modules" / "@earendil-works" / "pi-coding-agent" / "dist" / "bundle" / "cli.js"
  let cli_code = common.run_inherited(["node", cli.display(), "--version"], env_map: environment)?
  if cli_code != 0 {
    return Ok(cli_code)
  }
  let revision_result = common.run_stdout(
    ["git", "-C", resolved_root.display(), "rev-parse", "HEAD"], env_map: environment,
  )?
  if revision_result.code != 0 {
    return Ok(revision_result.code)
  }
  let revision = common.trim_newlines(revision_result.stdout)
  (work / "archive-root").mkdir(parents: true)?
  (work / "runtime" / "node_modules").rename(to: work / "archive-root" / "node_modules", overwrite: true)?
  let _ = archive_lib.build_archive(
    work / "archive-root", output, product, version, target, profile, revision,
  )?
  let provenance = resolved_root / "dist" / profile / "provenance.json"
  let source_digest = hashing.sha256_file(resolved_root / "sources" / "upstreams.json")?
  let patch_digest = hashing.sha256_file(patch_root / "muse-offline-catalog.patch")?
  let trust_patch_digest = hashing.sha256_file(patch_root / "muse-host-trust.patch")?
  let lock_digest = hashing.sha256_file(lockdir / "package-lock.json")?
  let drop_windows_patch_digest = hashing.sha256_file(patch_root / "drop-windows.patch")?
  let tools_digest = builder_tools_digest(resolved_root)?
  let node_version = version_text(["node", "--version"], environment)?
  let npm_version = version_text(["npm", "--version"], environment)?
  let jaq_version = version_text(["jaq", "--version"], environment)?
  let tsc_lock_digest = hashing.sha256_file(resolved_root / "locks" / "tsc-build" / "package-lock.json")?
  let archive_sha = hashing.sha256_file(output)?
  let archive_bytes = fs.stat(output, follow_symlinks: true)?.size
  var node: ordered_json.Node? = null
  var decoded_existing: Map[Any]? = null
  if common.is_file(provenance) {
    let text = provenance.read_text()?
    let matched = provenance_matches(text, revision, profile, version, source_digest)?
    if matched != null {
      node = ordered_json.parse(text)?
      decoded_existing = matched
    } else {
      provenance.remove(missing_ok: true)?
    }
  }
  if node == null {
    node = ordered_json.object_node([
      ordered_json.Field(key: "schema", value: ordered_json.scalar(1)?),
      ordered_json.Field(key: "product", value: ordered_json.scalar(product)?),
      ordered_json.Field(key: "version", value: ordered_json.scalar(version)?),
      ordered_json.Field(key: "targets", value: ordered_json.object_node([])),
      ordered_json.Field(key: "inputs", value: ordered_json.object_node([])),
      ordered_json.Field(key: "components", value: ordered_json.object_node([
        ordered_json.Field(key: "pi_coding_agent", value: ordered_json.scalar("verified-precompiled-registry-package")?),
        ordered_json.Field(key: "pi_subagents", value: ordered_json.scalar("source-snapshot-packed")?),
        ordered_json.Field(key: "muse_adapter", value: ordered_json.scalar("source-snapshot-packed+patch")?),
        ordered_json.Field(key: "devin_adapter", value: ordered_json.scalar("source-snapshot-compiled")?),
      ])),
    ])
  }
  var current = node ?? ordered_json.object_node([])
  current = ordered_json.set_path(current, ["builder_revision"], ordered_json.scalar(revision)?)?
  current = ordered_json.set_path(current, ["profile"], ordered_json.scalar(profile)?)?
  current = ordered_json.set_path(current, ["product"], ordered_json.scalar(product)?)?
  current = ordered_json.set_path(current, ["version"], ordered_json.scalar(version)?)?
  current = ordered_json.set_path(current, ["sources_sha256"], ordered_json.scalar(source_digest)?)?
  var components_missing = true
  if let existing = decoded_existing {
    if "components" in existing {
      let value = existing.get("components") ?? null
      components_missing = match value {
        null => true
        flag is Bool => !flag
        else => false
      }
    }
  }
  if components_missing {
    current = ordered_json.set_path(current, ["components"], ordered_json.object_node([
      ordered_json.Field(key: "pi_coding_agent", value: ordered_json.scalar("verified-precompiled-registry-package")?),
      ordered_json.Field(key: "pi_subagents", value: ordered_json.scalar("source-snapshot-packed")?),
      ordered_json.Field(key: "muse_adapter", value: ordered_json.scalar("source-snapshot-packed+patch")?),
      ordered_json.Field(key: "devin_adapter", value: ordered_json.scalar("source-snapshot-compiled")?),
    ]))?
  }
  let subagents_component = if profile == "headless-usr" { "source-snapshot-packed+compiled" } else { "source-snapshot-packed" }
  let muse_component = if profile == "headless-usr" { "source-snapshot-packed+patch+compiled" } else { "source-snapshot-packed+patch" }
  let pi_ai_component = if profile == "headless-usr" { "verified-precompiled-registry-package+bedrock-disabled" } else { "verified-precompiled-registry-package" }
  current = ordered_json.set_path(current, ["components", "pi_subagents"], ordered_json.scalar(subagents_component)?)?
  current = ordered_json.set_path(current, ["components", "muse_adapter"], ordered_json.scalar(muse_component)?)?
  current = ordered_json.set_path(current, ["components", "pi_ai"], ordered_json.scalar(pi_ai_component)?)?
  let target_node = ordered_json.object_node([
    ordered_json.Field(key: "target", value: ordered_json.scalar(target)?),
    ordered_json.Field(key: "profile", value: ordered_json.scalar(profile)?),
    ordered_json.Field(key: "archive", value: ordered_json.scalar(output.name())?),
    ordered_json.Field(key: "sha256", value: ordered_json.scalar(archive_sha)?),
    ordered_json.Field(key: "bytes", value: ordered_json.scalar(archive_bytes)?),
  ])
  current = ordered_json.set_path(current, ["targets", target], target_node)?
  let patches_node = ordered_json.object_node([
    ordered_json.Field(key: "muse_offline_catalog_sha256", value: ordered_json.scalar(patch_digest)?),
    ordered_json.Field(key: "muse_host_trust_sha256", value: ordered_json.scalar(trust_patch_digest)?),
    ordered_json.Field(key: "drop_windows_sha256", value: ordered_json.scalar(drop_windows_patch_digest)?),
  ])
  let toolchain_node = ordered_json.object_node([
    ordered_json.Field(key: "node", value: ordered_json.scalar(node_version)?),
    ordered_json.Field(key: "npm", value: ordered_json.scalar(npm_version)?),
    ordered_json.Field(key: "jaq", value: ordered_json.scalar(jaq_version)?),
  ])
  let input_node = ordered_json.object_node([
    ordered_json.Field(key: "lock_sha256", value: ordered_json.scalar(lock_digest)?),
    ordered_json.Field(key: "typescript_lock_sha256", value: ordered_json.scalar(tsc_lock_digest)?),
    ordered_json.Field(key: "builder_tools_sha256", value: ordered_json.scalar(tools_digest)?),
    ordered_json.Field(key: "patches", value: patches_node),
    ordered_json.Field(key: "toolchain", value: toolchain_node),
  ])
  current = ordered_json.set_path(current, ["inputs", target], input_node)?
  provenance.parent().mkdir(parents: true)?
  provenance.write_atomic(ordered_json.render(current)? + "\n")?
  var sums: List[Str] = []
  let artifacts = output.parent().glob("*.tar.xz")? |> sort-by { |path| path.name() } |> collect()
  for artifact in artifacts {
    if common.is_file(artifact) {
      sums += [f"{hashing.sha256_file(artifact)?}  {artifact.name()}"]
    }
  }
  (output.parent() / "SHA256SUMS").write_atomic(if sums.len() == 0 { "" } else { sums.join(separator: "\n") + "\n" })?
  Ok(0)
}
