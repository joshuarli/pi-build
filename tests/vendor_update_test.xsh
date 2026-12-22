##! Vendor snapshot refresh transactions and rollback behavior.

use common
use hashing
use support
use vendor_lib

const PACKAGE_INITIAL = "{\"version\":\"1.0.0\"}\n"
const PACKAGE_UPDATED = "{\"version\":\"2.0.0\"}\n"

const GIT_SHIM = r"""#!/bin/sh
set -eu
if [ -n "${PI_GIT_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$PI_GIT_LOG"
fi
cmd=$1
if [ "$cmd" = status ]; then
  if [ -n "${PI_VENDOR_DIRTY:-}" ]; then
    printf '%s\n' "$PI_VENDOR_DIRTY"
  fi
  exit 0
fi
if [ "$cmd" = clone ]; then
  ref=$6
  remote=$7
  checkout=$8
  name=${remote##*/}
  name=${name%.git}
  if [ -n "${PI_VENDOR_FAIL_CLONE:-}" ] && [ "$name" = "$PI_VENDOR_FAIL_CLONE" ]; then
    printf '%s\n' "${PI_VENDOR_CLONE_ERROR:-fixture clone failed}" >&2
    exit 1
  fi
  mkdir -p "$checkout"
  if [ -n "${PI_VENDOR_EMPTY_SOURCE:-}" ] && [ "$name" = "$PI_VENDOR_EMPTY_SOURCE" ]; then
    exit 0
  fi
  cp -a "$PI_VENDOR_TEMPLATES/$name/." "$checkout/"
  exit 0
fi
if [ "$cmd" = rev-parse ]; then
  if [ -n "${PI_VENDOR_BAD_REV:-}" ]; then
    echo unresolved
    exit 0
  fi
  case "${PWD##*/}" in
    pi-subagents-*) printf '%s\n' 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' ;;
    pi-muse-subscription-*) printf '%s\n' 'cccccccccccccccccccccccccccccccccccccccc' ;;
    pi-devin-local-*) printf '%s\n' 'dddddddddddddddddddddddddddddddddddddddd' ;;
    *) exit 1 ;;
  esac
  exit 0
fi
exit 1
"""

type UpdateFixture = {
  root: Path,
  manifest: vendor_lib.Manifest,
  manifest_path: Path,
  raw: Map[Any],
  templates: Path,
  bin: Path,
  log: Path,
  initial: List[Str],
  initial_manifest: Str,
  names: List[Str],
}

type HookCase = {hook: vendor_lib.UpdateHook, message: Str}

proc snapshot(root: Path) -> Result[List[Str], Error] {
  let sources = root / "sources"
  let base = sources.resolve()?
  var lines: List[Str] = []
  for entry in fs.walk(sources, gitignore: false, hidden: true)? |> collect() {
    if entry.kind != "file" {
      continue
    }
    let relative = entry.path.relative_to(base).display()
    lines += [relative + ":" + hashing.sha256_file(entry.path)?]
  }
  Ok(lines |> sort |> collect())
}

proc write_templates(root: Path, names: List[Str]) -> Result[Path, Error] {
  let templates = root / "templates"
  for name in names {
    let directory = templates / name
    directory.mkdir(parents: true)?
    (directory / "package.json").write(PACKAGE_UPDATED)?
    (directory / "src" / "nested").mkdir(parents: true)?
    (directory / "src" / "nested" / "index.ts").write(name)?
    (directory / "docs").mkdir(parents: true)?
    (directory / "docs" / "guide.txt").write("subagents guide")?
    (directory / ".gitignore").write("ignored\n")?
  }
  Ok(templates)
}

proc prepare(ctx: TestContext, label: Str, names: List[Str]) -> Result[UpdateFixture, Error] {
  let root = support.scratch(ctx, label)?
  let sources_root = root / "sources"
  var raw_sources: Map[Any] = {}
  let package = bytes.from_text(PACKAGE_INITIAL)
  let package_hash = vendor_lib.git_blob_sha(package)?
  for name in names {
    let directory = sources_root / name
    directory.mkdir(parents: true)?
    (directory / "package.json").write(package)?
    var source: Map[Any] = {}
    source = source.set("path", f"sources/{name}")
    source = source.set("repository", f"example/{name}")
    source = source.set("sha", support.repeated("a", 40))
    source = source.set("ref", "main")
    source = source.set("version", "1.0.0")
    source = source.set("files", support.map_one("package.json", package_hash))
    raw_sources = raw_sources.set(name, source)
  }
  let opaque_values: List[Any] = [2]
  var raw: Map[Any] = {}
  raw = raw.set("schema", 1)
  raw = raw.set("opaque", support.map_one("kept", opaque_values))
  raw = raw.set("sources", raw_sources)
  let manifest_path = sources_root / "upstreams.json"
  common.write_json_sorted(manifest_path, raw)?
  let initial_manifest = manifest_path.read_text()?
  let parsed = vendor_lib.parse_sources(raw)?
  let manifest = vendor_lib.Manifest(raw:, sources: parsed, order: names)
  let templates = write_templates(root, names)?
  let bin = root / "bin"
  support.write_executable(bin / "git", GIT_SHIM)?
  let log = root / "git.log"
  let initial = snapshot(root)?
  Ok(UpdateFixture(
    root:, manifest:, manifest_path:, raw:, templates:, bin:, log:, initial:,
    initial_manifest:, names:,
  ))
}

proc update_env(
  fixture: UpdateFixture, refs: Map[Str], hook: vendor_lib.UpdateHook? = null,
) -> Result[Str, Error] {
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{fixture.bin.display()}:{old_path}"
  env ({
    PATH: path_env,
    PI_VENDOR_TEMPLATES: fixture.templates.display(),
    PI_GIT_LOG: fixture.log.display(),
  }) {
    match vendor_lib.update(fixture.manifest, refs, fixture.root, fixture.manifest_path, hook) {
      Ok(message) => message
      Err(failure) => { fail failure.message }
    }
  }
}

proc hook_ok(stage: Str, path: Str) -> Result[Unit, Error] {
  let _ = stage
  let _ = path
  Ok(())
}

proc hook_fail_muse_backup(stage: Str, path: Str) -> Result[Unit, Error] {
  if stage == "backup" and path.ends_with("pi-muse-subscription") {
    fail "fixture replace failed: pi-muse-subscription-new"
  }
  Ok(())
}

proc hook_fail_commit(stage: Str, path: Str) -> Result[Unit, Error] {
  let _ = path
  if stage == "commit" {
    fail "fixture replace failed: upstreams.json.tmp"
  }
  Ok(())
}

proc hook_corrupt_muse_install(stage: Str, path: Str) -> Result[Unit, Error] {
  if stage == "install" and path.ends_with("pi-muse-subscription") {
    (Path(path) / "src" / "nested" / "index.ts").write("invalid installed bytes")?
  }
  Ok(())
}

proc hook_fail_verify(stage: Str, path: Str) -> Result[Unit, Error] {
  let _ = path
  if stage == "verify" {
    fail "fixture verification interrupted"
  }
  Ok(())
}

proc hook_fail_first_backup(stage: Str, path: Str) -> Result[Unit, Error] {
  if stage == "backup" and path.ends_with("pi-subagents") {
    fail "fixture backup interrupted"
  }
  Ok(())
}

proc hook_fail_after_commit(stage: Str, path: Str) -> Result[Unit, Error] {
  let _ = path
  if stage == "after-commit" {
    fail "fixture manifest commit interrupted"
  }
  Ok(())
}

proc hook_fail_rollback(stage: Str, path: Str) -> Result[Unit, Error] {
  if stage == "verify" {
    fail "fixture installed verification failed"
  }
  if stage == "rollback" and path.ends_with("pi-muse-subscription") {
    fail "fixture cannot restore the original Muse snapshot"
  }
  Ok(())
}

proc refs_one(name: Str, ref: Str) -> Map[Str] {
  var refs: Map[Str] = {}
  refs = refs.set(name, ref)
  refs
}

test update_replaces_all_inventories_and_preserves_unowned_metadata { |ctx|
  let names = ["pi-subagents", "pi-muse-subscription"]
  let fixture = prepare(ctx, "vendor-update-success", names)?
  let refs = refs_one("pi-subagents", "Reviewed")
  let message = update_env(fixture, refs, hook_ok)?
  assert message == "Source snapshots refreshed. NOT a runtime/SDK update; run /pi-update gates before integration.", message
  assert common.json_same(fixture.manifest.raw, fixture.raw), "manifest object mutated"
  let published = common.read_json(fixture.manifest_path)?.require(Map[Any])?
  assert common.json_same(common.field(published, "opaque"), common.field(fixture.raw, "opaque")), "opaque metadata"
  assert fixture.manifest_path.read_text()? == json.encode(published, pretty: true, ensure_ascii: true)? + "\n", "manifest bytes"
  let updated_sources = common.field_map(published, "sources")
  let expected_sha = ["pi-subagents", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "pi-muse-subscription", "cccccccccccccccccccccccccccccccccccccccc"]
  assert common.field_text(common.field_map(updated_sources, "pi-subagents"), "sha") == expected_sha[1], "subagents sha"
  assert common.field_text(common.field_map(updated_sources, "pi-subagents"), "ref") == "Reviewed", "subagents ref"
  assert common.field_text(common.field_map(updated_sources, "pi-muse-subscription"), "sha") == expected_sha[3], "muse sha"
  assert common.field_text(common.field_map(updated_sources, "pi-muse-subscription"), "ref") == "main", "muse ref"
  for name in names {
    let source = common.field_map(updated_sources, name)
    assert common.field_text(source, "version") == "2.0.0", f"{name} version"
    let files = common.field_map(source, "files")
    var expected: Map[Any] = {}
    expected = expected.set("package.json", vendor_lib.git_blob_sha(bytes.from_text(PACKAGE_UPDATED))?)
    expected = expected.set("src/nested/index.ts", vendor_lib.git_blob_sha(bytes.from_text(name))?)
    if name == "pi-subagents" {
      expected = expected.set("docs/guide.txt", vendor_lib.git_blob_sha(bytes.from_text("subagents guide"))?)
    }
    assert common.json_same(files, expected), f"{name} files"
    assert !common.exists(fixture.root / common.field_text(source, "path") / ".gitignore"), f"{name} .gitignore"
  }
  var children: List[Str] = []
  for child in fs.children(fixture.root / "sources")? |> collect() {
    children += [child.name]
  }
  assert common.sorted_strings(children) == ["pi-muse-subscription", "pi-subagents", "upstreams.json"], children.join(separator: ",")
  let log = fixture.log.read_text()?.lines()
  assert log[0] == "status --porcelain -- sources", log[0]
  assert "--branch Reviewed" in log[1], log[1]
  assert "pi-subagents" in log[1], log[1]
  assert "--branch main" in log[3], log[3]
  assert "pi-muse-subscription" in log[3], log[3]
}

test update_refuses_uncommitted_sources_before_any_clone { |ctx|
  let fixture = prepare(ctx, "vendor-update-dirty", ["pi-subagents", "pi-muse-subscription"])?
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{fixture.bin.display()}:{old_path}"
  let outcome = env ({
    PATH: path_env,
    PI_VENDOR_TEMPLATES: fixture.templates.display(),
    PI_GIT_LOG: fixture.log.display(),
    PI_VENDOR_DIRTY: " M sources/pi-subagents/package.json",
  }) {
    match vendor_lib.update(fixture.manifest, {}, fixture.root, fixture.manifest_path, null) {
      Ok(_) => "unexpected success"
      Err(failure) => failure.message
    }
  }?
  assert outcome == "sources has uncommitted changes; refusing to overwrite them", outcome
  assert snapshot(fixture.root)? == fixture.initial, "snapshots changed"
  assert fixture.log.read_text()?.lines() == ["status --porcelain -- sources"], fixture.log.read_text()?
}

test update_preserves_every_snapshot_if_the_second_checkout_fails { |ctx|
  let fixture = prepare(ctx, "vendor-update-clone", ["pi-subagents", "pi-muse-subscription"])?
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{fixture.bin.display()}:{old_path}"
  let outcome = env ({
    PATH: path_env,
    PI_VENDOR_TEMPLATES: fixture.templates.display(),
    PI_GIT_LOG: fixture.log.display(),
    PI_VENDOR_FAIL_CLONE: "pi-muse-subscription",
    PI_VENDOR_CLONE_ERROR: "fixture clone failed",
  }) {
    match vendor_lib.update(fixture.manifest, {}, fixture.root, fixture.manifest_path, null) {
      Ok(_) => "unexpected success"
      Err(failure) => failure.message
    }
  }?
  assert outcome == "git clone --quiet failed: fixture clone failed", outcome
  assert snapshot(fixture.root)? == fixture.initial, "snapshots changed"
}

test update_restores_snapshots_if_a_rename_or_manifest_commit_fails { |ctx|
  let fixture = prepare(ctx, "vendor-update-failures", ["pi-subagents", "pi-muse-subscription"])?
  let cases: List[HookCase] = [
    {hook: hook_fail_muse_backup, message: "fixture replace failed: pi-muse-subscription-new"},
    {hook: hook_fail_commit, message: "fixture replace failed: upstreams.json.tmp"},
  ]
  for item in cases {
    match update_env(fixture, {}, item.hook) {
      Ok(_) => test.fail(f"{item.message} accepted")
      Err(failure) => assert failure.message == item.message, failure.message
    }
    assert snapshot(fixture.root)? == fixture.initial, "snapshot not restored"
  }
}

test update_rolls_back_when_the_installed_bytes_fail_verification { |ctx|
  let fixture = prepare(ctx, "vendor-update-verify", ["pi-subagents", "pi-muse-subscription"])?
  match update_env(fixture, {}, hook_corrupt_muse_install) {
    Ok(_) => test.fail("changed installed bytes accepted")
    Err(failure) => assert failure.message == "pi-muse-subscription: missing=[], extra=[], changed=[src/nested/index.ts]", failure.message
  }
  assert snapshot(fixture.root)? == fixture.initial, "snapshot not restored"
}

test update_rolls_back_if_verification_is_interrupted { |ctx|
  let fixture = prepare(ctx, "vendor-update-verify-interrupt", ["pi-subagents", "pi-muse-subscription"])?
  match update_env(fixture, {}, hook_fail_verify) {
    Ok(_) => test.fail("interrupted verification accepted")
    Err(failure) => assert failure.message == "fixture verification interrupted", failure.message
  }
  assert snapshot(fixture.root)? == fixture.initial, "snapshot not restored"
}

test update_rolls_back_if_the_first_backup_move_is_interrupted { |ctx|
  let fixture = prepare(ctx, "vendor-update-backup-interrupt", ["pi-subagents", "pi-muse-subscription"])?
  match update_env(fixture, {}, hook_fail_first_backup) {
    Ok(_) => test.fail("interrupted backup accepted")
    Err(failure) => assert failure.message == "fixture backup interrupted", failure.message
  }
  assert snapshot(fixture.root)? == fixture.initial, "snapshot not restored"
}

test update_preserves_the_new_snapshot_if_the_manifest_commit_is_interrupted { |ctx|
  let fixture = prepare(ctx, "vendor-update-after-commit", ["pi-subagents", "pi-muse-subscription"])?
  match update_env(fixture, {}, hook_fail_after_commit) {
    Ok(_) => test.fail("interrupted commit accepted")
    Err(failure) => assert failure.message == "fixture manifest commit interrupted", failure.message
  }
  let published = common.read_json(fixture.manifest_path)?.require(Map[Any])?
  let subagents = common.field_map(common.field_map(published, "sources"), "pi-subagents")
  assert common.field_text(subagents, "sha") == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "new manifest not kept"
  let checked = snapshot(fixture.root)?
  assert checked != fixture.initial, "new snapshot not preserved"
  for line in checked {
    assert !(".pi-backup-" in line), f"backup left behind: {line}"
  }
  vendor_lib.check(published, fixture.root)?
}

test update_preserves_original_backups_if_rollback_itself_fails { |ctx|
  let fixture = prepare(ctx, "vendor-update-rollback-fails", ["pi-subagents", "pi-muse-subscription"])?
  match update_env(fixture, {}, hook_fail_rollback) {
    Ok(_) => test.fail("failed rollback reported success")
    Err(failure) => assert failure.message == "fixture cannot restore the original Muse snapshot", failure.message
  }
  assert fixture.manifest_path.read_text()? == fixture.initial_manifest, "manifest changed"
  var backups: List[Path] = []
  for child in fs.children(fixture.root / "sources")? |> collect() {
    if child.name.starts_with(".pi-backup-") {
      backups += [child.path]
    }
  }
  assert backups.len() == 1, "backup directory missing"
  for name in fixture.names {
    let path = backups[0] / f"{name}-previous" / "package.json"
    assert common.is_file(path), f"missing backup for {name}"
    assert path.read_text()? == PACKAGE_INITIAL, f"backup content for {name}"
  }
}

test update_validates_ref_before_starting_a_checkout { |ctx|
  let fixture = prepare(ctx, "vendor-update-ref", ["pi-subagents", "pi-muse-subscription"])?
  for ref in ["with spaces", "-leading", "two..dots"] {
    match update_env(fixture, refs_one("pi-subagents", ref), hook_ok) {
      Ok(_) => test.fail(f"{ref} accepted")
      Err(failure) => assert failure.message == f"unsafe ref: {ref}", failure.message
    }
    assert snapshot(fixture.root)? == fixture.initial, f"{ref} changed snapshots"
  }
  let log = fixture.log.read_text()?.lines()
  assert log == ["status --porcelain -- sources", "status --porcelain -- sources", "status --porcelain -- sources"], log.join(separator: ",")
}

test update_requires_a_resolved_revision_and_nonempty_source { |ctx|
  let fixture = prepare(ctx, "vendor-update-revision", ["pi-subagents", "pi-muse-subscription"])?
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{fixture.bin.display()}:{old_path}"
  let bad_rev = env ({
    PATH: path_env,
    PI_VENDOR_TEMPLATES: fixture.templates.display(),
    PI_GIT_LOG: fixture.log.display(),
    PI_VENDOR_BAD_REV: "1",
  }) {
    match vendor_lib.update(fixture.manifest, {}, fixture.root, fixture.manifest_path, null) {
      Ok(_) => "unexpected success"
      Err(failure) => failure.message
    }
  }?
  assert bad_rev == "invalid upstream revision for pi-subagents", bad_rev
  assert snapshot(fixture.root)? == fixture.initial, "revision failure changed snapshots"
  let empty = env ({
    PATH: path_env,
    PI_VENDOR_TEMPLATES: fixture.templates.display(),
    PI_GIT_LOG: fixture.log.display(),
    PI_VENDOR_EMPTY_SOURCE: "pi-subagents",
  }) {
    match vendor_lib.update(fixture.manifest, {}, fixture.root, fixture.manifest_path, null) {
      Ok(_) => "unexpected success"
      Err(failure) => failure.message
    }
  }?
  assert empty == "no source files for pi-subagents", empty
  assert snapshot(fixture.root)? == fixture.initial, "empty source changed snapshots"
}

test cli_update_dispatches_after_validation { |ctx|
  let names = ["pi-subagents", "pi-muse-subscription", "pi-devin-local"]
  let fixture = prepare(ctx, "vendor-update-cli", names)?
  let repo = support.repo_root()?
  let _ = fs.copy_tree(repo / "tools", fixture.root / "tools", parents: true, overwrite: true, follow_symlinks: true)?
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{fixture.bin.display()}:{old_path}"
  let result = env ({
    PATH: path_env,
    PI_VENDOR_TEMPLATES: fixture.templates.display(),
    PI_GIT_LOG: fixture.log.display(),
  }) {
    match support.run_catalog(
      ctx, fixture.root / "tools" / "vendor.xsh",
      ["update", "--ref", "pi-subagents=Reviewed"], fixture.root,
    ) {
      Ok(value) => value
      Err(failure) => { fail failure.message }
    }
  }?
  assert result.code == 0, result.stderr
  assert result.stderr == "", result.stderr
  let lines = result.stdout.lines()
  assert lines[lines.len() - 1] == "Source snapshots refreshed. NOT a runtime/SDK update; run /pi-update gates before integration.", result.stdout
  let published = common.read_json(fixture.manifest_path)?.require(Map[Any])?
  let subagents = common.field_map(common.field_map(published, "sources"), "pi-subagents")
  assert common.field_text(subagents, "sha") == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "cli update manifest"
  assert common.field_text(subagents, "ref") == "Reviewed", "cli update ref"
}
