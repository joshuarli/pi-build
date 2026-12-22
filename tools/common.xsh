##! Shared paths, JSON, process and string helpers for the build tools.

use archive
use hashing
use python_json

## The message printed when an owned run is interrupted.
export const INTERRUPTED = "pi-build: interrupted. Retry to start a fresh run with the pinned inputs."

## One captured command status.
export type RunStatus = {code: Int, stdout: Str, stderr: Str}

## Resolve the repository root from the entry script or the current directory.
export proc root() [fs, process, error] -> Result[Path, Error] {
  match process.script_path() {
    Ok(script) => {
      let resolved = script.resolve()?
      let parent = resolved.parent()
      if parent.name() == "tools" {
        Ok(parent.parent())
      } else {
        Ok(parent)
      }
    }
    Err(_) => fs.cwd()
  }
}

## True when the path exists after following a final symlink.
export proc exists(path: Path) -> Bool {
  path.exists() ?? false
}

## True when the path exists without following a final symlink.
export proc lstat_exists(path: Path) -> Bool {
  match fs.stat(path, follow_symlinks: false) {
    Ok(_) => true
    Err(_) => false
  }
}

## True when the path is a regular file after following a final symlink.
export proc is_file(path: Path) -> Bool {
  match fs.stat(path, follow_symlinks: true) {
    Ok(info) => info.kind == "file"
    Err(_) => false
  }
}

## True when the path is a directory after following a final symlink.
export proc is_dir(path: Path) -> Bool {
  match fs.stat(path, follow_symlinks: true) {
    Ok(info) => info.kind == "dir"
    Err(_) => false
  }
}

## True when the path is a symlink.
export proc is_symlink(path: Path) -> Bool {
  path.is_symlink() ?? false
}

## True when the path is an executable regular file.
export proc is_executable(path: Path) -> Bool {
  match fs.stat(path, follow_symlinks: true) {
    Ok(info) => info.kind == "file" and info.mode.bit_and(0o111) != 0
    Err(_) => false
  }
}

## Create a directory and its missing parents.
export proc ensure_dir(path: Path) -> Result[Unit, Error] {
  if !is_dir(path) {
    path.mkdir(parents: true)?
  }
  Ok(())
}

## Remove a file or directory tree when it exists.
export proc remove_path(path: Path) -> Result[Unit, Error] {
  if exists(path) or lstat_exists(path) {
    path.remove(missing_ok: true)?
  }
  Ok(())
}

## Resolve a path that may not exist: symlinks are followed in the part that does.
export proc resolve_loose(input: Path) [fs, error] -> Result[Path, Error] {
  if let Ok(found) = input.resolve() {
    return Ok(found)
  }
  let absolute = path.absolute(input)?
  var pending: List[Str] = []
  var current = absolute
  while true {
    if let Ok(resolved) = current.resolve() {
      var result = resolved
      var index = pending.len()
      while index > 0 {
        index -= 1
        let part = pending[index]
        if part == ".." {
          result = result.parent()
        } else if part != "." and part != "" {
          result = result / part
        }
      }
      return Ok(result)
    }
    let parent = current.parent()
    if parent == current {
      return Ok(absolute)
    }
    pending += [current.name()]
    current = parent
  }
  Ok(absolute)
}

## True when `candidate` lies at or below `base`, lexically after resolution.
export pure path_within(candidate: Path, base: Path) -> Bool {
  let left = candidate.display()
  let right = base.display()
  left == right or left.starts_with(right + "/")
}

## Read JSON text with a diagnostic naming the path.
export proc decode_json_text(text: Str) -> Result[Any, Error] {
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(failure) => Err(error.failure(failure.message))
  }
}

## Read and decode one JSON document.
export proc read_json(path: Path) -> Result[Any, Error] {
  let text = match path.read_text() {
    Ok(value) => value
    Err(failure) => { fail f"cannot read {path}: {failure.message}" }
  }
  match decode_json_text(text) {
    Ok(value) => Ok(value)
    Err(failure) => { fail f"cannot read {path}: {failure.message}" }
  }
}

## Write JSON with sorted keys, two-space indentation and a trailing newline.
export proc write_json_sorted(path: Path, value: Any) -> Result[Unit, Error] {
  let rendered = python_json.render(value)?
  path.parent().mkdir(parents: true)?
  path.write_atomic(rendered + "\n")?
  Ok(())
}

## Read a field from a JSON object with a fallback for absent keys.
export pure field(map: Map[Any], key: Str, fallback: Any = null) -> Any {
  if key in map {
    map.get(key) ?? fallback
  } else {
    fallback
  }
}

## Read a string field from a JSON object.
export pure field_text(map: Map[Any], key: Str, fallback: Str = "") -> Str {
  match field(map, key) {
    value is Str => value
    else => fallback
  }
}

## Read an object field from a JSON object, or an empty object.
export pure field_map(map: Map[Any], key: Str) -> Map[Any] {
  match field(map, key) {
    value is Map[Any] => value
    else => {
      var empty: Map[Any] = {}
      empty
    }
  }
}

## Read a list field from a JSON object, or an empty list.
export pure field_list(map: Map[Any], key: Str) -> List[Any] {
  match field(map, key) {
    value is List[Any] => value
    else => []
  }
}

## Keep the string items of a JSON list.
export pure strings(value: Any) -> List[Str] {
  match value {
    items is List[Any] => {
      var result: List[Str] = []
      for item in items {
        if item is Str {
          result += [item]
        }
      }
      result
    }
    else => []
  }
}

## Read a string list field from a JSON object.
export pure field_strings(map: Map[Any], key: Str) -> List[Str] {
  strings(field(map, key))
}

## Remove duplicate strings while keeping the first occurrence.
export pure dedupe(values: List[Str]) -> List[Str] {
  var seen: Set[Str] = set.empty()
  var result: List[Str] = []
  for value in values {
    if !(value in seen) {
      seen = seen.add(value)
      result += [value]
    }
  }
  result
}

## Sort strings.
export pure sorted_strings(values: List[Str]) -> List[Str] {
  values |> sort |> collect()
}

## Join names for a diagnostic, or say that there are none.
export pure listed(values: List[Str]) -> Str {
  if values.len() == 0 { "none" } else { values.join(separator: ", ") }
}

## Compare two JSON values structurally.
export pure json_same(left: Any, right: Any) -> Bool {
  (json.encode(left) ?? "!") == (json.encode(right) ?? "?")
}

## Read every environment variable into a raw-byte map.
export proc current_environment() [env, error] -> Result[Map[Bytes], Error] {
  var kept: Map[Bytes] = {}
  for entry in env.entries()? {
    kept = kept.set(entry.name.utf8()?, entry.value)
  }
  Ok(kept)
}

## Add or replace a UTF-8 variable in a raw-byte environment map.
export pure environment_set(environment: Map[Bytes], name: Str, value: Str) -> Map[Bytes] {
  environment.set(name, bytes.from_text(value))
}

## Read a UTF-8 environment variable from a raw-byte map.
export pure environment_text(environment: Map[Bytes], name: Str, fallback: Str = "") -> Str {
  if name in environment {
    let value = environment.get(name) ?? bytes.from_text("")
    match value.utf8() {
      Ok(text) => text
      Err(_) => fallback
    }
  } else {
    fallback
  }
}

proc status_code(status: Status) -> Result[Int, Error] {
  if status.exited() or status.signaled() {
    return Ok(status.shell_code()?)
  }
  Err(error.failure("command could not be started"))
}

proc wait_child(child: ProcessHandle, timeout_ms: Int?) -> Result[Status, Error] {
  if let limit = timeout_ms {
    let started = time.monotonic()?
    loop {
      let done = process.wait_timeout([child], 50ms)?
      if let completed = done {
        return Ok(completed.status)
      }
      let elapsed_ms = (time.monotonic()? - started) / 1000000
      if elapsed_ms >= limit {
        let _ = child.cancel(signal: "TERM", kill_after: 100ms)
        return Err(error.failure(f"command timed out after {limit} ms"))
      }
    }
  }
  loop {
    let done = process.wait_timeout([child], 200ms)?
    if let completed = done {
      return Ok(completed.status)
    }
  }
  Err(error.failure("command wait ended unexpectedly"))
}

proc capture_plan(words: List[Str], cwd: Path, env_map: Map[Bytes]?, out: Path, err: Path) -> Command {
  if let environment = env_map {
    process.command_argv(
      words[0], words, cwd:, env: environment, env_clear: true,
      stdout: out, stderr: err, new_session: true,
    )
  } else {
    process.command_argv(words[0], words, cwd:, stdout: out, stderr: err, new_session: true)
  }
}

proc stdout_plan(words: List[Str], cwd: Path, env_map: Map[Bytes]?, out: Path) -> Command {
  if let environment = env_map {
    process.command_argv(
      words[0], words, cwd:, env: environment, env_clear: true,
      stdout: out, new_session: true,
    )
  } else {
    process.command_argv(words[0], words, cwd:, stdout: out, new_session: true)
  }
}

proc inherit_plan(words: List[Str], cwd: Path, env_map: Map[Bytes]?, input: Path?) -> Command {
  if let source = input {
    if let environment = env_map {
      process.command_argv(
        words[0], words, cwd:, env: environment, env_clear: true, stdin: source, new_session: true,
      )
    } else {
      process.command_argv(words[0], words, cwd:, stdin: source, new_session: true)
    }
  } else if let environment = env_map {
    process.command_argv(words[0], words, cwd:, env: environment, env_clear: true, new_session: true)
  } else {
    process.command_argv(words[0], words, cwd:, new_session: true)
  }
}

## Run a command, capturing stdout and stderr and returning its status.
export proc run_capture(
  command: List[Str],
  cwd: Path? = null,
  env_map: Map[Bytes]? = null,
  timeout_ms: Int? = null,
) -> Result[RunStatus, Error] {
  let words = command
  let out_file = fs.tempfile()?
  let err_file = fs.tempfile()?
  let out_path = out_file.root.host_path()? / out_file.path
  let err_path = err_file.root.host_path()? / err_file.path
  let plan = capture_plan(words, cwd ?? Path("."), env_map, out_path, err_path)
  let child = spawn plan ?
  let status = wait_child(child, timeout_ms)?
  let code = status_code(status)?
  Ok(RunStatus(
    code: code,
    stdout: out_path.read_bytes()?.decode_lossy(),
    stderr: err_path.read_bytes()?.decode_lossy(),
  ))
}

## Run a command capturing stdout while its stderr stays on the caller's stderr.
export proc run_stdout(
  command: List[Str],
  cwd: Path? = null,
  env_map: Map[Bytes]? = null,
  timeout_ms: Int? = null,
) -> Result[RunStatus, Error] {
  let words = command
  let out_file = fs.tempfile()?
  let out_path = out_file.root.host_path()? / out_file.path
  let plan = stdout_plan(words, cwd ?? Path("."), env_map, out_path)
  let child = spawn plan ?
  let status = wait_child(child, timeout_ms)?
  let code = status_code(status)?
  Ok(RunStatus(code:, stdout: out_path.read_bytes()?.decode_lossy(), stderr: ""))
}

## Run a command with inherited output.
export proc run_inherited(
  command: List[Str],
  cwd: Path? = null,
  env_map: Map[Bytes]? = null,
  stdin: Path? = null,
  timeout_ms: Int? = null,
) -> Result[Int, Error] {
  let words = command
  let plan = inherit_plan(words, cwd ?? Path("."), env_map, stdin)
  let child = spawn plan ?
  let status = wait_child(child, timeout_ms)?
  status_code(status)
}

## Create a scratch directory under `parent` with `prefix` and a random suffix.
export proc mkdtemp(prefix: Str, parent: Path) [fs, env, error] -> Result[Path, Error] {
  parent.mkdir(parents: true)?
  var attempt = 0
  while attempt < 100 {
    let nonce = hash.sha256(random.bytes(16)?).hex()[0..12]
    let candidate = parent / f"{prefix}{nonce}"
    match candidate.mkdir() {
      Ok(_) => { return Ok(candidate) }
      Err(failure) if failure.errno == 17 => {}
      Err(failure) => { return Err(failure) }
    }
    attempt += 1
  }
  Err(error.failure("could not create a temporary directory"))
}

## Trim only trailing newline bytes, as a shell command substitution does.
export proc trim_newlines(value: Str) -> Str {
  var text = value
  while text.ends_with("\n") {
    text = text[0..text.count_chars() - 1]
  }
  text
}

## Record a handled signal for the deferred re-raise; a repeat kills this process at once.
export proc record_signal(marker: Path, signal: Str) [fs, process, error] -> Result[Unit, Error] {
  if marker.exists()? {
    process.set_signal_action(signal, "default")?
    unix.exec(process.command_argv("kill", ["kill", "-s", signal, f"{process.current_pid()?}"]))
  }
  marker.write(signal)?
  Ok(())
}

## Print the interruption note and end this process by the recorded signal.
export proc reraise(marker: Path) [fs, process, error] -> Result[Unit, Error] {
  if !(marker.exists() ?? false) {
    return Ok()
  }
  let signal = marker.read_text()?
  marker.remove()?
  eprint $INTERRUPTED
  process.set_signal_action(signal, "default")?
  unix.exec(process.command_argv("kill", ["kill", "-s", signal, f"{process.current_pid()?}"]))
}
