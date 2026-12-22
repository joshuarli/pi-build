##! Deterministic Pi archives, manifests and member validation.

use archive
use archive_lib
use common
use hashing
use support

test headless_filters_types_and_maps_but_preserves_documentation { |ctx|
  let root = support.scratch(ctx, "archive-filter")?
  let package = root / "input" / "node_modules" / "@scope" / "example"
  package.mkdir(parents: true)?
  let files = [
    {name: "index.js", content: "export default 1\n"},
    {name: "README.md", content: "read me"},
    {name: "LICENSE", content: "license"},
    {name: "docs/guide.md", content: "guide"},
    {name: "examples/extension.ts", content: "export default 1"},
    {name: "index.js.map", content: "map"},
    {name: "index.d.ts", content: "types"},
    {name: "index.d.mts", content: "types"},
    {name: "index.d.cts", content: "types"},
  ]
  for item in files {
    let path = package / item.name
    path.parent().mkdir(parents: true)?
    path.write(item.content)?
  }
  fs.symlink(Path("index.js"), package / "alias.js")?
  for profile in ["full", "headless-usr"] {
    let output = root / f"{profile}.tar.xz"
    let manifest = archive_lib.build_archive(
      root / "input", output, f"pi-{profile}", "1.5.0", "aarch64-apple-darwin", profile,
      support.repeated("a", 40),
    )?
    assert common.field_text(manifest, "profile") == profile, profile
    let children = fs.children(root)? |> collect()
    for child in children {
      assert !child.name.starts_with("headless-usr-"), f"leftover staging: {child.name}"
    }
    let extracted = root / f"{profile}-out"
    archive_lib.unpack(output, extracted)?
    let extracted_package = extracted / "node_modules" / "@scope" / "example"
    let expected = [item for item in files if profile == "full" or !(item.name.ends_with(".map") or item.name.ends_with(".d.ts") or item.name.ends_with(".d.mts") or item.name.ends_with(".d.cts"))]
    for item in files {
      let present = common.is_file(extracted_package / item.name)
      let should = item in expected
      assert present == should, f"{profile}: {item.name}"
      if should {
        assert (extracted_package / item.name).read_text()? == item.content, f"{profile}: {item.name}"
      }
    }
    let alias = extracted_package / "alias.js"
    assert common.is_symlink(alias), f"{profile}: alias is not a symlink"
    assert alias.readlink()?.display() == "index.js", f"{profile}: alias target"
    var total = 0
    for item in expected {
      total += bytes.from_text(item.content).len()
    }
    let packages = common.field_map(manifest, "packages")
    assert packages.get("@scope/example")? == total, f"{profile}: package size"
  }
}

test archive_rejects_unknown_profile_before_creating_output { |ctx|
  let root = support.scratch(ctx, "archive-profile")?
  let output = root / "dist" / "asset.tar.xz"
  match archive_lib.build_archive(
    root / "source", output, "pi", "1.5.0", "aarch64-apple-darwin", "alternate",
    support.repeated("a", 40),
  ) {
    Ok(_) => test.fail("unknown profile accepted")
    Err(failure) => assert failure.message == "unsupported profile: alternate", failure.message
  }
  assert !common.exists(output.parent()), "output directory was created"
}

test same_tree_has_same_archive_and_manifest_identity { |ctx|
  let root = support.scratch(ctx, "archive-identity")?
  let package = root / "input" / "node_modules" / "example"
  package.mkdir(parents: true)?
  (package / "index.js").write("export default 1\n")?
  let first = archive_lib.build_archive(
    root / "input", root / "first.tar.xz", "pi-full", "1.5.0", "aarch64-apple-darwin", "full",
    support.repeated("a", 40),
  )?
  let second = archive_lib.build_archive(
    root / "input", root / "second.tar.xz", "pi-full", "1.5.0", "aarch64-apple-darwin", "full",
    support.repeated("a", 40),
  )?
  assert common.field_text(first, "sha256") == common.field_text(second, "sha256"), "archive digest differs"
  let packages = common.field_map(first, "packages")
  assert packages.get("example")? == bytes.from_text("export default 1\n").len(), "inventory"
  let manifest_file = root / "pi-full-1.5.0-aarch64-apple-darwin.manifest.json"
  assert common.is_file(manifest_file), "manifest file missing"
  let verified = archive_lib.verify(
    root / "first.tar.xz", manifest_file, "aarch64-apple-darwin", "full",
  )?
  assert common.field_text(verified, "sha256") == common.field_text(first, "sha256"), "verified digest"
  let manifest = support.map_json(manifest_file.read_text()?)?
  assert manifest.get("schema_version")? == 1, "schema"
  assert common.field_text(manifest, "product") == "pi-full", "product"
  assert common.field_text(manifest, "version") == "1.5.0", "version"
  assert common.field_text(manifest, "source_revision") == support.repeated("a", 40), "revision"
  let root_path = support.repo_root()?
  assert common.field_text(manifest, "sources_lock_sha256") == hashing.sha256_file(root_path / "sources.lock.json")?, "sources lock digest"
  let bad = manifest.set("target", "x86_64-unknown-linux-musl")
  let bad_path = root / "bad.json"
  bad_path.write(json.encode(bad)?)?
  match archive_lib.verify(root / "first.tar.xz", bad_path, "aarch64-apple-darwin", "full") {
    Ok(_) => test.fail("wrong target accepted")
    Err(failure) => assert failure.message == "artifact identity mismatch", failure.message
  }
}

test real_asset_record_inventory_and_verification { |ctx|
  let root = support.scratch(ctx, "archive-record")?
  let modules = root / "input" / "node_modules"
  let package = modules / "@scope" / "example"
  package.mkdir(parents: true)?
  (package / "index.js").write(bytes.from_text("abc"))?
  (package / "extra.js").write(bytes.from_text("12345"))?
  let other = modules / "other"
  other.mkdir(parents: true)?
  (other / "main.js").write(bytes.from_text("hello!"))?
  fs.symlink(Path("main.js"), other / "alias.js")?
  let output = root / "nested" / "output" / "asset.tar.xz"
  let manifest = archive_lib.build_archive(
    root / "input", output, "pi-full", "1.5.0", "aarch64-apple-darwin", "full",
    support.repeated("a", 40),
  )?
  let manifest_file = output.parent() / "pi-full-1.5.0-aarch64-apple-darwin.manifest.json"
  assert common.json_same(support.map_json(manifest_file.read_text()?)?, manifest), "manifest file differs"
  let root_path = support.repo_root()?
  assert common.field_text(manifest, "archive") == "asset.tar.xz", "archive name"
  assert manifest.get("bytes")? == fs.stat(output, follow_symlinks: true)?.size, "archive bytes"
  assert common.field_text(manifest, "sha256") == hashing.sha256_file(output)?, "archive digest"
  assert common.field_text(manifest, "source_manifest_sha256") == hashing.sha256_file(root_path / "sources/upstreams.json")?, "source manifest digest"
  assert common.json_same(common.field_map(manifest, "packages"), support.map_two("@scope/example", 8, "other", 6)), "packages"
  let entries = archive.list(output, .Tar, compression: .Xz)? |> collect()
  for entry in entries {
    assert (entry.modified ?? 1) == 0, f"mtime for {entry.path.display()}"
  }
  assert common.json_same(archive_lib.verify(output, manifest_file, "aarch64-apple-darwin", "full")?, manifest), "verify differs"
  let invalid_cases: List[support.FieldCase] = [
    {field: "bytes", value: manifest.get("bytes")?.require(Int)? + 1},
    {field: "sha256", value: support.repeated("0", 64)},
  ]
  for item in invalid_cases {
    let invalid = manifest.set(item.field, item.value)
    manifest_file.write(json.encode(invalid)?)?
    match archive_lib.verify(output, manifest_file, "aarch64-apple-darwin", "full") {
      Ok(_) => test.fail(f"{item.field} mismatch accepted")
      Err(failure) => assert failure.message == "archive digest or size mismatch", failure.message
    }
  }
  let gzip_path = root / "asset.tar.gz"
  let entries_xz = [Path("node_modules")]
  let _ = archive.create(gzip_path, root / "input", entries_xz, .Tar, compression: .Gzip)?
  let invalid_gzip = manifest.set("bytes", fs.stat(gzip_path, follow_symlinks: true)?.size).set("sha256", hashing.sha256_file(gzip_path)?)
  manifest_file.write(json.encode(invalid_gzip)?)?
  match archive_lib.verify(gzip_path, manifest_file, "aarch64-apple-darwin", "full") {
    Ok(_) => test.fail("gzip archive accepted")
    Err(failure) => assert failure.message == "Corrupt: stream/file format not recognized", failure.message
  }
}

test archive_paths_reject_symlink_parent_and_dangling_chain {
  match archive_lib.validate_members([
    archive_lib.Member(name: "node_modules/link", kind: "symlink", linkname: "target"),
    archive_lib.Member(name: "node_modules/target", kind: "file", linkname: ""),
    archive_lib.Member(name: "node_modules/link/file", kind: "file", linkname: ""),
  ]) {
    Ok(_) => test.fail("symlink parent accepted")
    Err(failure) => assert failure.message == "archive member traverses symlink parent: node_modules/link/file", failure.message
  }
  match archive_lib.validate_members([
    archive_lib.Member(name: "node_modules/a", kind: "symlink", linkname: "b"),
  ]) {
    Ok(_) => test.fail("dangling link accepted")
    Err(failure) => assert failure.message == "dangling archive link: node_modules/a", failure.message
  }
}

test unpack_preserves_inventory_and_validates_before_filter_handoff { |ctx|
  let root = support.scratch(ctx, "archive-unpack")?
  let source = root / "fixture.tar.xz"
  let names = [
    "node_modules", "node_modules/example", "node_modules/example/main.js",
    "node_modules/example/alias.js", "node_modules/example/chain.js",
  ]
  let entries = [
    support.dir_entry("node_modules"),
    support.dir_entry("node_modules/example"),
    support.file_entry("node_modules/example/main.js", bytes.from_text("content")),
    support.link_entry("node_modules/example/alias.js", "main.js"),
    support.link_entry("node_modules/example/chain.js", "alias.js"),
  ]
  support.write_tar_fixture(ctx, source, entries, .Xz)?
  let destination = root / "output"
  archive_lib.unpack(source, destination)?
  assert (destination / names[2]).read_bytes()? == bytes.from_text("content"), "file content"
  assert (destination / names[3]).readlink()?.display() == "main.js", "alias target"
  assert (destination / names[4]).readlink()?.display() == "alias.js", "chain target"
  let actual = fs.walk(destination, gitignore: false, hidden: true)? |> sort-by { |entry| entry.path.display() } |> collect()
  var relative: List[Str] = []
  for entry in actual {
    if entry.path != destination {
      relative += [entry.path.strip_prefix(destination)?.display()]
    }
  }
  assert relative == common.sorted_strings(names), relative.join(separator: ",")
  let duplicate = root / "duplicate.tar.xz"
  support.write_tar_fixture(ctx, duplicate, [
    support.dir_entry("node_modules/example"),
    support.dir_entry("node_modules/example"),
  ], .Xz)?
  let rejected = root / "rejected"
  match archive_lib.unpack(duplicate, rejected) {
    Ok(_) => test.fail("duplicate archive accepted")
    Err(failure) => assert failure.message == "duplicate archive member: node_modules/example", failure.message
  }
  assert !common.exists(rejected), "rejected archive created destination"
}

test member_inventory_rejects_conflicts_and_accepts_resolved_links {
  assert archive_lib.validate_members([
    archive_lib.Member(name: "node_modules/example/file", kind: "file", linkname: ""),
    archive_lib.Member(name: "node_modules/example/alias", kind: "symlink", linkname: "file"),
    archive_lib.Member(name: "node_modules/example/chain", kind: "symlink", linkname: "alias"),
  ]) is Ok(_), "valid link chain rejected"
  assert archive_lib.validate_members([
    archive_lib.Member(name: "node_modules/example/folder", kind: "dir", linkname: ""),
  ]) is Ok(_), "directory rejected"
  let cases = [
    {message: "duplicate archive member: node_modules/example/file", members: [
      archive_lib.Member(name: "node_modules/example/file", kind: "file", linkname: ""),
      archive_lib.Member(name: "node_modules/example/file", kind: "file", linkname: ""),
    ]},
    {message: "unsafe archive member: node_modules/example/special", members: [
      archive_lib.Member(name: "node_modules/example/special", kind: "other", linkname: ""),
    ]},
    {message: "unsafe archive member: ", members: [
      archive_lib.Member(name: "", kind: "file", linkname: ""),
    ]},
    {message: "unsafe archive member: docs/README", members: [
      archive_lib.Member(name: "docs/README", kind: "file", linkname: ""),
    ]},
    {message: "unsafe archive member: node_modules/docs/../README", members: [
      archive_lib.Member(name: "node_modules/docs/../README", kind: "file", linkname: ""),
    ]},
    {message: "archive member traverses symlink parent: node_modules/example/link/second/child", members: [
      archive_lib.Member(name: "node_modules/example/link", kind: "symlink", linkname: "file"),
      archive_lib.Member(name: "node_modules/example/file", kind: "file", linkname: ""),
      archive_lib.Member(name: "node_modules/example/link/second/child", kind: "file", linkname: ""),
    ]},
    {message: "dangling archive link: node_modules/example/alias", members: [
      archive_lib.Member(name: "node_modules/example/alias", kind: "symlink", linkname: "missing"),
    ]},
    {message: "cyclic archive link: node_modules/example/a", members: [
      archive_lib.Member(name: "node_modules/example/a", kind: "symlink", linkname: "b"),
      archive_lib.Member(name: "node_modules/example/b", kind: "symlink", linkname: "a"),
    ]},
  ]
  for item in cases {
    match archive_lib.validate_members(item.members) {
      Ok(_) => test.fail(f"{item.message} accepted")
      Err(failure) => assert failure.message == item.message, failure.message
    }
  }
}

test member_validator_names_links_outside_the_member_namespace {
  let name = "node_modules/example/alias"
  for target in ["/fixture/item", "../../..", "../../../fixture"] {
    match archive_lib.validate_members([
      archive_lib.Member(name:, kind: "symlink", linkname: target),
    ]) {
      Ok(_) => test.fail(f"{target} accepted")
      Err(failure) => assert failure.message == f"unsafe archive link: {name}", failure.message
    }
  }
}

test member_validator_reports_a_chain_leading_into_a_cycle {
  match archive_lib.validate_members([
    archive_lib.Member(name: "node_modules/example/a", kind: "symlink", linkname: "b"),
    archive_lib.Member(name: "node_modules/example/b", kind: "symlink", linkname: "c"),
    archive_lib.Member(name: "node_modules/example/c", kind: "symlink", linkname: "b"),
  ]) {
    Ok(_) => test.fail("cycle chain accepted")
    Err(failure) => assert failure.message == "cyclic archive link: node_modules/example/a", failure.message
  }
}

test unpack_requires_xz_compression_before_creating_destination { |ctx|
  let root = support.scratch(ctx, "archive-xz")?
  let source = root / "fixture.tar.xz"
  support.write_tar_fixture(ctx, source, [
    support.file_entry("node_modules/example/README", bytes.from_text("fixture")),
  ], .Gzip)?
  let destination = root / "output"
  match archive_lib.unpack(source, destination) {
    Ok(_) => test.fail("gzip archive unpacked")
    Err(failure) => assert failure.message == "Corrupt: stream/file format not recognized", failure.message
  }
  assert !common.exists(destination), "destination created"
}
