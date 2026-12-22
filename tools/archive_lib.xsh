##! Deterministic Pi archives, manifests and member validation.

use archive
use common
use hashing
use release_assets

## One archive member, normalized for safety checks.
export type Member = {name: Str, kind: Str, linkname: Str}

## The file suffixes omitted from the reduced runtime profile.
export const HEADLESS_EXCLUSIONS = [".map", ".d.ts", ".d.mts", ".d.cts"]

pure entry_kind(kind: archive.EntryKind) -> Str {
  match kind {
    archive.EntryKind.File => "file"
    archive.EntryKind.Directory => "dir"
    archive.EntryKind.Symlink => "symlink"
    else => "other"
  }
}

## List an archive's members as validation records.
export proc list_members(
  path: Path, format: archive.Format, compression: archive.Compression,
) -> Result[List[Member], Error] {
  let entries = archive.list(path, format, compression:)? |> collect()
  var members: List[Member] = []
  for entry in entries {
    let raw_name = entry.path.bytes().utf8()?
    var name = raw_name
    let is_dir = match entry.kind {
      archive.EntryKind.Directory => true
      else => false
    }
    while is_dir and name.ends_with("/") and name.byte_len() > 0 {
      name = name[0..name.byte_len() - 1]
    }
    let link = if let target = entry.link_name {
      target.bytes().utf8()?
    } else {
      ""
    }
    members += [Member(name:, kind: entry_kind(entry.kind), linkname: link)]
  }
  Ok(members)
}

proc posix_parts(name: Str) -> List[Str] {
  [part for part in name.split("/") if part != "" and part != "."]
}

proc posix_dirname(name: Str) -> Str {
  let parts = name.split("/")
  if parts.len() <= 1 {
    return ""
  }
  parts[0..parts.len() - 1].join(separator: "/")
}

proc posix_normpath(name: Str) -> Str {
  var stack: List[Str] = []
  for part in name.split("/") {
    if part == "" or part == "." {
      continue
    }
    if part == ".." {
      if stack.len() > 0 and stack[stack.len() - 1] != ".." {
        stack = stack[0..stack.len() - 1]
      } else {
        stack += [".."]
      }
      continue
    }
    stack += [part]
  }
  if stack.len() == 0 {
    return "."
  }
  stack.join(separator: "/")
}

## Refuse duplicate, unsafe, escaping, cyclic or dangling archive members.
export proc validate_members(members: List[Member]) -> Result[Unit, Error] {
  var names: List[Str] = []
  var links: List[Member] = []
  for member in members {
    let name = member.name
    if name in names {
      fail f"duplicate archive member: {name}"
    }
    names += [name]
    let parts = posix_parts(name)
    let allowed_kind = member.kind == "file" or member.kind == "dir" or member.kind == "symlink"
    if name.starts_with("/") or parts.len() == 0 or parts[0] != "node_modules" or ".." in parts or !allowed_kind {
      fail f"unsafe archive member: {name}"
    }
    if member.kind == "symlink" {
      if member.linkname.starts_with("/") {
        fail f"unsafe archive link: {name}"
      }
      let joined = posix_dirname(name) + "/" + member.linkname
      let target = posix_normpath(joined)
      if target == ".." or target.starts_with("../") {
        fail f"unsafe archive link: {name}"
      }
      links += [Member(name:, kind: "symlink", linkname: target)]
    }
  }
  for name in names {
    var parent = posix_dirname(name)
    while parent != "" {
      for link in links {
        if link.name == parent {
          fail f"archive member traverses symlink parent: {name}"
        }
      }
      parent = posix_dirname(parent)
    }
  }
  for link in links {
    var seen: Set[Str] = set.empty()
    seen = seen.add(link.name)
    var target = link.linkname
    while true {
      var found: Str? = null
      for candidate in links {
        if candidate.name == target {
          found = candidate.linkname
        }
      }
      if found == null {
        break
      }
      if target in seen {
        fail f"cyclic archive link: {link.name}"
      }
      seen = seen.add(target)
      target = found ?? ""
    }
    if !(target in names) {
      fail f"dangling archive link: {link.name}"
    }
  }
  Ok(())
}

## Validate an xz tar archive's members.
export proc validate_archive(path: Path) -> Result[List[Member], Error] {
  let members = list_members(path, .Tar, .Xz)?
  validate_members(members)?
  Ok(members)
}

## Validate and unpack an xz tar archive into `destination`.
export proc unpack(source: Path, destination: Path) -> Result[Unit, Error] {
  let _ = validate_archive(source)?
  archive.extract(
    source, destination, .Tar, compression: .Xz, collision: .Replace,
    links: .Contained, special: .Refuse, modes: .Plain,
  )
}

## Verify an archive against its manifest and member rules.
export proc verify(
  archive_path: Path, manifest_path: Path, target: Str, profile: Str,
) -> Result[Map[Any], Error] {
  let decoded = common.read_json(manifest_path)?
  let manifest = match decoded {
    value is Map[Any] => value
    else => { fail "artifact identity mismatch" }
  }
  let schema = common.field(manifest, "schema_version")
  let manifest_target = common.field(manifest, "target")
  let manifest_profile = common.field(manifest, "profile")
  let identity_ok = match schema {
    number is Int => number == 1
    else => false
  }
  let target_ok = match manifest_target {
    value is Str => value == target
    else => false
  }
  let profile_ok = match manifest_profile {
    value is Str => value == profile
    else => false
  }
  if !identity_ok or !target_ok or !profile_ok {
    fail "artifact identity mismatch"
  }
  let size = fs.stat(archive_path, follow_symlinks: true)?.size
  let recorded_bytes = common.field(manifest, "bytes")
  let recorded_digest = common.field_text(manifest, "sha256", "")
  let bytes_ok = match recorded_bytes {
    number is Int => number == size and recorded_digest != ""
    else => false
  }
  if !bytes_ok or recorded_digest != hashing.sha256_file(archive_path)? {
    fail "archive digest or size mismatch"
  }
  let _ = validate_archive(archive_path)?
  Ok(manifest)
}

proc excluded(name: Str) -> Bool {
  for suffix in HEADLESS_EXCLUSIONS {
    if name.ends_with(suffix) {
      return true
    }
  }
  false
}

proc copy_tree_filtered(source: Path, destination: Path) -> Result[Unit, Error] {
  destination.mkdir(parents: true)?
  let children = fs.children(source)? |> sort-by { |child| child.name } |> collect()
  for child in children {
    if excluded(child.name) {
      continue
    }
    let info = fs.stat(child.path, follow_symlinks: false)?
    let target = destination / child.name
    if info.kind == "dir" {
      copy_tree_filtered(child.path, target)?
    } else if info.kind == "symlink" {
      fs.symlink(child.path.readlink()?, target)?
    } else if info.kind == "file" {
      let _ = fs.copy_file(child.path, target, overwrite: true, mode: info.mode.bit_and(0o777))?
    } else {
      fail f"unsupported file type in archive tree: {child.path}"
    }
  }
  Ok(())
}

type FileSize = {name: Str, size: Int}

proc file_paths(root: Path, prefix: Str) -> Result[List[FileSize], Error] {
  var found: List[FileSize] = []
  let children = fs.children(root)? |> sort-by { |child| child.name } |> collect()
  for child in children {
    let relative = if prefix == "" { child.name } else { f"{prefix}/{child.name}" }
    let info = fs.stat(child.path, follow_symlinks: false)?
    if info.kind == "dir" {
      found += file_paths(child.path, relative)?
    } else if info.kind == "file" {
      found += [FileSize(name: relative, size: info.size)]
    }
  }
  Ok(found)
}

## Sum the regular-file bytes of each installed package.
export proc inventory(root: Path) -> Result[Map[Any], Error] {
  var totals: Map[Any] = {}
  let modules = root / "node_modules"
  if !common.is_dir(modules) {
    return Ok(totals)
  }
  let files = file_paths(modules, "")?
  for file in files {
    let parts = file.name.split("/")
    if parts.len() == 0 {
      continue
    }
    let package = if parts[0].starts_with("@") and parts.len() >= 2 {
      parts[0] + "/" + parts[1]
    } else {
      parts[0]
    }
    let size = file.size
    let previous = match totals.get(package) ?? null {
      value is Int => value
      else => 0
    }
    totals = totals.set(package, previous + size)
  }
  Ok(totals)
}

proc assemble(
  root: Path, output: Path, product: Str, version: Str, target: Str, profile: Str,
  source_revision: Str,
) -> Result[Map[Any], Error] {
  output.parent().mkdir(parents: true)?
  let _ = release_assets.create_archive(root, output, mtime: 0)?
  var extra: Map[Any] = {}
  extra = extra.set("archive", output.name())
  extra = extra.set("bytes", fs.stat(output, follow_symlinks: true)?.size)
  extra = extra.set("packages", inventory(root)?)
  extra = extra.set("profile", profile)
  extra = extra.set("sha256", hashing.sha256_file(output)?)
  extra = extra.set("source_manifest_sha256", hashing.sha256_file(Path("sources/upstreams.json"))?)
  let manifest = release_assets.build_manifest(
    product:, version:, target:, source_revision:,
    sources_lock_sha256: hashing.sha256_file(Path("sources.lock.json"))?, extra:,
  )?
  let _ = release_assets.write_manifest(output.parent(), manifest)?
  Ok(manifest)
}

## Create one release archive and its manifest.
export proc build_archive(
  source: Path, output: Path, product: Str, version: Str, target: Str, profile: Str,
  source_revision: Str,
) -> Result[Map[Any], Error] {
  if profile != "full" and profile != "headless-usr" {
    fail f"unsupported profile: {profile}"
  }
  if profile == "headless-usr" {
    let staging = common.mkdtemp("headless-usr-", source.parent())?
    defer { let _ = staging.remove(missing_ok: true) }
    let staged = staging / "root"
    copy_tree_filtered(source, staged)?
    return assemble(staged, output, product, version, target, profile, source_revision)
  }
  assemble(source, output, product, version, target, profile, source_revision)
}
