##! Merge per-target build provenance into one release asset set.

use common
use hashing
use release_assets
use targets

const SHARED = ["schema", "builder_revision", "profile", "product", "version", "sources_sha256", "components"]

## Ensure a decoded JSON value is an object with string keys.
export proc object_mapping(value: Any) -> Result[Map[Any], Error] {
  match value {
    map is Map[Any] => Ok(map)
    else => { fail "expected JSON object" }
  }
}

proc require_key(map: Map[Any], key: Str) -> Result[Any, Error] {
  if key in map {
    return Ok(map.get(key)?)
  }
  fail f"missing provenance field: {key}"
}

proc is_target_record(record: Map[Any]) -> Bool {
  if record.keys().len() != 5 {
    return false
  }
  for key in ["target", "profile", "archive", "sha256", "bytes"] {
    if !(key in record) {
      return false
    }
  }
  let strings_ok = [common.field(record, key) for key in ["target", "profile", "archive", "sha256"]]
  for value in strings_ok {
    if !(value is Str) {
      return false
    }
  }
  match record.get("bytes")? {
    value is Int => true
    else => false
  }
}

proc string_identity(map: Map[Any], key: Str) -> Result[Str, Error] {
  match common.field(map, key) {
    value is Str => Ok(value)
    else => { fail "invalid provenance identity" }
  }
}

## Merge validated provenance records and verify every target asset.
export proc merge(assets: Path, parts: List[Map[Any]]) -> Result[Map[Any], Error] {
  if parts.len() == 0 {
    fail "no provenance inputs"
  }
  let first = parts[0]
  let schema = common.field(first, "schema")
  let schema_ok = match schema {
    number is Int => number == 1
    else => false
  }
  if !schema_ok {
    fail "unsupported provenance schema"
  }
  let revision = string_identity(first, "builder_revision")?
  let profile = string_identity(first, "profile")?
  let product = string_identity(first, "product")?
  let version = string_identity(first, "version")?
  var merged: Map[Any] = {}
  merged = merged.set("schema", schema)
  merged = merged.set("builder_revision", revision)
  merged = merged.set("profile", profile)
  merged = merged.set("product", product)
  merged = merged.set("version", version)
  merged = merged.set("sources_sha256", common.field(first, "sources_sha256"))
  merged = merged.set("components", common.field(first, "components"))
  var merged_targets: Map[Any] = {}
  var merged_inputs: Map[Any] = {}
  for part in parts {
    for key in SHARED {
      let expected = common.field(merged, key)
      if !common.json_same(common.field(part, key), expected) {
        fail f"provenance {key} differs between targets"
      }
    }
    let raw_targets = require_key(part, "targets")?
    let part_targets = object_mapping(raw_targets)?
    let raw_inputs = require_key(part, "inputs")?
    let part_inputs = object_mapping(raw_inputs)?
    for {key: target, value: raw_record} in part_targets {
      if target in merged_targets {
        fail f"duplicate target {target}"
      }
      let record = object_mapping(raw_record)?
      let target_ok = match common.field(record, "target") {
        value is Str => value == target
        else => false
      }
      let profile_ok = match common.field(record, "profile") {
        value is Str => value == profile
        else => false
      }
      if !is_target_record(record) or !target_ok or !profile_ok {
        fail f"invalid target record {target}"
      }
      let archive_name = common.field_text(record, "archive")
      let stem = f"{product}-{version}-{target}"
      if archive_name != f"{stem}.tar.xz" {
        fail f"unexpected archive name for {target}"
      }
      let archive = assets / archive_name
      if !common.is_file(archive) or common.is_symlink(archive) {
        fail f"missing archive {archive_name}"
      }
      let recorded_bytes = common.field(record, "bytes")
      let recorded_sha = common.field_text(record, "sha256")
      let size_ok = match recorded_bytes {
        number is Int => number == fs.stat(archive, follow_symlinks: true)?.size
        else => false
      }
      if !size_ok or hashing.sha256_file(archive)? != recorded_sha {
        fail f"archive digest or size mismatch for {target}"
      }
      let manifest_file = assets / f"{stem}.manifest.json"
      if !common.is_file(manifest_file) or common.is_symlink(manifest_file) {
        fail f"missing manifest {manifest_file.name()}"
      }
      let manifest_raw = common.read_json(manifest_file)?
      let manifest = object_mapping(manifest_raw)?
      let manifest_ok = match common.field(manifest, "sha256") {
        value is Str => value == recorded_sha
        else => false
      }
      let revision_ok = match common.field(manifest, "source_revision") {
        value is Str => value == revision
        else => false
      }
      if !manifest_ok or !revision_ok {
        fail f"manifest differs from provenance for {target}"
      }
      if !(target in part_inputs) {
        fail f"missing inputs for {target}"
      }
      merged_targets = merged_targets.set(target, record)
      merged_inputs = merged_inputs.set(target, part_inputs.get(target)?)
    }
  }
  merged = merged.set("targets", merged_targets)
  merged = merged.set("inputs", merged_inputs)
  if common.sorted_strings(merged_targets.keys()) != common.sorted_strings(targets.TRIPLES) {
    let required = targets.TRIPLES.join(separator: ", ")
    fail f"release requires targets {required}"
  }
  Ok(merged)
}

## Write provenance.json and SHA256SUMS for an assembled release directory.
export proc write(assets: Path, merged: Map[Any]) -> Result[Unit, Error] {
  common.write_json_sorted(assets / "provenance.json", merged)?
  let _ = release_assets.write_sha256sums(assets)?
  Ok()
}

## Read provenance inputs, merge them and write the release records.
export proc assemble_release(assets: Path, inputs: List[Path]) -> Result[Str, Error] {
  var parts: List[Map[Any]] = []
  for input in inputs {
    let raw = common.read_json(input)?
    parts += [object_mapping(raw)?]
  }
  let merged = merge(assets, parts)?
  write(assets, merged)?
  hashing.sha256_file(assets / "provenance.json")
}
