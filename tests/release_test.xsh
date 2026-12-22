##! Release provenance merging, validation and checksum publication.

use common
use hashing
use release_lib
use support
use targets

const REVISION = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

type RecordCase = {field: Str, value: Any}

proc part(
  assets: Path, target: Str, revision: Str, profile: Str,
) -> Result[Map[Any], Error] {
  let archive = assets / f"pi-{profile}-1.5.0-{target}.tar.xz"
  let contents = bytes.from_text(target)
  archive.write(contents)?
  let sha = hashing.sha256_file(archive)?
  let manifest = assets / f"pi-{profile}-1.5.0-{target}.manifest.json"
  common.write_json_sorted(manifest, support.map_two("sha256", sha, "source_revision", revision))?
  var record: Map[Any] = {}
  record = record.set("target", target)
  record = record.set("profile", profile)
  record = record.set("archive", archive.name())
  record = record.set("sha256", sha)
  record = record.set("bytes", contents.len())
  var targets_map: Map[Any] = {}
  targets_map = targets_map.set(target, record)
  var inputs_map: Map[Any] = {}
  inputs_map = inputs_map.set(target, support.map_one("lock_sha256", target))
  var result: Map[Any] = {}
  result = result.set("schema", 1)
  result = result.set("builder_revision", revision)
  result = result.set("profile", profile)
  result = result.set("product", f"pi-{profile}")
  result = result.set("version", "1.5.0")
  result = result.set("sources_sha256", "s")
  result = result.set("components", support.map_one("c", "x"))
  result = result.set("targets", targets_map)
  result = result.set("inputs", inputs_map)
  Ok(result)
}

proc all_parts(assets: Path, revision: Str, profile: Str) -> Result[List[Map[Any]], Error] {
  var parts: List[Map[Any]] = []
  for target in targets.TRIPLES {
    parts += [part(assets, target, revision, profile)?]
  }
  Ok(parts)
}

proc merged_record(part_map: Map[Any], target: Str, record: Map[Any]) -> Map[Any] {
  let current_targets = common.field_map(part_map, "targets")
  part_map.set("targets", current_targets.set(target, record))
}

proc write_part(path: Path, part_map: Map[Any]) -> Result[Unit, Error] {
  common.write_json_sorted(path, part_map)
}

test headless_release_retains_its_profile_identity { |ctx|
  let root = support.scratch(ctx, "release-headless")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let parts = all_parts(assets, REVISION, "headless-usr")?
  let merged = release_lib.merge(assets, parts)?
  assert common.field_text(merged, "product") == "pi-headless-usr", "product"
  assert common.field_text(merged, "profile") == "headless-usr", "profile"
  for {key: _, value: raw_record} in common.field_map(merged, "targets") {
    let record = raw_record.require(Map[Any])?
    assert common.field_text(record, "archive").starts_with("pi-headless-usr-"), "archive name"
  }
}

test merged_assets_satisfy_the_consumer_identity_checks { |ctx|
  let root = support.scratch(ctx, "release-consumer")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let merged = release_lib.merge(assets, all_parts(assets, REVISION, "full")?)?
  release_lib.write(assets, merged)?
  let provenance = support.map_json((assets / "provenance.json").read_text()?)?
  assert common.field_text(provenance, "builder_revision") == REVISION, "revision"
  let sums = (assets / "SHA256SUMS").read_text()?.lines()
  var listed: List[Str] = []
  for line in sums {
    let parts = line.split(separator: "  ")
    listed += [parts[1]]
  }
  for target in targets.TRIPLES {
    let record = common.field_map(common.field_map(provenance, "targets"), target)
    assert common.sorted_strings(record.keys()) == ["archive", "bytes", "profile", "sha256", "target"], target
    let digest = common.field_text(record, "sha256")
    let archive = common.field_text(record, "archive")
    assert f"{digest}  {archive}" in sums, archive
  }
  var expected: List[Str] = []
  for child in fs.children(assets)? |> collect() {
    if child.name != "SHA256SUMS" {
      expected += [child.name]
    }
  }
  assert listed == common.sorted_strings(expected), listed.join(separator: ",")
}

test release_command_requires_an_input { |ctx|
  let root = support.scratch(ctx, "release-usage")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let repo = support.repo_root()?
  let result = support.run_tool(ctx, "release.xsh", [assets.display()], repo)?
  assert result.code == 2, result.stderr
  assert result.stdout == "", result.stdout
  assert result.stderr.starts_with("Merge per-target build provenance into one release asset set.\n\nUsage: tools/release.xsh ASSET_DIR PROVENANCE...\n"), result.stderr
  assert (fs.children(assets)? |> collect()).len() == 0, "assets modified"
}

test release_command_writes_the_outputs_and_reports_provenance_digest { |ctx|
  let repo = support.repo_root()?
  for combined in [false, true] {
    let root = support.scratch(ctx, "release-cli")?
    let assets = root / "assets"
    assets.mkdir(parents: true)?
    var parts = all_parts(assets, REVISION, "full")?
    if combined {
      let first = parts[0]
      var all_targets = common.field_map(first, "targets")
      var all_inputs = common.field_map(first, "inputs")
      for record in parts[1..parts.len()] {
        for {key: target, value: value} in common.field_map(record, "targets") {
          all_targets = all_targets.set(target, value)
        }
        for {key: target, value: value} in common.field_map(record, "inputs") {
          all_inputs = all_inputs.set(target, value)
        }
      }
      parts = [first.set("targets", all_targets).set("inputs", all_inputs)]
    }
    var inputs: List[Str] = []
    for index in range(parts.len()) {
      let path = root / f"part-{index}.json"
      write_part(path, parts[index])?
      inputs += [path.display()]
    }
    var arguments = [assets.display()]
    arguments += inputs
    let result = support.run_tool(ctx, "release.xsh", arguments, repo)?
    assert result.code == 0, result.stderr
    assert result.stderr == "", result.stderr
    let provenance = assets / "provenance.json"
    let digest = hashing.sha256_file(provenance)?
    assert result.stdout == f"ok: release provenance {digest}\n", result.stdout
    assert common.sorted_strings(common.field_map(support.map_json(provenance.read_text()?)?, "targets").keys()) == common.sorted_strings(targets.TRIPLES), "targets"
    assert f"{digest}  provenance.json" in (assets / "SHA256SUMS").read_text()?, "provenance checksum"
  }
}

test provenance_mapping_rejects_non_object { |ctx|
  let _ = ctx
  let not_objects: List[Any] = [null, "text", 7, []]
  for value in not_objects {
    match release_lib.object_mapping(value) {
      Ok(_) => test.fail("non-object accepted")
      Err(failure) => assert failure.message == "expected JSON object", failure.message
    }
  }
}

test rejects_malformed_target_records { |ctx|
  let root = support.scratch(ctx, "release-records")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let target = targets.TRIPLES[0]
  let base = part(assets, target, REVISION, "full")?
  let record = common.field_map(common.field_map(base, "targets"), target)
  let cases: List[RecordCase] = [
    {field: "target", value: 1},
    {field: "profile", value: null},
    {field: "archive", value: 1},
    {field: "sha256", value: 1},
    {field: "bytes", value: true},
    {field: "builder_revision", value: REVISION},
  ]
  for item in cases {
    let malformed = merged_record(base, target, record.set(item.field, item.value))
    match release_lib.merge(assets, [malformed]) {
      Ok(_) => test.fail(f"{item.field} accepted")
      Err(failure) => assert failure.message == f"invalid target record {target}", failure.message
    }
  }
}

test preserves_opaque_input_metadata_and_serialized_shape { |ctx|
  let root = support.scratch(ctx, "release-shape")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  var parts = all_parts(assets, REVISION, "full")?
  let first_target = targets.TRIPLES[0]
  let first_inputs = common.field_map(parts[0], "inputs")
  let nested: List[Any] = [null, true, 42, support.map_one("arbitrary", "value")]
  parts = [parts[0].set("inputs", first_inputs.set(first_target, support.map_one("nested", nested)))] + parts[1..parts.len()]
  var expected = parts[0]
  var all_targets: Map[Any] = {}
  var all_inputs: Map[Any] = {}
  for record in parts {
    for {key: target, value: value} in common.field_map(record, "targets") {
      all_targets = all_targets.set(target, value)
    }
    for {key: target, value: value} in common.field_map(record, "inputs") {
      all_inputs = all_inputs.set(target, value)
    }
  }
  expected = expected.set("targets", all_targets).set("inputs", all_inputs)
  release_lib.write(assets, release_lib.merge(assets, parts)?)?
  let rendered = (assets / "provenance.json").read_text()?
  assert rendered == json.encode(expected, pretty: true, ensure_ascii: true)? + "\n", rendered
}

test rejects_unknown_provenance_envelope { |ctx|
  let root = support.scratch(ctx, "release-envelope")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  match release_lib.merge(assets, []) {
    Ok(_) => test.fail("empty provenance accepted")
    Err(failure) => assert failure.message == "no provenance inputs", failure.message
  }
  let base = part(assets, targets.TRIPLES[0], REVISION, "full")?
  match release_lib.merge(assets, [base.set("schema", 2)]) {
    Ok(_) => test.fail("schema 2 accepted")
    Err(failure) => assert failure.message == "unsupported provenance schema", failure.message
  }
  match release_lib.merge(assets, [base.set("builder_revision", null)]) {
    Ok(_) => test.fail("null revision accepted")
    Err(failure) => assert failure.message == "invalid provenance identity", failure.message
  }
}

test reports_the_inconsistent_target { |ctx|
  let root = support.scratch(ctx, "release-target")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let target = targets.TRIPLES[0]
  let base = part(assets, target, REVISION, "full")?
  match release_lib.merge(assets, [base, base]) {
    Ok(_) => test.fail("duplicate target accepted")
    Err(failure) => assert failure.message == f"duplicate target {target}", failure.message
  }
  let record = common.field_map(common.field_map(base, "targets"), target)
  let wrong_target = merged_record(base, target, record.set("target", targets.TRIPLES[1]))
  match release_lib.merge(assets, [wrong_target]) {
    Ok(_) => test.fail("mismatched target accepted")
    Err(failure) => assert failure.message == f"invalid target record {target}", failure.message
  }
  let wrong_archive = merged_record(base, target, record.set("archive", "unexpected.tar.xz"))
  match release_lib.merge(assets, [wrong_archive]) {
    Ok(_) => test.fail("unexpected archive name accepted")
    Err(failure) => assert failure.message == f"unexpected archive name for {target}", failure.message
  }
}

test rejects_targets_built_at_different_revisions { |ctx|
  let root = support.scratch(ctx, "release-revisions")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  var parts: List[Map[Any]] = []
  let chosen = [targets.TRIPLES[0], targets.TRIPLES[1], targets.TRIPLES[2]]
  for index in range(chosen.len()) {
    let revision = if index == 2 { "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" } else { REVISION }
    parts += [part(assets, chosen[index], revision, "full")?]
  }
  match release_lib.merge(assets, parts) {
    Ok(_) => test.fail("mixed revisions accepted")
    Err(failure) => assert failure.message == "provenance builder_revision differs between targets", failure.message
  }
}

test rejects_incomplete_target_set { |ctx|
  let root = support.scratch(ctx, "release-incomplete")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  var parts: List[Map[Any]] = []
  for target in targets.TRIPLES[0..2] {
    parts += [part(assets, target, REVISION, "full")?]
  }
  let required = targets.TRIPLES.join(separator: ", ")
  match release_lib.merge(assets, parts) {
    Ok(_) => test.fail("incomplete target set accepted")
    Err(failure) => assert failure.message == f"release requires targets {required}", failure.message
  }
}

test rejects_archive_that_differs_from_its_record { |ctx|
  let root = support.scratch(ctx, "release-tampered")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let parts = all_parts(assets, REVISION, "full")?
  (assets / "pi-full-1.5.0-x86_64-unknown-linux-musl.tar.xz").write(bytes.from_text("tampered!"))?
  match release_lib.merge(assets, parts) {
    Ok(_) => test.fail("tampered archive accepted")
    Err(failure) => assert failure.message == "archive digest or size mismatch for x86_64-unknown-linux-musl", failure.message
  }
}

test rejects_manifest_that_differs_from_its_archive_record { |ctx|
  let root = support.scratch(ctx, "release-manifest")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let parts = all_parts(assets, REVISION, "full")?
  let manifest = assets / "pi-full-1.5.0-aarch64-apple-darwin.manifest.json"
  common.write_json_sorted(manifest, support.map_two("sha256", support.repeated("0", 64), "source_revision", REVISION))?
  match release_lib.merge(assets, parts) {
    Ok(_) => test.fail("mismatched manifest accepted")
    Err(failure) => assert failure.message == "manifest differs from provenance for aarch64-apple-darwin", failure.message
  }
}

test rejects_archive_size_or_digest_mismatch_independently { |ctx|
  let root = support.scratch(ctx, "release-digest")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let parts = all_parts(assets, REVISION, "full")?
  let target = targets.TRIPLES[0]
  let base = parts[0]
  let record = common.field_map(common.field_map(base, "targets"), target)
  let cases: List[RecordCase] = [
    {field: "bytes", value: 1},
    {field: "sha256", value: support.repeated("0", 64)},
  ]
  for item in cases {
    let changed = merged_record(base, target, record.set(item.field, item.value))
    var changed_parts = parts
    changed_parts = [changed] + parts[1..parts.len()]
    match release_lib.merge(assets, changed_parts) {
      Ok(_) => test.fail(f"{item.field} mismatch accepted")
      Err(failure) => assert failure.message == "archive digest or size mismatch for aarch64-apple-darwin", failure.message
    }
  }
}

test rejects_symlinked_target_assets { |ctx|
  let root = support.scratch(ctx, "release-symlink")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let parts = all_parts(assets, REVISION, "full")?
  let target = targets.TRIPLES[0]
  for suffix in ["tar.xz", "manifest.json"] {
    let path = assets / f"pi-full-1.5.0-{target}.{suffix}"
    let original = assets / f"original-{suffix}"
    path.rename(to: original)?
    fs.symlink(original, path)?
    match release_lib.merge(assets, parts) {
      Ok(_) => test.fail(f"symlinked {suffix} accepted")
      Err(failure) => assert failure.message.starts_with("missing "), failure.message
    }
    path.remove(missing_ok: true)?
    original.remove(missing_ok: true)?
  }
}

test rejects_non_string_shared_identity { |ctx|
  let root = support.scratch(ctx, "release-identity")?
  let assets = root / "assets"
  assets.mkdir(parents: true)?
  let base = part(assets, targets.TRIPLES[0], REVISION, "full")?
  match release_lib.merge(assets, [base.set("product", 1)]) {
    Ok(_) => test.fail("numeric product accepted")
    Err(failure) => assert failure.message == "invalid provenance identity", failure.message
  }
}
