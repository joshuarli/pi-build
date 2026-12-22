##! Locked toolchain installation, extraction and refusals.

use common
use hashing
use support

type ToolchainFixture = {
  root: Path,
  target: Str,
  node_sha: Str,
  npm_sha: Str,
  jaq_sha: Str,
  musl_sha: Str,
  jaq_bytes: Bytes,
}

proc source_entry(name: Str, version: Str, url: Str, sha: Str, tool: Str) -> Map[Any] {
  var entry: Map[Any] = {}
  entry = entry.set("name", name)
  entry = entry.set("version", version)
  entry = entry.set("url", url)
  entry = entry.set("sha256", sha)
  entry = entry.set("role", "toolchain")
  entry = entry.set("tool", tool)
  entry = entry.set("target", "x86_64-unknown-linux-musl")
  entry = entry.set("license", "MIT")
  entry = entry.set("purpose", "toolchain fixture")
  entry
}

proc write_bootstrap(root: Path, targets: Map[Any], musl: Map[Any]) -> Result[Unit, Error] {
  var bootstrap: Map[Any] = {}
  bootstrap = bootstrap.set("schema_version", 1)
  bootstrap = bootstrap.set("tools", {})
  bootstrap = bootstrap.set("targets", targets)
  bootstrap = bootstrap.set("musl_check", musl)
  common.write_json_sorted(root / "bootstrap.lock.json", bootstrap)
}

proc prepare(ctx: TestContext, label: Str) -> Result[ToolchainFixture, Error] {
  let root = support.scratch(ctx, label)?
  let repo = support.repo_root()?
  let _ = fs.copy_tree(repo / "tools", root / "tools", parents: true, overwrite: true, follow_symlinks: true)?
  let target = "x86_64-unknown-linux-musl"
  let dest = root / ".work" / "toolchain" / target
  let download = dest / "download"
  download.mkdir(parents: true)?
  let node_tar = download / "node.tar.gz"
  support.write_tar_fixture(ctx, node_tar, [
    support.dir_entry("node-fixture"),
    {...support.file_entry("node-fixture/bin/node", bytes.from_text("node-fixture")), mode: 0o755},
    support.link_entry("node-fixture/bin/npm", "../lib/node_modules/npm/bin/npm-cli.js"),
    support.file_entry("node-fixture/lib/node_modules/npm/bin/npm-cli.js", bytes.from_text("node-package-npm")),
  ], .Gzip)?
  let npm_tar = download / "npm.tgz"
  support.write_tar_fixture(ctx, npm_tar, [
    support.dir_entry("package"),
    support.file_entry("package/bin/npm-cli.js", bytes.from_text("npm-cli-v2")),
    support.file_entry("package/package.json", bytes.from_text("{\"name\":\"npm\"}\n")),
  ], .Gzip)?
  let node_sha = hashing.sha256_file(node_tar)?
  let npm_sha = hashing.sha256_file(npm_tar)?
  let jaq_bytes = bytes.from_text("jaq-binary")
  let jaq_file = download / "jaq.bin"
  jaq_file.write(jaq_bytes)?
  let jaq_sha = hashing.sha256_file(jaq_file)?
  let musl_dest = root / ".work" / "toolchain" / f"{target}-check"
  let musl_download = musl_dest / "download"
  musl_download.mkdir(parents: true)?
  let musl_tar = musl_download / "node-musl.tar.gz"
  support.write_tar_fixture(ctx, musl_tar, [
    support.dir_entry("node-musl-fixture"),
    {...support.file_entry("node-musl-fixture/bin/node", bytes.from_text("musl-node")), mode: 0o755},
  ], .Gzip)?
  let musl_sha = hashing.sha256_file(musl_tar)?
  var inputs: List[Any] = [
    source_entry("node-fixture", "1", "https://example.invalid/node.tar.gz", node_sha, "node"),
    source_entry("npm-fixture", "1", "https://example.invalid/npm.tgz", npm_sha, "npm"),
    source_entry("jaq-fixture", "1", "https://example.invalid/jaq.bin", jaq_sha, "jaq"),
    source_entry("node-musl-fixture", "1", "https://example.invalid/node-musl.tar.gz", musl_sha, "node"),
  ]
  var sources: Map[Any] = {}
  sources = sources.set("schema_version", 1)
  sources = sources.set("inputs", inputs)
  common.write_json_sorted(root / "sources.lock.json", sources)?
  var pins: List[Str] = ["node-fixture", "npm-fixture", "jaq-fixture"]
  var targets_map: Map[Any] = {}
  targets_map = targets_map.set(target, pins)
  var musl_map: Map[Any] = {}
  musl_map = musl_map.set(target, "node-musl-fixture")
  write_bootstrap(root, targets_map, musl_map)?
  Ok(ToolchainFixture(root:, target:, node_sha:, npm_sha:, jaq_sha:, musl_sha:, jaq_bytes:))
}

test toolchain_installs_inputs_and_symlinks { |ctx|
  let fixture = prepare(ctx, "toolchain-install")?
  let result = support.run_catalog(
    ctx, fixture.root / "tools" / "toolchain.xsh", [fixture.target], fixture.root,
  )?
  let dest = fixture.root / ".work" / "toolchain" / fixture.target
  assert result.code == 0, result.stderr
  assert result.stderr == "", result.stderr
  let bin_dir = dest / "bin"
  assert result.stdout == f"{bin_dir}\n", result.stdout
  let node = dest / "node" / "bin" / "node"
  assert node.read_text()? == "node-fixture", "node content"
  assert fs.stat(node)?.mode.bit_and(0o111) != 0, "node mode"
  let npm = dest / "node" / "lib" / "node_modules" / "npm" / "bin" / "npm-cli.js"
  assert npm.read_text()? == "npm-cli-v2", "npm content"
  let jaq = dest / "jaq" / "jaq"
  assert jaq.read_bytes()? == fixture.jaq_bytes, "jaq content"
  assert fs.stat(jaq)?.mode.bit_and(0o111) != 0, "jaq mode"
  assert common.is_symlink(dest / "bin" / "node"), "node link"
  assert (dest / "bin" / "node").readlink()?.display() == node.display(), "node link target"
  assert (dest / "bin" / "npm").readlink()?.display() == (dest / "node" / "bin" / "npm").display(), "npm link target"
  assert (dest / "bin" / "jaq").readlink()?.display() == jaq.display(), "jaq link target"
  assert (dest / "node.sha256").read_text()? == fixture.node_sha + "\n", "node stamp"
  assert (dest / "npm.sha256").read_text()? == fixture.npm_sha + "\n", "npm stamp"
  assert (dest / "jaq.sha256").read_text()? == fixture.jaq_sha + "\n", "jaq stamp"
  assert !common.exists(dest / "python.sha256"), "python stamp"
}

test toolchain_musl_mode_installs_check_node { |ctx|
  let fixture = prepare(ctx, "toolchain-musl")?
  let result = support.run_catalog(
    ctx, fixture.root / "tools" / "toolchain.xsh", [fixture.target, "musl"], fixture.root,
  )?
  let dest = fixture.root / ".work" / "toolchain" / f"{fixture.target}-check"
  assert result.code == 0, result.stderr
  assert result.stderr == "", result.stderr
  let node_bin = dest / "node" / "bin"
  assert result.stdout == f"{node_bin}\n", result.stdout
  let node = dest / "node" / "bin" / "node"
  assert node.read_text()? == "musl-node", "musl node content"
  assert (dest / "node.sha256").read_text()? == fixture.musl_sha + "\n", "musl stamp"
  assert !common.exists(dest / "bin" / "node"), "musl mode created bin links"
}

test toolchain_refuses_missing_pins_and_unsupported_inputs { |ctx|
  let fixture = prepare(ctx, "toolchain-refusals")?
  var empty_map: Map[Any] = {}
  var valid_targets: Map[Any] = {}
  valid_targets = valid_targets.set(fixture.target, ["node-fixture", "npm-fixture", "jaq-fixture"])
  var valid_musl: Map[Any] = {}
  valid_musl = valid_musl.set(fixture.target, "node-musl-fixture")
  write_bootstrap(fixture.root, empty_map, empty_map)?
  let no_pins = support.run_catalog(ctx, fixture.root / "tools" / "toolchain.xsh", [fixture.target], fixture.root)?
  assert no_pins.code == 2, no_pins.stderr
  assert no_pins.stdout == "", no_pins.stdout
  assert no_pins.stderr == f"no toolchain pins for {fixture.target} in bootstrap.lock.json\n", no_pins.stderr
  write_bootstrap(fixture.root, valid_targets, empty_map)?
  let no_musl = support.run_catalog(ctx, fixture.root / "tools" / "toolchain.xsh", [fixture.target, "musl"], fixture.root)?
  assert no_musl.code == 2, no_musl.stderr
  assert no_musl.stderr == f"no musl check input for {fixture.target} in bootstrap.lock.json\n", no_musl.stderr
  var missing_targets: Map[Any] = {}
  missing_targets = missing_targets.set(fixture.target, ["missing-input"])
  write_bootstrap(fixture.root, missing_targets, empty_map)?
  let missing = support.run_catalog(ctx, fixture.root / "tools" / "toolchain.xsh", [fixture.target], fixture.root)?
  assert missing.code == 2, missing.stderr
  assert missing.stderr == "missing toolchain input missing-input in sources.lock.json\n", missing.stderr
  let wheel_bytes = bytes.from_text("wheel-bytes")
  let wheel_file = fixture.root / ".work" / "toolchain" / fixture.target / "download" / "wheel.bin"
  wheel_file.write(wheel_bytes)?
  let sources = common.read_json(fixture.root / "sources.lock.json")?.require(Map[Any])?
  var inputs = common.field_list(sources, "inputs")
  inputs += [source_entry("wheel-fixture", "1", "https://example.invalid/wheel.bin", hashing.sha256_file(wheel_file)?, "library")]
  common.write_json_sorted(fixture.root / "sources.lock.json", sources.set("inputs", inputs))?
  var wheel_targets: Map[Any] = {}
  wheel_targets = wheel_targets.set(fixture.target, ["wheel-fixture"])
  write_bootstrap(fixture.root, wheel_targets, empty_map)?
  let unsupported = support.run_catalog(ctx, fixture.root / "tools" / "toolchain.xsh", [fixture.target], fixture.root)?
  assert unsupported.code == 2, unsupported.stderr
  assert unsupported.stderr == "unsupported toolchain input wheel-fixture in sources.lock.json\n", unsupported.stderr
}
