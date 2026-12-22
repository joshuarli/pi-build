##! Build entry validation, version gates and builder tool provenance.

use build_lib
use common
use hashing
use support

proc make_versions(bin: Path, repo: Path) -> Result[Unit, Error] {
  let lock = common.read_json(repo / "bootstrap.lock.json")?.require(Map[Any])?
  let tools = common.field_map(lock, "tools")
  let node = common.field_text(tools, "node")
  let npm = common.field_text(tools, "npm")
  let jaq = common.field_text(tools, "jaq")
  let node_script = r"""#!/bin/sh
if [ "$1" = "--version" ]; then
  printf '%s\n' "${PI_TEST_NODE_VERSION:-vDEFAULT_VERSION}"
  exit 0
fi
exit 1
""".replace("DEFAULT_VERSION", with: node)
  let npm_script = r"""#!/bin/sh
if [ "$1" = "--version" ]; then
  printf '%s\n' "${PI_TEST_NPM_VERSION:-DEFAULT_VERSION}"
  exit 0
fi
exit 1
""".replace("DEFAULT_VERSION", with: npm)
  let jaq_script = r"""#!/bin/sh
if [ "$1" = "--version" ]; then
  printf '%s\n' "jaq ${PI_TEST_JAQ_VERSION:-DEFAULT_VERSION}"
  exit 0
fi
exit 1
""".replace("DEFAULT_VERSION", with: jaq)
  bin.mkdir(parents: true)?
  support.write_executable(bin / "node", node_script)?
  support.write_executable(bin / "npm", npm_script)?
  support.write_executable(bin / "jaq", jaq_script)?
  Ok(())
}

proc invoke_build(
  ctx: TestContext, repo: Path, arguments: List[Str], path_env: Str,
  node_version: Str, npm_version: Str, jaq_version: Str,
) -> Result[support.RunResult, Error] {
  env ({
    PATH: path_env,
    PI_TEST_NODE_VERSION: node_version,
    PI_TEST_NPM_VERSION: npm_version,
    PI_TEST_JAQ_VERSION: jaq_version,
  }) {
    let result = support.run_catalog(ctx, repo / "tools" / "fixtures" / "build_call.xsh", arguments, repo)?
    result
  }?
}

proc native_triple() -> Result[Str, Error] {
  let host = system.uname()?
  if host.sysname == "Darwin" and host.machine == "arm64" {
    Ok("aarch64-apple-darwin")
  } else if host.sysname == "Linux" and host.machine == "x86_64" {
    Ok("x86_64-unknown-linux-musl")
  } else if host.sysname == "Linux" and host.machine in ["aarch64", "arm64"] {
    Ok("aarch64-unknown-linux-musl")
  } else {
    fail "unsupported test host"
  }
}

test build_refuses_invalid_paths_profiles_targets_and_versions { |ctx|
  let repo = support.repo_root()?
  let root = support.scratch(ctx, "build-refusals")?
  let bin = root / "bin"
  make_versions(bin, repo)?
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{bin.display()}:{old_path}"
  let native = native_triple()?
  let pinned = common.read_json(repo / "bootstrap.lock.json")?.require(Map[Any])?
  let tools = common.field_map(pinned, "tools")
  let node = common.field_text(tools, "node")
  let npm = common.field_text(tools, "npm")
  let jaq = common.field_text(tools, "jaq")
  let escaped_work = common.resolve_loose(repo / "../escape")?
  let escaped_output = common.resolve_loose(repo / "outside" / "out.tar.xz")?
  let other_target = if native == "x86_64-unknown-linux-musl" { "aarch64-apple-darwin" } else { "x86_64-unknown-linux-musl" }
  let cases = [
    {args: [repo.display(), native, "full", "../escape", ".work/out.tar.xz", "1.10.0"], node: "", npm: "", jaq: "", code: 1, message: f"build path escapes .work: {escaped_work}\n"},
    {args: [repo.display(), native, "full", ".work/test-build", "outside/out.tar.xz", "1.10.0"], node: "", npm: "", jaq: "", code: 1, message: f"output path escapes dist/.work: {escaped_output}\n"},
    {args: [repo.display(), native, "alternate", ".work/test-build", ".work/out.tar.xz", "1.10.0"], node: "", npm: "", jaq: "", code: 2, message: "unsupported profile: alternate\n"},
    {args: [repo.display(), "bad-target", "full", ".work/test-build", ".work/out.tar.xz", "1.10.0"], node: "", npm: "", jaq: "", code: 2, message: "unsupported target: bad-target\n"},
    {args: [repo.display(), native, "full", ".work/test-build", ".work/out.tar.xz", "1.10.0"], node: "v0", npm: "", jaq: "", code: 2, message: f"builder Node must be {node}\n"},
    {args: [repo.display(), native, "full", ".work/test-build", ".work/out.tar.xz", "1.10.0"], node: "", npm: "0", jaq: "", code: 2, message: f"builder npm must be {npm}\n"},
    {args: [repo.display(), native, "full", ".work/test-build", ".work/out.tar.xz", "1.10.0"], node: "", npm: "", jaq: "0", code: 2, message: f"builder jaq must be {jaq}\n"},
    {args: [repo.display(), other_target, "full", ".work/test-build", ".work/out.tar.xz", "1.10.0"], node: "", npm: "", jaq: "", code: 2, message: f"TARGET {other_target} requires native host {other_target}\n"},
  ]
  for item in cases {
    let result = invoke_build(ctx, repo, item.args, path_env, item.node, item.npm, item.jaq)?
    assert result.code == item.code, f"{item.message}: {result.stderr}"
    assert result.stdout == "", result.stdout
    assert result.stderr == item.message, result.stderr
  }
}

test builder_tools_digest_contains_every_xsh_tool_and_bootstrap_lock { |ctx|
  let repo = support.repo_root()?
  let expected_paths = [
    "tools/headless.mjs", "tools/compile-devin.mjs", "tools/patch-codemode-admission.mjs",
    "overlays/pi-codemode/admission.mjs", "bootstrap/buildlib-tasks.lock",
  ]
  var paths = (repo / "tools").glob("*.xsh")? |> collect()
  for relative in expected_paths {
    paths += [repo / relative]
  }
  paths = paths |> sort-by { |path| path.display() } |> collect()
  let names = [path.name() for path in paths]
  for required in ["build.xsh", "build_lib.xsh", "common.xsh", "vendor_lib.xsh", "pack_lib.xsh", "buildlib-tasks.lock"] {
    assert required in names, f"digest inputs lack {required}"
  }
  var blobs: List[Bytes] = []
  for path in paths {
    blobs += [path.read_bytes()?]
  }
  let expected = hash.sha256(bytes.concat(blobs)).hex()
  assert build_lib.builder_tools_digest(repo)? == expected, "builder tools digest differs from its file set"
  var without_lock: List[Bytes] = []
  for path in paths {
    if path.name() != "buildlib-tasks.lock" {
      without_lock += [path.read_bytes()?]
    }
  }
  assert hash.sha256(bytes.concat(without_lock)).hex() != expected, "bootstrap lock is not covered"
  let scratch = support.scratch(ctx, "builder-digest")?
  let _ = fs.copy_tree(repo / "tools", scratch / "tools", parents: true, overwrite: true, follow_symlinks: true)?
  (scratch / "overlays" / "pi-codemode").mkdir(parents: true)?
  let _ = fs.copy_file(repo / "overlays" / "pi-codemode" / "admission.mjs", scratch / "overlays" / "pi-codemode" / "admission.mjs", overwrite: true)?
  (scratch / "bootstrap").mkdir(parents: true)?
  let _ = fs.copy_file(repo / "bootstrap" / "buildlib-tasks.lock", scratch / "bootstrap" / "buildlib-tasks.lock", overwrite: true)?
  let before = build_lib.builder_tools_digest(scratch)?
  let lock = scratch / "bootstrap" / "buildlib-tasks.lock"
  lock.write(lock.read_text()? + "# runtime change\n")?
  let after_lock = build_lib.builder_tools_digest(scratch)?
  assert after_lock != before, "runtime lock change hidden"
  let tool = scratch / "tools" / "common.xsh"
  tool.write(tool.read_text()? + "\n# change\n")?
  let after_tool = build_lib.builder_tools_digest(scratch)?
  assert after_tool != after_lock, "XSH tool change hidden"
}
