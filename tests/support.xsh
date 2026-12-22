##! Shared native-test helpers for the pi-build suite.

use archive
use archive_lib
use common
use hashing

## One captured command result.
export type RunResult = {code: Int, stdout: Str, stderr: Str}

## One record field mutation case.
export type FieldCase = {field: Str, value: Any}

## One raw tar fixture member.
export type TarEntry = {
  name: Str,
  kind: Str,
  mode: Int,
  linkname: Str,
  data: Bytes,
  uid: Int,
  gid: Int,
  uname: Str,
  gname: Str,
  mtime: Int,
}

## The repository root of the test run.
export proc repo_root() -> Result[Path, Error] {
  fs.cwd()?.resolve()
}

## A fresh scratch directory owned by a test.
export proc scratch(ctx: TestContext, name: Str) -> Result[Path, Error] {
  let directory = test.temp_dir(ctx, name: name)?
  let nonce = hash.sha256(random.bytes(16)?).hex()[0..8]
  let path = directory / nonce
  path.mkdir(parents: true)?
  Ok(path)
}

## Write a text file, creating parent directories.
export proc write_text(path: Path, text: Str) -> Result[Unit, Error] {
  path.parent().mkdir(parents: true)?
  path.write(text)?
  Ok(())
}

## Write an executable shell fixture.
export proc write_executable(path: Path, text: Str) -> Result[Unit, Error] {
  write_text(path, text)?
  path.chmod(0o755)?
  Ok(())
}

## Repeat text a fixed number of times.
export pure repeated(text: Str, count: Int) -> Str {
  var output = ""
  for _ in range(count) {
    output += text
  }
  output
}

## Build a one-entry JSON object map.
export pure map_one(key: Str, value: Any) -> Map[Any] {
  var result: Map[Any] = {}
  result = result.set(key, value)
  result
}

## Build a two-entry JSON object map.
export pure map_two(first_key: Str, first_value: Any, second_key: Str, second_value: Any) -> Map[Any] {
  var result: Map[Any] = {}
  result = result.set(first_key, first_value)
  result = result.set(second_key, second_value)
  result
}

## Decode a JSON object into a map.
export proc map_json(text: Str) -> Result[Map[Any], Error] {
  Ok(json.decode(text)?.require(Map[Any])?)
}

## Run `sh bootstrap/buildlib-tasks SCRIPT ARGS...` and capture its result.
export proc run_catalog(
  ctx: TestContext,
  script: Path,
  script_args: List[Str],
  cwd: Path,
) -> Result[RunResult, Error] {
  let _ = ctx
  let root = repo_root()?
  let bootstrap = root / "bootstrap" / "buildlib-tasks"
  let out = fs.tempfile()?
  let err = fs.tempfile()?
  let out_path = out.root.host_path()? / out.path
  let err_path = err.root.host_path()? / err.path
  var argv = ["sh", bootstrap.display(), script.display()]
  for arg in script_args {
    argv += [arg]
  }
  let plan = process.command_argv("sh", argv, cwd:, stdout: out_path, stderr: err_path)
  let status = process.run(plan)?
  let code = if status.exited() {
    status.exit_code()?
  } else if status.signaled() {
    128 + status.signal_number()?
  } else {
    127
  }
  Ok(RunResult(code:, stdout: out_path.read_text()?, stderr: err_path.read_text()?))
}

## Run a tool script in `tools/` and capture its result.
export proc run_tool(
  ctx: TestContext, script: Str, script_args: List[Str], cwd: Path,
) -> Result[RunResult, Error] {
  let root = repo_root()?
  run_catalog(ctx, root / "tools" / script, script_args, cwd)
}

## Run a tool script and return its exit status, stdout and stderr.
export proc run_tool_in(
  ctx: TestContext, script: Str, script_args: List[Str], cwd: Path,
) -> Result[RunResult, Error] {
  run_tool(ctx, script, script_args, cwd)
}

## Build a file tar fixture entry.
export proc file_entry(name: Str, data: Bytes) -> TarEntry {
  TarEntry(name:, kind: "file", mode: 0o644, linkname: "", data:, uid: 0, gid: 0, uname: "", gname: "", mtime: 0)
}

## Build a directory tar fixture entry.
export proc dir_entry(name: Str) -> TarEntry {
  TarEntry(name:, kind: "dir", mode: 0o755, linkname: "", data: bytes.from_text(""), uid: 0, gid: 0, uname: "", gname: "", mtime: 0)
}

## Build a symlink tar fixture entry.
export proc link_entry(name: Str, target: Str) -> TarEntry {
  TarEntry(name:, kind: "symlink", mode: 0o777, linkname: target, data: bytes.from_text(""), uid: 0, gid: 0, uname: "", gname: "", mtime: 0)
}

## Build a FIFO tar fixture entry.
export proc fifo_entry(name: Str) -> TarEntry {
  TarEntry(name:, kind: "fifo", mode: 0o644, linkname: "", data: bytes.from_text(""), uid: 0, gid: 0, uname: "", gname: "", mtime: 0)
}

proc ascii_field(text: Str, width: Int) -> Result[Bytes, Error] {
  let data = bytes.from_text(text)
  Ok(bytes.concat([data, bytes.zero(width - data.len())?]))
}

proc octal_field(value: Int, width: Int) -> Result[Bytes, Error] {
  var digits = ""
  var rest = value
  for _ in range(width - 1) {
    digits = f"{rest % 8}{digits}"
    rest = rest / 8
  }
  Ok(bytes.concat([bytes.from_text(digits), bytes.zero(1)?]))
}

pure type_flag(kind: Str) -> Str {
  if kind == "dir" { "5" } else if kind == "symlink" { "2" } else if kind == "fifo" { "6" } else if kind == "hardlink" { "1" } else { "0" }
}

proc tar_header(entry: TarEntry, size: Int) -> Result[Bytes, Error] {
  let flag = type_flag(entry.kind)
  let name = if entry.kind == "dir" and !entry.name.ends_with("/") { entry.name + "/" } else { entry.name }
  let before = bytes.concat([
    ascii_field(name, 100)?,
    octal_field(entry.mode, 8)?,
    octal_field(entry.uid, 8)?,
    octal_field(entry.gid, 8)?,
    octal_field(size, 12)?,
    octal_field(entry.mtime, 12)?,
  ])
  let after = bytes.concat([
    bytes.from_text(flag),
    ascii_field(entry.linkname, 100)?,
    bytes.from_text("ustar"),
    bytes.zero(1)?,
    bytes.from_text("00"),
    ascii_field(entry.uname, 32)?,
    ascii_field(entry.gname, 32)?,
    octal_field(0, 8)?,
    octal_field(0, 8)?,
    ascii_field("", 155)?,
    bytes.zero(512 - 265 - 32 - 32 - 8 - 8 - 155)?,
  ])
  var checksum = 256
  for part in [before, after] {
    for index in range(part.len()) {
      checksum += part.byte_at(index) ?? 0
    }
  }
  let field = bytes.concat([octal_field(checksum, 7)?, bytes.from_text(" ")])
  Ok(bytes.concat([before, field, after]))
}

## Write a tar fixture with explicit metadata and member order.
export proc write_tar_fixture(
  ctx: TestContext, destination: Path, entries: List[TarEntry], compression: archive.Compression,
) -> Result[Unit, Error] {
  let directory = scratch(ctx, "tar-fixture")?
  let tar = directory / "fixture.tar"
  tar.write("")?
  var offset = 0
  for entry in entries {
    let data = if entry.kind == "file" { entry.data } else { bytes.from_text("") }
    let blocks = tar_header(entry, data.len())?
    let _ = bytes.write_at(tar, offset, blocks)?
    offset += blocks.len()
    if data.len() > 0 {
      let _ = bytes.write_at(tar, offset, data)?
      let padding = (data.len() + 511) / 512 * 512 - data.len()
      if padding > 0 {
        let _ = bytes.write_at(tar, offset + data.len(), bytes.zero(padding)?)?
      }
      offset += data.len() + padding
    }
  }
  let end = offset + 1024
  bytes.resize(tar, end)?
  if (destination.is_symlink() ?? false) or (destination.exists() ?? false) {
    destination.remove(missing_ok: true)?
  }
  archive.compress(tar, destination, format: compression)?
  Ok()
}

## Archive a tree into an xz tar fixture.
export proc write_tree_tar_xz(
  ctx: TestContext, destination: Path, root: Path, entries: List[Path],
) -> Result[Unit, Error] {
  let _ = ctx
  if (destination.is_symlink() ?? false) or (destination.exists() ?? false) {
    destination.remove(missing_ok: true)?
  }
  let _ = archive.create(destination, root, entries, .Tar, compression: .Xz)?
  Ok()
}

## Compare two files byte for byte.
export proc files_equal(first: Path, second: Path) -> Bool {
  if !(first.is_file() ?? false) or !(second.is_file() ?? false) {
    return false
  }
  match first.read_bytes() {
    Ok(left) => match second.read_bytes() {
      Ok(right) => left == right
      Err(_) => false
    }
    Err(_) => false
  }
}

## Read a file's SHA-256 digest.
export proc digest(path: Path) -> Result[Str, Error] {
  hashing.sha256_file(path)
}
