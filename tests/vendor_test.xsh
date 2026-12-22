##! Pi vendor snapshot audit, parsing and materialization.

use common
use support
use vendor_lib

proc executable_root(text: Str) -> Path {
  let _ = text
  Path(".")
}

proc project_manifest(names: List[Str], repositories: Map[Str]) -> Result[vendor_lib.Manifest, Error] {
  var raw_sources: Map[Any] = {}
  for name in names {
    var source: Map[Any] = {}
    source = source.set("path", f"sources/{name}")
    source = source.set("sha", support.repeated("a", 40))
    source = source.set("files", support.map_two("package.json", support.repeated("0", 40), "src/index.ts", support.repeated("1", 40)))
    source = source.set("repository", repositories.get(name) ?? "")
    raw_sources = raw_sources.set(name, source)
  }
  var raw: Map[Any] = {}
  raw = raw.set("schema", 1)
  raw = raw.set("sources", raw_sources)
  let sources = vendor_lib.parse_sources(raw)?
  Ok(vendor_lib.Manifest(raw:, sources:, order: names))
}

proc data_source(
  name: Str, path: Str, sha: Any, files: Any,
) -> Map[Any] {
  var source: Map[Any] = {}
  source = source.set("path", path)
  source = source.set("sha", sha)
  source = source.set("files", files)
  support.map_one("sources", support.map_one(name, source))
}

test command_returns_clean_output_or_raises_with_stderr { |ctx|
  let root = support.scratch(ctx, "vendor-command")?
  assert vendor_lib.command(["/bin/sh", "-c", "pwd"], cwd: root)? == root.display(), "stdout"
  let args = ["/bin/sh", "-c", "printf 'checkout failed\\n' >&2; exit 17", "extra argument"]
  match vendor_lib.command(args, cwd: root) {
    Ok(_) => test.fail("failing command accepted")
    Err(failure) => {
      let shown = args[0..3].join(separator: " ")
      assert failure.message == f"{shown} failed: checkout failed", failure.message
    }
  }
}

test plan_reports_current_and_missing_heads_without_an_update { |ctx|
  let root = support.scratch(ctx, "vendor-plan")?
  let names = ["pi-subagents", "pi-devin-local"]
  var repositories: Map[Str] = {}
  repositories = repositories.set("pi-subagents", "owner/first")
  repositories = repositories.set("pi-devin-local", "owner/second")
  let manifest = project_manifest(names, repositories)?
  let bin = root / "bin"
  let log = root / "git.log"
  let script = "#!/bin/sh\n" +
    "printf '%s\\n' \"$*\" >> \"" + log.display() + "\"\n" +
    "if [ \"$1\" = ls-remote ]; then\n" +
    "  case \"$2\" in\n" +
    "    https://github.com/owner/first.git) printf '%s\\t%s\\n' '" + support.repeated("c", 40) + "' refs/heads/main ;;\n" +
    "    *) : ;;\n" +
    "  esac\n" +
    "  exit 0\n" +
    "fi\n" +
    "exit 1\n"
  support.write_executable(bin / "git", script)?
  let old_path = env.get_or("PATH", "")?
  let path_env = f"{bin.display()}:{old_path}"
  let lines = env ({PATH: path_env}) {
    match vendor_lib.plan(manifest) {
      Ok(value) => value
      Err(failure) => { fail failure.message }
    }
  }?
  let current = support.repeated("c", 40)
  let digest_a = support.repeated("a", 40)
  let expected = [
    f"pi-subagents             {digest_a} -> {current}",
    f"pi-devin-local           {digest_a} -> (missing branch)",
    "Pi CLI/SDK remain track-only; rebuild and vendor the full executable/dependency closure before activation.",
  ]
  assert lines == expected, lines.join(separator: "\n")
  assert log.read_text()?.lines() == [
    "ls-remote https://github.com/owner/first.git refs/heads/main",
    "ls-remote https://github.com/owner/second.git refs/heads/main",
  ], log.read_text()?
}

test cli_dispatches_after_validation { |ctx|
  let repo = support.repo_root()?
  let result = support.run_tool(ctx, "vendor.xsh", ["check"], repo)?
  assert result.code == 0, result.stderr
  assert result.stderr == "", result.stderr
  let lines = result.stdout.lines()
  assert lines.len() == 3, result.stdout
  for line in lines {
    assert line.starts_with("ok: "), line
  }
}

test cli_rejects_invalid_refs_and_reports_input_errors { |ctx|
  let repo = support.repo_root()?
  let usage = "usage: tools/vendor.xsh [-h] [--ref NAME=REF] {check,plan,update}"
  let cases = [
    {args: ["update", "--ref", "pi-subagents"], message: "invalid or duplicate --ref: pi-subagents"},
    {args: ["update", "--ref", "unlisted=main"], message: "invalid or duplicate --ref: unlisted=main"},
    {args: ["update", "--ref", "pi-subagents="], message: "invalid or duplicate --ref: pi-subagents="},
    {args: ["update", "--ref", "pi-subagents=a", "--ref", "pi-subagents=b"], message: "invalid or duplicate --ref: pi-subagents=b"},
    {args: ["check", "--ref", "pi-subagents=main"], message: "--ref is only valid with update"},
    {args: ["plan", "--ref", "pi-subagents=main"], message: "--ref is only valid with update"},
  ]
  for item in cases {
    let result = support.run_tool(ctx, "vendor.xsh", item.args, repo)?
    assert result.code == 2, f"{item.message}: {result.stderr}"
    assert result.stdout == "", result.stdout
    assert result.stderr == f"{usage}\ntools/vendor.xsh: error: {item.message}\n", result.stderr
  }
  let root = support.scratch(ctx, "vendor-cli-error")?
  let source_tools = repo / "tools"
  let _ = fs.copy_tree(source_tools, root / "tools", parents: true, overwrite: true, follow_symlinks: true)?
  let result = support.run_catalog(ctx, root / "tools" / "vendor.xsh", ["check"], root)?
  assert result.code == 1, result.stderr
  assert result.stdout == "", result.stdout
  assert result.stderr.starts_with("pi-vendor: "), result.stderr
  assert "upstreams.json" in result.stderr, result.stderr
}

test cli_rejects_an_unknown_action_before_loading_sources { |ctx|
  let repo = support.repo_root()?
  let root = support.scratch(ctx, "vendor-cli-unknown")?
  let _ = fs.copy_tree(repo / "tools", root / "tools", parents: true, overwrite: true, follow_symlinks: true)?
  let usage = "usage: tools/vendor.xsh [-h] [--ref NAME=REF] {check,plan,update}"
  let result = support.run_catalog(ctx, root / "tools" / "vendor.xsh", ["unknown"], root)?
  assert result.code == 2, result.stderr
  assert result.stdout == "", result.stdout
  assert result.stderr == f"{usage}\ntools/vendor.xsh: error: invalid choice: unknown\n", result.stderr
}

test isolated_vendor_cli_accepts_help { |ctx|
  let repo = support.repo_root()?
  let result = support.run_tool(ctx, "vendor.xsh", ["--help"], repo)?
  assert result.code == 0, result.stderr
  assert result.stderr == "", result.stderr
  assert "{check,plan,update}" in result.stdout, result.stdout
  assert "--ref NAME=REF" in result.stdout, result.stdout
}

test vendor_boundaries_report_invalid_object_and_repository { |ctx|
  let _ = ctx
  match vendor_lib.object_mapping(["not a mapping"]) {
    Ok(_) => test.fail("array accepted")
    Err(failure) => assert failure.message == "expected JSON object", failure.message
  }
  let source = vendor_lib.Source(name: "sources/example", path: "sources/example", sha: support.repeated("a", 40), files: {}, raw: support.map_one("repository", 3))
  match vendor_lib.repository(source) {
    Ok(_) => test.fail("numeric repository accepted")
    Err(failure) => assert failure.message == "invalid upstream repository", failure.message
  }
}

test snapshot_diff_reports_and_bounds_each_kind { |ctx|
  let root = support.scratch(ctx, "vendor-diff")?
  let name = "pi-subagents"
  let path = f"sources/{name}"
  let revision = support.repeated("a", 40)
  let folder = root / path
  let digest = vendor_lib.git_blob_sha(bytes.from_text("verified"))?
  let missing_data = data_source(name, path, revision, {})
  match vendor_lib.check(missing_data, root) {
    Ok(_) => test.fail("missing directory accepted")
    Err(failure) => assert failure.message == f"missing source directory: {folder}", failure.message
  }
  (folder / "src").mkdir(parents: true)?
  for operation in ["missing", "extra", "changed"] {
    var names: List[Str] = []
    for index in range(9) {
      names += [f"src/{operation}-{index}.ts"]
    }
    var files: Map[Any] = {}
    if operation != "extra" {
      for relative in names {
        files = files.set(relative, digest)
      }
    }
    if operation != "missing" {
      for relative in names {
        (folder / relative).write(bytes.from_text("altered"))?
      }
    }
    let data = data_source(name, path, revision, files)
    match vendor_lib.check(data, root) {
      Ok(_) => test.fail(f"{operation} accepted")
      Err(failure) => {
        let bounded = names[0..8].join(separator: ", ")
        let expected = if operation == "missing" {
          f"{name}: missing=[{bounded}], extra=[], changed=[]"
        } else if operation == "extra" {
          f"{name}: missing=[], extra=[{bounded}], changed=[]"
        } else {
          f"{name}: missing=[], extra=[], changed=[{bounded}]"
        }
        assert failure.message == expected, failure.message
      }
    }
    for relative in names {
      (folder / relative).remove(missing_ok: true)?
    }
  }
}

test materialization_rechecks_for_symlinks_after_inventory { |ctx|
  let root = support.scratch(ctx, "vendor-symlink")?
  let name = "pi-subagents"
  let path = f"sources/{name}"
  let folder = root / path
  folder.mkdir(parents: true)?
  let data = data_source(name, path, support.repeated("a", 40), {})
  let alias = folder / "alias.ts"
  fs.symlink(Path("index.ts"), alias)?
  let destination = root / "materialized"
  match vendor_lib.materialize(data, destination, root) {
    Ok(_) => test.fail("symlink accepted")
    Err(failure) => assert failure.message == f"symlink in upstream snapshot: {alias}", failure.message
  }
  assert !common.exists(destination), "destination created"
}

test source_inventory_uses_the_snapshot_family_and_exclusions { |ctx|
  let root = support.scratch(ctx, "vendor-inventory")?
  let files = [
    "z/tool.cjs", "package.json", "src/index.ts", "agents/main.md",
    "docs/guide.txt", "broker/config.json", "assets/logo.txt",
    ".github/workflows/ci.yml", "src/main.test.ts", "dist/bundle.cjs",
    "package-lock.json", "src/logo.webp", ".gitignore",
  ]
  for name in files {
    let path = root / name
    path.parent().mkdir(parents: true)?
    path.write(bytes.from_text("fixture"))?
  }
  let shared = ["package.json", "src/index.ts", "z/tool.cjs"]
  let cases = [
    {name: "pi-subagents", expected: ["agents/main.md", "docs/guide.txt", "package.json", "src/index.ts", "z/tool.cjs"]},
    {name: "pi-muse-subscription", expected: ["package.json", "src/index.ts", "z/tool.cjs"]},
    {name: "pi-devin-local", expected: ["package.json", "src/index.ts", "z/tool.cjs"]},
  ]
  for item in cases {
    let actual = vendor_lib.source_files(root, item.name)?
    var relative: List[Str] = []
    for path in actual {
      relative += [path.relative_to(root.resolve()?).display()]
    }
    let relative_text = relative.join(separator: ", ")
    assert relative == common.sorted_strings(item.expected), f"{item.name}: {relative_text}"
  }
  let alias = root / "src" / "alias.ts"
  fs.symlink(Path("index.ts"), alias)?
  match vendor_lib.source_files(root, "pi-subagents") {
    Ok(_) => test.fail("symlink accepted")
    Err(failure) => assert failure.message == f"symlink in upstream snapshot: {alias}", failure.message
  }
}

test git_blob_hash_uses_bytes_and_git_header {
  assert vendor_lib.git_blob_sha(bytes.from_text(""))? == "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391", "empty"
  assert vendor_lib.git_blob_sha(bytes.from_text("abc\n"))? == "8baef1b4abc478178b004d62031cf7fe6db6f903", "abc"
  let raw_pair = bytes.concat([bytes.from_ints([0, 255])?, bytes.from_text("pi")])?
  assert vendor_lib.git_blob_sha(raw_pair)? == "f91b2fcc2d9c4f697e2a1329818e73602f70b47a", "bytes"
}

test load_checks_pinned_manifest_identity_and_inventory { |ctx|
  let root = support.scratch(ctx, "vendor-load")?
  let repo = support.repo_root()?
  let tracked = common.read_json(repo / "sources" / "upstreams.json")?.require(Map[Any])?
  let manifest = root / "upstreams.json"
  common.write_json_sorted(manifest, tracked)?
  let name = "pi-subagents"
  let tracked_sources = common.field_map(tracked, "sources")
  let source = common.field_map(tracked_sources, name)
  let loaded = vendor_lib.load(root, manifest)?
  assert common.json_same(loaded.raw, tracked), "raw manifest"
  assert common.sorted_strings(loaded.sources.keys()) == ["pi-devin-local", "pi-muse-subscription", "pi-subagents"], "paths"
  let item = loaded.sources.get(name)?
  assert common.json_same(item.files, common.field_map(source, "files")), "files"
  assert item.sha == common.field_text(source, "sha"), "sha"
  let mixed = source.set("repository", "ExampleOwner/ExampleRepo")
  let mixed_tracked = tracked.set("sources", tracked_sources.set(name, mixed))
  common.write_json_sorted(manifest, mixed_tracked)?
  let mixed_loaded = vendor_lib.load(root, manifest)?
  let mixed_source = mixed_loaded.sources.get(name)?
  assert common.field_text(mixed_source.raw, "repository") == "ExampleOwner/ExampleRepo", "mixed source"
  let cases = [
    {value: tracked.set("schema", 2), message: "unsupported or incomplete Pi vendor manifest"},
    {value: tracked.set("sources", {}), message: "unsupported or incomplete Pi vendor manifest"},
    {value: tracked.set("sources", tracked_sources.set(name, source.set("path", "sources/other"))), message: f"invalid identity for {name}"},
    {value: tracked.set("sources", tracked_sources.set(name, source.set("sha", "invalid"))), message: f"invalid identity for {name}"},
    {value: tracked.set("sources", tracked_sources.set(name, source.set("repository", 7))), message: f"invalid upstream repository for {name}"},
    {value: tracked.set("sources", tracked_sources.set(name, source.set("repository", "missing-owner"))), message: f"invalid upstream repository for {name}"},
    {value: tracked.set("sources", tracked_sources.set(name, source.set("files", {}))), message: f"empty source inventory for {name}"},
    {value: tracked.set("sources", tracked_sources.set(name, source.set("files", support.map_one("index.ts", "invalid")))), message: f"invalid upstream file hashes for {name}"},
  ]
  for item in cases {
    common.write_json_sorted(manifest, item.value)?
    match vendor_lib.load(root, manifest) {
      Ok(_) => test.fail(f"{item.message} accepted")
      Err(failure) => assert failure.message == item.message, failure.message
    }
  }
}

test parse_preserves_opaque_manifest_fields { |ctx|
  let _ = ctx
  var extra: Map[Any] = {}
  let nested: List[Any] = [1, null, support.map_one("flag", true)]
  extra = extra.set("nested", nested)
  var source: Map[Any] = {}
  source = source.set("path", "sources/example")
  source = source.set("sha", "revision")
  source = source.set("files", support.map_one("index.ts", "hash"))
  source = source.set("extra", extra)
  let data = support.map_one("sources", support.map_one("example", source))
  let before = json.encode(data)?
  let sources = vendor_lib.parse_sources(data)?
  let parsed = sources.get("example")?
  assert parsed.path == "sources/example", "path"
  assert parsed.sha == "revision", "sha"
  assert common.json_same(parsed.files, support.map_one("index.ts", "hash")), "files"
  assert common.json_same(parsed.raw, source), "raw"
  assert json.encode(data)? == before, "input mutated"
}

test parse_identifies_invalid_path_and_file_hash { |ctx|
  let _ = ctx
  let source = support.map_two("path", 7, "sha", "revision").set("files", support.map_one("index.ts", "hash"))
  let data = support.map_one("sources", support.map_one("example", source))
  match vendor_lib.parse_sources(data) {
    Ok(_) => test.fail("invalid path accepted")
    Err(failure) => assert failure.message == "invalid path for example", failure.message
  }
  let changed = source.set("path", "sources/example").set("files", support.map_one("index.ts", 7))
  match vendor_lib.parse_sources(support.map_one("sources", support.map_one("example", changed))) {
    Ok(_) => test.fail("invalid file hash accepted")
    Err(failure) => assert failure.message == "invalid file hash for example: index.ts", failure.message
  }
}

test materialization_rejects_non_string_revision_before_copy { |ctx|
  let root = support.scratch(ctx, "vendor-revision")?
  let source = root / "sources" / "pi-subagents"
  source.mkdir(parents: true)?
  let content = bytes.from_text("approved\n")
  (source / "index.ts").write(content)?
  let files = support.map_one("index.ts", vendor_lib.git_blob_sha(content)?)
  let data = data_source("pi-subagents", "sources/pi-subagents", 7, files)
  let output = root / "build" / "packages"
  match vendor_lib.materialize(data, output, root) {
    Ok(_) => test.fail("non-string revision accepted")
    Err(failure) => assert failure.message == "invalid sha for pi-subagents", failure.message
  }
  assert !common.exists(output), "output created"
}

test materialization_rejects_changed_snapshot_and_copies_only_manifest_files { |ctx|
  let root = support.scratch(ctx, "vendor-materialize")?
  let source = root / "sources" / "pi-subagents"
  source.mkdir(parents: true)?
  let content = bytes.from_text("export const approved = true;\n")
  let relative = "src/deep/index.ts"
  let sibling = "src/deep/sibling.ts"
  (source / relative).parent().mkdir(parents: true)?
  (source / relative).write(content)?
  (source / sibling).write(bytes.from_text("export {};\n"))?
  (source / ".npmignore").write("unlisted packaging rules\n")?
  var files: Map[Any] = {}
  files = files.set(relative, vendor_lib.git_blob_sha(content)?)
  files = files.set(sibling, vendor_lib.git_blob_sha(bytes.from_text("export {};\n"))?)
  let data = data_source("pi-subagents", "sources/pi-subagents", support.repeated("0", 40), files)
  let output = root / "build" / "packages"
  vendor_lib.materialize(data, output, root)?
  assert (output / "pi-subagents" / relative).read_bytes()? == content, "copied content"
  assert (output / "pi-subagents" / sibling).read_bytes()? == bytes.from_text("export {};\n"), "sibling"
  assert !common.exists(output / "pi-subagents" / ".npmignore"), "unlisted file copied"
  (source / relative).write("changed after import\n")?
  match vendor_lib.check(data, root) {
    Ok(_) => test.fail("changed snapshot accepted")
    Err(failure) => assert failure.message == "pi-subagents: missing=[], extra=[], changed=[src/deep/index.ts]", failure.message
  }
}
