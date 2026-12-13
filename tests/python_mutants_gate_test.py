import importlib.util
from pathlib import Path


def test_actions_lock_selects_no_python_mutants() -> None:
    script = Path(__file__).resolve().parents[1] / ".github/scripts/python_mutants_gate.py"
    spec = importlib.util.spec_from_file_location("python_mutants_gate", script)
    assert spec is not None and spec.loader is not None
    gate = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gate)
    lock = ".github/workflows/actions.lock"

    assert gate.select({lock: "A"}) == set()
    assert gate.select({lock: "M", "tools/archive.py": "M"}) == {"archive"}
    assert gate.select({lock: "A", ".github/workflows/python-mutation.yml": "M"}) == set(gate.TESTS)
