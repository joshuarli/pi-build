##! Verify release archives and report compressed and payload sizes.

use archive_lib
use common

proc payload(manifest: Map[Any]) -> Int {
  let packages = common.field_map(manifest, "packages")
  var total = 0
  for {key: _, value: size} in packages {
    match size {
      number is Int => { total += number }
      else => {}
    }
  }
  total
}

proc package_sizes_valid(value: Any) -> Bool {
  match value {
    packages is Map[Any] => {
      for entry in packages {
        match entry.value {
          number is Int if number >= 0 => {}
          else => { return false }
        }
      }
      true
    }
    else => false
  }
}

## Load and verify every manifest and archive for a profile in `directory`.
export proc artifacts(directory: Path, profile: Str) -> Result[Map[Any], Error] {
  let paths = directory.glob("*.tar.xz")? |> sort-by { |path| path.display() } |> collect()
  if paths.len() == 0 {
    fail f"no archives in {directory}"
  }
  let manifests = directory.glob("*.manifest.json")? |> sort-by { |path| path.display() } |> collect()
  for manifest_path in manifests {
    let name = manifest_path.name()
    let stem = name[0..name.count_chars() - ".manifest.json".count_chars()]
    let archive_path = directory / (stem + ".tar.xz")
    if !common.is_file(archive_path) {
      fail f"missing archive: {archive_path}"
    }
  }
  var result: Map[Any] = {}
  for path in paths {
    let name = path.name()
    let stem = name[0..name.count_chars() - ".tar.xz".count_chars()]
    let manifest_path = directory / (stem + ".manifest.json")
    let decoded = common.read_json(manifest_path)?
    let manifest = match decoded {
      value is Map[Any] => value
      else => { fail f"artifact identity mismatch: {path}" }
    }
    let target = match common.field(manifest, "target") {
      value is Str => value
      else => ""
    }
    let profile_ok = match common.field(manifest, "profile") {
      value is Str => value == profile
      else => false
    }
    let archive_ok = match common.field(manifest, "archive") {
      value is Str => value == name
      else => false
    }
    let product = common.field_text(manifest, "product")
    let version = common.field_text(manifest, "version")
    let expected_name = f"{product}-{version}-{target}.tar.xz"
    if target == "" or !profile_ok or !archive_ok or name != expected_name {
      fail f"artifact identity mismatch: {path}"
    }
    if target in result {
      fail f"duplicate target: {target}"
    }
    if !package_sizes_valid(common.field(manifest, "packages")) {
      fail f"invalid package sizes: {manifest_path}"
    }
    let bytes_ok = match common.field(manifest, "bytes") {
      number is Int if number >= 0 => true
      else => false
    }
    if !bytes_ok {
      fail f"invalid archive size: {manifest_path}"
    }
    if "sha256" in manifest {
      let _ = archive_lib.verify(path, manifest_path, target, profile)?
    } else {
      let schema_ok = match common.field(manifest, "schema_version") {
        number is Int => number == 1
        else => false
      }
      let size = fs.stat(path, follow_symlinks: true)?.size
      let recorded = common.field(manifest, "bytes")
      let recorded_ok = match recorded {
        number is Int => number == size
        else => false
      }
      if !schema_ok or !recorded_ok {
        fail f"archive identity or size mismatch: {path}"
      }
      let _ = archive_lib.validate_archive(path)?
    }
    result = result.set(target, manifest)
  }
  Ok(result)
}

pure signed(value: Int) -> Str {
  if value >= 0 { f"+{value}" } else { f"{value}" }
}

## Report sizes and compare a candidate against a reference directory.
export proc report(
  profile: Str, reference: Str?, threshold: Float,
) -> Result[Int, Error] {
  let candidate = artifacts(Path("dist") / profile, profile)?
  if reference == null {
    for {key: target, value: raw_manifest} in candidate {
      let manifest = raw_manifest.require(Map[Any])?
      let size_text = match common.field(manifest, "bytes") {
        number is Int => f"{number}"
        else => "0"
      }
      print f"{target} compressed={size_text} payload={payload(manifest)}"
    }
    return Ok(0)
  }
  let baseline = artifacts(Path(reference ?? ""), profile)?
  if common.sorted_strings(candidate.keys()) != common.sorted_strings(baseline.keys()) {
    let reference_only = [target for target in common.sorted_strings(baseline.keys()) if !(target in candidate)]
    let candidate_only = [target for target in common.sorted_strings(candidate.keys()) if !(target in baseline)]
    let ref_text = reference_only.join(separator: ", ")
    let cand_text = candidate_only.join(separator: ", ")
    fail f"target pairs mismatch: reference only=[{ref_text}], candidate only=[{cand_text}]"
  }
  var grew = false
  let factor = 1.0 + threshold / 100.0
  for target in common.sorted_strings(candidate.keys()) {
    let old_manifest = (baseline.get(target) ?? null).require(Map[Any])?
    let new_manifest = (candidate.get(target) ?? null).require(Map[Any])?
    let old_bytes = match common.field(old_manifest, "bytes") {
      value is Int => value
      else => 0
    }
    let new_bytes = match common.field(new_manifest, "bytes") {
      value is Int => value
      else => 0
    }
    let old_payload = payload(old_manifest)
    let new_payload = payload(new_manifest)
    let compressed_change = signed(new_bytes - old_bytes)
    let payload_change = signed(new_payload - old_payload)
    print f"{target} compressed={old_bytes} -> {new_bytes} ({compressed_change}) payload={old_payload} -> {new_payload} ({payload_change})"
    let old_packages = common.field_map(old_manifest, "packages")
    let new_packages = common.field_map(new_manifest, "packages")
    for name in common.sorted_strings(new_packages.keys()) {
      let new_size = match new_packages.get(name) ?? null {
        value is Int => value
        else => 0
      }
      let old_size = match old_packages.get(name) ?? null {
        value is Int => value
        else => 0
      }
      if new_size > old_size {
        print f"  {name}: {old_size} -> {new_size} (+{new_size - old_size})"
      }
    }
    if new_bytes.float() > old_bytes.float() * factor {
      grew = true
    }
    if new_payload.float() > old_payload.float() * factor {
      grew = true
    }
  }
  Ok(if grew { 1 } else { 0 })
}
