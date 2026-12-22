##! Bootstrap pins, lock agreement and tracked artifact hygiene.

use common
use hashing
use support

test bootstrap_locks_agree_on_runtime_revision { |ctx|
  let _ = ctx
  let root = support.repo_root()?
  let tasks_lock = (root / "bootstrap" / "buildlib-tasks.lock").read_text()?
  let xsht_lock = (root / "bootstrap" / "xsht-runtime.lock").read_text()?
  var revisions: Set[Str] = set.empty()
  var runtime_rows = 0
  var module_rows = 0
  var archive_rows = 0
  for line in tasks_lock.lines() {
    let fields = line.fields()
    if fields.len() == 5 {
      revisions = revisions.add(fields[4])
      runtime_rows += 1
    } else if fields.len() == 4 {
      assert fields[0] == "archive", line
      assert fields[1].starts_with("https://"), line
      assert hashing.is_sha256(fields[3]), line
      archive_rows += 1
    } else if fields.len() == 3 {
      assert fields[0] == "module", line
      assert fields[1].ends_with(".xsh"), line
      assert hashing.is_sha256(fields[2]), line
      module_rows += 1
    } else {
      test.fail(f"unexpected lock line: {line}")
    }
  }
  assert runtime_rows == 3, f"{runtime_rows}"
  assert archive_rows == 1, f"{archive_rows}"
  assert module_rows > 0, "no modules pinned"
  var xsht_rows = 0
  for line in xsht_lock.lines() {
    let fields = line.fields()
    assert fields.len() == 5, line
    revisions = revisions.add(fields[4])
    xsht_rows += 1
  }
  assert xsht_rows == 3, f"{xsht_rows}"
  assert revisions.to_list().len() == 1, "bootstrap locks disagree on the XSH runtime revision"
}

test python_bootstrap_and_packaging_inputs_are_gone { |ctx|
  let _ = ctx
  let root = support.repo_root()?
  for name in ["pyproject.toml", "uv.lock", "bootstrap/buildlib-run", "bootstrap/python.lock", ".github/workflows/python-mutation.yml", ".github/scripts/python_mutants_gate.py"] {
    assert !common.exists(root / name), f"{name} remains"
  }
  let sources = common.read_json(root / "sources.lock.json")?.require(Map[Any])?
  for item in common.field_list(sources, "inputs") {
    let entry = item.require(Map[Any])?
    assert common.field_text(entry, "tool") != "python", "python input remains"
    assert common.field_text(entry, "name") != "laputa-buildlib", "buildlib wheel input remains"
  }
  let bootstrap = common.read_json(root / "bootstrap.lock.json")?.require(Map[Any])?
  let tools = common.field_map(bootstrap, "tools")
  assert !("python" in tools), "bootstrap python tool pin remains"
  let target_pins = common.field_map(bootstrap, "targets")
  for {key: _, value: raw_names} in target_pins {
    for name in common.strings(raw_names) {
      assert !name.starts_with("python-"), f"python target input remains: {name}"
    }
  }
  let action_tools = common.read_json(root / ".github" / "tools.lock.json")?.require(Map[Any])?
  assert !("cpython" in common.field_map(action_tools, "tools")), "cpython action tool pin remains"
  let tasks = (root / "bootstrap" / "buildlib-tasks").read_text()?
  assert "buildlib_tasks_main" in tasks, "bootstrap entry"
  assert common.is_file(root / "bootstrap" / "buildlib-tasks"), "bootstrap file"
  assert common.is_file(root / "bootstrap" / "xsht"), "xsht bootstrap file"
}

test tracked_tree_has_no_python_controller_files { |ctx|
  let _ = ctx
  let root = support.repo_root()?
  let result = common.run_capture(["git", "ls-files"], cwd: root)?
  assert result.code == 0, result.stderr
  for line in result.stdout.lines() {
    assert !line.ends_with(".py"), f"tracked python file: {line}"
    assert line != "pyproject.toml", "tracked pyproject.toml"
    assert line != "uv.lock", "tracked uv.lock"
    assert line != "tools/build.sh", "tracked tools/build.sh"
    assert line != "tools/toolchain.sh", "tracked tools/toolchain.sh"
  }
}
