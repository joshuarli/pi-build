##! Install the locked native toolchain under .work/toolchain.

use archive
use common
use fetch_lib
use locks

## A refused toolchain request that must end with its recorded exit status.
export error ToolchainError = Refused(message: Str, code: Int)

proc refusal(message: Str, code: Int) -> Error {
  ToolchainError.Refused(message:, code:)
}

proc require_item(source_lock: locks.SourcesLock, name: Str) -> Result[locks.Input, Error] {
  match locks.find_input(source_lock, name) {
    Ok(item) => Ok(item)
    Err(_) => Err(refusal(f"missing toolchain input {name} in sources.lock.json", 2))
  }
}

proc stamp_matches(stamp: Path, sha: Str) -> Bool {
  if !common.is_file(stamp) {
    return false
  }
  match stamp.read_text() {
    Ok(text) => common.trim_newlines(text) == sha
    Err(_) => false
  }
}

proc extract_archive(file: Path, directory: Path) -> Result[Unit, Error] {
  let _ = archive.extract(
    file, directory, .Tar, compression: .Auto, strip_components: 1,
    collision: .Replace, links: .Contained, special: .Refuse, modes: .Plain,
  )?
  Ok()
}

proc install_input(
  dest: Path, source_lock: locks.SourcesLock, name: Str,
) -> Result[Unit, Error] {
  let item = require_item(source_lock, name)?
  let download = dest / "download"
  download.mkdir(parents: true)?
  let tool = match item.extra.get("tool") ?? null {
    value is Str if value != "" => value
    else => { return Err(refusal(f"missing tool for {name} in sources.lock.json", 2)) }
  }
  let stamp = dest / f"{tool}.sha256"
  if stamp_matches(stamp, item.sha256) {
    return Ok()
  }
  let file = fetch_lib.ensure_input(item, download)?
  if tool == "node" {
    let directory = dest / "node"
    common.remove_path(directory)?
    directory.mkdir(parents: true)?
    extract_archive(file, directory)?
    let npm_stamp = dest / "npm.sha256"
    if common.exists(npm_stamp) or common.lstat_exists(npm_stamp) {
      npm_stamp.remove(missing_ok: true)?
    }
  } else if tool == "npm" {
    let directory = dest / "node" / "lib" / "node_modules" / "npm"
    common.remove_path(directory)?
    directory.mkdir(parents: true)?
    extract_archive(file, directory)?
  } else if tool == "jaq" {
    let directory = dest / "jaq"
    common.remove_path(directory)?
    directory.mkdir(parents: true)?
    let _ = fs.copy_file(file, directory / "jaq", overwrite: true)?
    (directory / "jaq").chmod(0o755)?
  } else {
    return Err(refusal(f"unsupported toolchain input {name} in sources.lock.json", 2))
  }
  stamp.write_atomic(item.sha256 + "\n")?
  Ok()
}

proc tool_names(bootstrap: Map[Any], target: Str, section: Str) -> Result[List[Str], Error] {
  let mapping = match bootstrap.get(section) ?? null {
    value is Map[Any] => value
    else => {
      var empty: Map[Any] = {}
      empty
    }
  }
  if !(target in mapping) {
    return Ok([])
  }
  match mapping.get(target) ?? null {
    value is List[Any] => Ok(common.strings(value))
    value is Str => if value == "" { Ok([]) } else { Ok([value]) }
    else => Ok([])
  }
}

proc require_names(names: List[Str], message: Str) -> Result[List[Str], Error] {
  if names.len() == 0 {
    return Err(refusal(message, 2))
  }
  Ok(names)
}

proc link_executables(dest: Path, tool: Str) -> Result[Unit, Error] {
  let directory = dest / tool
  let direct = directory / "jaq"
  let available = common.is_dir(directory) or common.is_executable(direct)
  if !available {
    return Ok()
  }
  var executables: List[Path] = []
  let bin = directory / "bin"
  if common.is_dir(bin) {
    for child in fs.children(bin)? |> sort-by { |child| child.name } |> collect() {
      executables += [child.path]
    }
  }
  if common.exists(direct) {
    executables += [direct]
  }
  let links = dest / "bin"
  links.mkdir(parents: true)?
  for executable in executables {
    let link = links / executable.name()
    if (link.is_symlink() ?? false) or common.exists(link) {
      link.remove(missing_ok: true)?
    }
    fs.symlink(executable, link)?
  }
  Ok()
}

proc run_toolchain(root: Path, target: Str, mode: Str) -> Result[Str, Error] {
  let sources = locks.load_sources(root / "sources.lock.json")?
  let bootstrap = locks.load_bootstrap(root / "bootstrap.lock.json")?
  if mode == "musl" {
    let dest = root / ".work" / "toolchain" / f"{target}-check"
    let names = require_names(
      tool_names(bootstrap, target, "musl_check")?,
      f"no musl check input for {target} in bootstrap.lock.json",
    )?
    (dest / "bin").mkdir(parents: true)?
    (dest / "download").mkdir(parents: true)?
    for name in names {
      install_input(dest, sources, name)?
    }
    return Ok((dest / "node" / "bin").display())
  }
  let dest = root / ".work" / "toolchain" / target
  let names = require_names(
    tool_names(bootstrap, target, "targets")?,
    f"no toolchain pins for {target} in bootstrap.lock.json",
  )?
  (dest / "bin").mkdir(parents: true)?
  (dest / "download").mkdir(parents: true)?
  for name in names {
    install_input(dest, sources, name)?
  }
  for tool in ["node", "jaq"] {
    link_executables(dest, tool)?
  }
  Ok((dest / "bin").display())
}

## Install the requested target toolchain and return the path to print.
export proc install(root: Path, target: Str, mode: Str) -> Result[Str, Error] {
  run_toolchain(root, target, mode)
}
