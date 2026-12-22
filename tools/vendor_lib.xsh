##! Audit or refresh selected upstream Pi source snapshots; never install packages.

use common
use hashing
use ordered_json

## One upstream source snapshot from sources/upstreams.json.
export type Source = {name: Str, path: Str, sha: Str, files: Map[Any], raw: Map[Any]}

## A loaded Pi vendor manifest.
export type Manifest = {raw: Map[Any], sources: Map[Source], order: List[Str]}

## The upstream source names this repository vendors.
export const SUPPORTED = ["pi-subagents", "pi-muse-subscription", "pi-devin-local"]

pure excluded(relative: Str) -> Bool {
  rx"(\.test\.|^test/|^\.github/|package-lock\.json|\.png$|\.jpg$|\.webp$|\.gitignore$|^dist/|^\.git(/|$))".find(relative).len() > 0
}

pure included(relative: Str, name: Str) -> Bool {
  let pattern = if name == "pi-subagents" {
    rx"^(src/|agents/|docs/|skills/|prompts/|index\.ts$|.*\.mjs$|.*\.cjs$|package\.json$|LICENSE$|README\.md$)"
  } else {
    rx"^(src/|skills/|index\.ts$|.*\.ts$|.*\.mjs$|.*\.cjs$|package\.json$|LICENSE$|README\.md$|COPYRIGHT$|LICENSE_TRANSITION\.md$|THIRD_PARTY_NOTICES\.md$|tsconfig(?:\.build)?\.json$)"
  }
  pattern.find(relative).len() > 0
}

proc collect_source_files(
  base: Path, current: Path, name: Str,
) -> Result[List[Path], Error] {
  var found: List[Path] = []
  for child in fs.children(current)? |> sort-by { |child| child.name } |> collect() {
    if common.is_symlink(child.path) {
      fail f"symlink in upstream snapshot: {child.path}"
    }
    let info = fs.stat(child.path, follow_symlinks: false)?
    if info.kind == "dir" {
      found += collect_source_files(base, child.path, name)?
    } else if info.kind == "file" {
      let relative = child.path.relative_to(base).display()
      if !excluded(relative) and included(relative, name) {
        found += [child.path]
      }
    }
  }
  Ok(found)
}

## The sorted snapshot files selected by the repository exclusions and family pattern.
export proc source_files(folder: Path, name: Str) -> Result[List[Path], Error] {
  let base = folder.resolve()?
  let found = collect_source_files(base, base, name)?
  Ok(found |> sort-by { |path| path.relative_to(base).display() } |> collect())
}

## The Git blob SHA-1 of bytes.
export proc git_blob_sha(data: Bytes) -> Result[Str, Error] {
  let header = bytes.from_text(f"blob {data.len()}\u{0}")?
  Ok(hash.sha1(bytes.concat([header, data])).hex())
}

## Require a JSON object. XSH maps always have string keys.
export proc object_mapping(value: Any) -> Result[Map[Any], Error] {
  match value {
    map is Map[Any] => Ok(map)
    else => { fail "expected JSON object" }
  }
}

proc string_field(value: Any, label: Str) -> Result[Str, Error] {
  match value {
    text is Str => Ok(text)
    else => { fail f"invalid {label}" }
  }
}

## Parse the `sources` section of a vendor manifest.
export proc parse_sources(data: Any) -> Result[Map[Source], Error] {
  let document = object_mapping(data)?
  let raw_sources = object_mapping(document.get("sources") ?? null)?
  var sources: Map[Source] = {}
  for {key: name, value: raw_source} in raw_sources {
    let source = object_mapping(raw_source)?
    let path = string_field(source.get("path") ?? null, f"path for {name}")?
    let sha = string_field(source.get("sha") ?? null, f"sha for {name}")?
    let raw_files = object_mapping(source.get("files") ?? null)?
    var files: Map[Any] = {}
    for {key: relative, value: raw_digest} in raw_files {
      let digest = string_field(raw_digest, f"file hash for {name}: {relative}")?
      files = files.set(relative, digest)
    }
    sources = sources.set(name, Source(name:, path:, sha:, files:, raw: source))
  }
  Ok(sources)
}

## Load and validate the Pi vendor manifest for a repository root.
export proc load(root: Path, manifest_path: Path? = null) -> Result[Manifest, Error] {
  let path = manifest_path ?? root / "sources" / "upstreams.json"
  let text = path.read_text()?
  let decoded = json.decode(text)?
  let data = object_mapping(decoded)?
  let sources = parse_sources(data)?
  let schema_ok = match data.get("schema") ?? null {
    number is Int => number == 1
    else => false
  }
  if !schema_ok or common.sorted_strings(sources.keys()) != common.sorted_strings(SUPPORTED) {
    fail "unsupported or incomplete Pi vendor manifest"
  }
  let order = json.declared_keys(text, ["sources"])?
  for name in order {
    let source = find_source(sources, name)?
    if source.path != f"sources/{name}" or !rx"^[0-9a-f]{40}$".matches(source.sha) {
      fail f"invalid identity for {name}"
    }
    let repository_ok = match source.raw.get("repository") ?? null {
      value is Str => rx"^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$".matches(value)
      else => false
    }
    if !repository_ok {
      fail f"invalid upstream repository for {name}"
    }
    if source.files.keys().len() == 0 {
      fail f"empty source inventory for {name}"
    }
    for {key: _, value: raw_digest} in source.files {
      let digest = match raw_digest {
        value is Str => value
        else => ""
      }
      if !rx"^[0-9a-f]{40}$".matches(digest) {
        fail f"invalid upstream file hashes for {name}"
      }
    }
  }
  Ok(Manifest(raw: data, sources:, order:))
}

proc find_source(sources: Map[Source], name: Str) -> Result[Source, Error] {
  match sources.get(name) {
    Ok(value) => Ok(value)
    Err(_) => { fail "unsupported or incomplete Pi vendor manifest" }
  }
}

proc first_eight(values: List[Str]) -> List[Str] {
  if values.len() <= 8 {
    values
  } else {
    values[0..8]
  }
}

proc check_source(source: Source, root: Path) -> Result[Unit, Error] {
  let folder = root / source.path
  if !common.is_dir(folder) {
    fail f"missing source directory: {folder}"
  }
  let base = folder.resolve()?
  let found = source_files(folder, source.name)?
  var actual: Map[Any] = {}
  for file in found {
    let relative = file.relative_to(base).display()
    actual = actual.set(relative, git_blob_sha(file.read_bytes()?)?)
  }
  let expected_names = common.sorted_strings(source.files.keys())
  let actual_names = common.sorted_strings(actual.keys())
  let missing = [name for name in expected_names if !(name in actual)]
  let extra = [name for name in actual_names if !(name in source.files)]
  let modified = [name for name in actual_names if name in source.files and common.field_text(source.files, name) != common.field_text(actual, name)]
  if missing.len() > 0 or extra.len() > 0 or modified.len() > 0 {
    let missing_text = first_eight(missing).join(separator: ", ")
    let extra_text = first_eight(extra).join(separator: ", ")
    let changed_text = first_eight(modified).join(separator: ", ")
    fail f"{source.name}: missing=[{missing_text}], extra=[{extra_text}], changed=[{changed_text}]"
  }
  print f"ok: {source.name} {actual.len()} files upstream={source.sha}"
  Ok()
}

## Check every snapshot named by a loaded manifest in its declared order.
export proc check_manifest(manifest: Manifest, root: Path) -> Result[Unit, Error] {
  for name in manifest.order {
    let source = find_source(manifest.sources, name)?
    check_source(source, root)?
  }
  Ok()
}

## Check every source snapshot in a raw manifest object.
export proc check(data: Any, root: Path) -> Result[Unit, Error] {
  let sources = parse_sources(data)?
  let manifest = Manifest(raw: object_mapping(data)?, sources:, order: common.sorted_strings(sources.keys()))
  check_manifest(manifest, root)
}

proc find_symlink(directory: Path) -> Result[Path?, Error] {
  for child in fs.children(directory)? |> sort-by { |child| child.name } |> collect() {
    let info = fs.stat(child.path, follow_symlinks: false)?
    if info.kind == "symlink" {
      return Ok(child.path)
    }
    if info.kind == "dir" {
      let nested = find_symlink(child.path)?
      if nested != null {
        return Ok(nested)
      }
    }
  }
  Ok(null)
}

proc materialize_manifest(manifest: Manifest, destination: Path, root: Path) -> Result[Unit, Error] {
  check_manifest(manifest, root)?
  for name in manifest.order {
    let source = find_source(manifest.sources, name)?
    let folder = root / source.path
    let symlink = find_symlink(folder.resolve()?)?
    if let found = symlink {
      fail f"symlink in upstream snapshot: {found}"
    }
    let output = destination / name
    output.mkdir(parents: true)?
    for relative in common.sorted_strings(source.files.keys()) {
      let origin = folder / relative
      let target = output / relative
      target.parent().mkdir(parents: true)?
      let info = fs.stat(origin, follow_symlinks: true)?
      let _ = fs.copy_file(origin, target, overwrite: true, mode: info.mode.bit_and(0o777))?
    }
  }
  Ok()
}

## Copy only manifest-listed, verified files into a clean build input tree.
export proc materialize(data: Any, destination: Path, root: Path) -> Result[Unit, Error] {
  let sources = parse_sources(data)?
  let manifest = Manifest(raw: object_mapping(data)?, sources:, order: common.sorted_strings(sources.keys()))
  materialize_manifest(manifest, destination, root)
}

## Materialize a loaded manifest in its declared source order.
export proc materialize_loaded(manifest: Manifest, destination: Path, root: Path) -> Result[Unit, Error] {
  materialize_manifest(manifest, destination, root)
}

## Run a command and return trimmed stdout, failing with its first three words and stderr.
export proc command(arguments: List[Str], cwd: Path? = null) -> Result[Str, Error] {
  let result = common.run_capture(arguments, cwd: cwd, timeout_ms: 60000)?
  if result.code != 0 {
    let count = if arguments.len() < 3 { arguments.len() } else { 3 }
    let shown = arguments[0..count].join(separator: " ")
    fail f"{shown} failed: {result.stderr.trim()}"
  }
  Ok(result.stdout.trim())
}

## Read the upstream repository field of a source.
export proc repository(source: Source) -> Result[Str, Error] {
  string_field(source.raw.get("repository") ?? null, "upstream repository")
}

proc pad_name(name: Str) -> Str {
  var text = name
  while text.count_chars() < 24 {
    text += " "
  }
  text
}

## Report the remote main revision of every upstream source.
export proc plan(manifest: Manifest) -> Result[List[Str], Error] {
  var lines: List[Str] = []
  for name in manifest.order {
    let source = find_source(manifest.sources, name)?
    let remote = f"https://github.com/{repository(source)?}.git"
    let current = command(["git", "ls-remote", remote, "refs/heads/main"])?
    let new_sha = if current == "" {
      "(missing branch)"
    } else {
      let fields = current.fields()
      fields[0]
    }
    lines += [f"{pad_name(name)} {source.sha} -> {new_sha}"]
  }
  lines += ["Pi CLI/SDK remain track-only; rebuild and vendor the full executable/dependency closure before activation."]
  Ok(lines)
}

type Backup = {destination: Path, backup: Path}

## An optional progress hook called at named update stages.
export type UpdateHook = proc(stage: Str, path: Str) -> Result[Unit, Error]

proc observe(hook: UpdateHook?, stage: Str, path: Str) -> Result[Unit, Error] {
  if let callback = hook {
    callback(stage, path)?
  }
  Ok()
}

proc rollback(backups: List[Backup], hook: UpdateHook? = null) -> Result[Unit, Error] {
  var index = backups.len()
  while index > 0 {
    index -= 1
    let item = backups[index]
    if common.exists(item.backup) {
      observe(hook, "rollback", item.destination.display())?
      if common.exists(item.destination) or common.lstat_exists(item.destination) {
        common.remove_path(item.destination)?
      }
      item.backup.rename(to: item.destination, overwrite: true)?
    }
  }
  Ok()
}

proc git_clone(remote: Str, ref: Str, checkout: Path) -> Result[Str, Error] {
  command(
    ["git", "clone", "--quiet", "--depth=1", "--filter=blob:none", "--branch", ref, remote, checkout.display()],
  )
}

proc safe_ref(ref: Str) -> Bool {
  if ref == "" or ref.starts_with("-") or ".." in ref {
    return false
  }
  if !rx"^[A-Za-z0-9._/-]+$".matches(ref) {
    return false
  }
  true
}

## Refresh every snapshot from its upstream repository and update the manifest.
export proc update(
  manifest: Manifest, refs: Map[Str], root: Path, manifest_path: Path? = null,
  hook: UpdateHook? = null,
) -> Result[Str, Error] {
  let state = command(["git", "status", "--porcelain", "--", "sources"], cwd: root)?
  if state != "" {
    fail "sources has uncommitted changes; refusing to overwrite them"
  }
  let path = manifest_path ?? root / "sources" / "upstreams.json"
  let original_text = path.read_text()?
  var node = ordered_json.parse(original_text)?
  var staged = manifest.raw
  let raw_sources = object_mapping(staged.get("sources") ?? null)?
  var staged_sources = raw_sources
  let temp_root = common.mkdtemp(".pi-update-", root / "sources")?
  defer { common.remove_path(temp_root)? }
  for name in manifest.order {
    let source = find_source(manifest.sources, name)?
    let remote = f"https://github.com/{repository(source)?}.git"
    let ref = if name in refs { refs.get(name) ?? "main" } else { "main" }
    if !safe_ref(ref) {
      fail f"unsafe ref: {ref}"
    }
    let checkout = temp_root / f"{name}-checkout"
    let _ = git_clone(remote, ref, checkout)?
    let upstream_sha = command(["git", "rev-parse", "HEAD"], cwd: checkout)?
    if !rx"^[0-9a-f]{40}$".matches(upstream_sha) {
      fail f"invalid upstream revision for {name}"
    }
    let output = temp_root / f"{name}-new"
    output.mkdir()?
    let upstream_files = source_files(checkout, name)?
    if upstream_files.len() == 0 {
      fail f"no source files for {name}"
    }
    let base = checkout.resolve()?
    var hashes: Map[Any] = {}
    for file in upstream_files {
      let relative = file.relative_to(base).display()
      let target = output / relative
      target.parent().mkdir(parents: true)?
      let info = fs.stat(file, follow_symlinks: true)?
      let _ = fs.copy_file(file, target, overwrite: true, mode: info.mode.bit_and(0o777))?
      hashes = hashes.set(relative, git_blob_sha(file.read_bytes()?)?)
    }
    let package_raw = common.read_json(output / "package.json")?
    let package = object_mapping(package_raw)?
    let version = match package.get("version") ?? null {
      value is Str => value
      else => { fail f"invalid version for {name}" }
    }
    var updated = match staged_sources.get(name) ?? null {
      value is Map[Any] => value
      else => { fail f"invalid source entry for {name}" }
    }
    updated = updated.set("sha", upstream_sha)
    updated = updated.set("ref", ref)
    updated = updated.set("version", version)
    updated = updated.set("files", hashes)
    staged_sources = staged_sources.set(name, updated)
    var fields: List[ordered_json.Field] = []
    for relative in common.sorted_strings(hashes.keys()) {
      let digest = common.field_text(hashes, relative)
      fields += [ordered_json.Field(key: relative, value: ordered_json.scalar(digest)?)]
    }
    node = ordered_json.set_path(node, ["sources", name, "sha"], ordered_json.scalar(upstream_sha)?)?
    node = ordered_json.set_path(node, ["sources", name, "ref"], ordered_json.scalar(ref)?)?
    node = ordered_json.set_path(node, ["sources", name, "version"], ordered_json.scalar(version)?)?
    node = ordered_json.set_path(node, ["sources", name, "files"], ordered_json.object_node(fields))?
  }
  staged = staged.set("sources", staged_sources)
  let proposed = temp_root / "upstreams.json.tmp"
  let text = ordered_json.render(node)? + "\n"
  proposed.write_atomic(text)?
  let backup_root = common.mkdtemp(".pi-backup-", root / "sources")?
  var backups: List[Backup] = []
  for name in manifest.order {
    let source = find_source(manifest.sources, name)?
    let destination = root / source.path
    let backup = backup_root / f"{name}-previous"
    backups += [Backup(destination:, backup:)]
    match destination.rename(to: backup, overwrite: true) {
      Ok(_) => {}
      Err(failure) => {
        rollback(backups, hook)?
        return Err(failure)
      }
    }
    match observe(hook, "backup", destination.display()) {
      Ok(_) => {}
      Err(failure) => {
        rollback(backups, hook)?
        return Err(failure)
      }
    }
    match (temp_root / f"{name}-new").rename(to: destination, overwrite: true) {
      Ok(_) => {}
      Err(failure) => {
        rollback(backups, hook)?
        return Err(failure)
      }
    }
    match observe(hook, "install", destination.display()) {
      Ok(_) => {}
      Err(failure) => {
        rollback(backups, hook)?
        return Err(failure)
      }
    }
  }
  match observe(hook, "verify", root.display()) {
    Ok(_) => {}
    Err(failure) => {
      rollback(backups, hook)?
      return Err(failure)
    }
  }
  let verify = match parse_sources(staged) {
    Ok(parsed) => check_manifest(Manifest(raw: staged, sources: parsed, order: manifest.order), root)
    Err(failure) => Err(failure)
  }
  match verify {
    Ok(_) => {}
    Err(failure) => {
      rollback(backups, hook)?
      return Err(failure)
    }
  }
  match observe(hook, "commit", path.display()) {
    Ok(_) => {}
    Err(failure) => {
      rollback(backups, hook)?
      return Err(failure)
    }
  }
  match proposed.rename(to: path, overwrite: true) {
    Ok(_) => {}
    Err(failure) => {
      rollback(backups, hook)?
      return Err(failure)
    }
  }
  match observe(hook, "after-commit", path.display()) {
    Ok(_) => {}
    Err(failure) => {
      common.remove_path(backup_root)?
      return Err(failure)
    }
  }
  common.remove_path(backup_root)?
  Ok("Source snapshots refreshed. NOT a runtime/SDK update; run /pi-update gates before integration.")
}
