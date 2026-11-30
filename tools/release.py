"""Merge per-target build provenance into one release asset set.

Usage: python3 -I tools/release.py ASSET_DIR PROVENANCE...
Writes ASSET_DIR/provenance.json and ASSET_DIR/SHA256SUMS, which covers every
other file in ASSET_DIR. Every archive and manifest the provenance names must
already be in ASSET_DIR with the recorded digest and size.
"""
import json
import sys
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import TypedDict, TypeGuard

from buildlib.hashing import sha256_file
from buildlib.release import write_sha256sums
from buildlib.targets import TRIPLES as TARGETS

SHARED = ("schema", "builder_revision", "profile", "product", "version", "sources_sha256", "components")


digest = sha256_file


class TargetRecord(TypedDict):
    target: str
    profile: str
    archive: str
    sha256: str
    bytes: int


class Release(TypedDict):
    schema: object
    builder_revision: str
    profile: str
    product: str
    version: str
    sources_sha256: object
    components: object
    targets: dict[str, TargetRecord]
    inputs: dict[str, object]


def is_object_mapping(value: object) -> TypeGuard[dict[str, object]]:
    return isinstance(value, dict) and all(isinstance(key, str) for key in value)


def object_mapping(value: object) -> dict[str, object]:
    if not is_object_mapping(value):
        raise ValueError("expected JSON object")
    return value


def is_target_record(record: dict[str, object]) -> TypeGuard[TargetRecord]:
    return (set(record) == {"target", "profile", "archive", "sha256", "bytes"}
            and isinstance(record["target"], str) and isinstance(record["profile"], str)
            and isinstance(record["archive"], str) and isinstance(record["sha256"], str)
            and type(record["bytes"]) is int)


def merge(assets: Path, parts: Sequence[Mapping[str, object]]) -> Release:
    if not parts:
        raise ValueError("no provenance inputs")
    first = parts[0]
    schema = first.get("schema")
    if schema != 1:
        raise ValueError("unsupported provenance schema")
    revision, profile, product, version = (first.get("builder_revision"), first.get("profile"), first.get("product"), first.get("version"))
    if not isinstance(revision, str) or not isinstance(profile, str) or not isinstance(product, str) or not isinstance(version, str):
        raise TypeError("invalid provenance identity")
    merged: Release = {
        "schema": schema, "builder_revision": revision, "profile": profile, "product": product, "version": version,
        "sources_sha256": first.get("sources_sha256"), "components": first.get("components"),
        "targets": {}, "inputs": {},
    }
    for part in parts:
        for key in SHARED:
            if part.get(key) != merged[key]:
                raise ValueError(f"provenance {key} differs between targets")
        for target, raw_record in object_mapping(part["targets"]).items():
            if target in merged["targets"]:
                raise ValueError(f"duplicate target {target}")
            record = object_mapping(raw_record)
            if not is_target_record(record) or record["target"] != target or record["profile"] != merged["profile"]:
                raise ValueError(f"invalid target record {target}")
            archive_name = record["archive"]
            stem = f"{merged['product']}-{merged['version']}-{target}"
            if record["archive"] != f"{stem}.tar.xz":
                raise ValueError(f"unexpected archive name for {target}")
            archive = assets / archive_name
            if not archive.is_file() or archive.is_symlink():
                raise ValueError(f"missing archive {record['archive']}")
            if archive.stat().st_size != record["bytes"] or digest(archive) != record["sha256"]:
                raise ValueError(f"archive digest or size mismatch for {target}")
            manifest_file = assets / f"{stem}.manifest.json"
            if not manifest_file.is_file() or manifest_file.is_symlink():
                raise ValueError(f"missing manifest {manifest_file.name}")
            manifest = object_mapping(json.loads(manifest_file.read_text()))
            if (manifest["sha256"], manifest["source_revision"]) != (record["sha256"], merged["builder_revision"]):
                raise ValueError(f"manifest differs from provenance for {target}")
            merged["targets"][target] = record
            merged["inputs"][target] = object_mapping(part["inputs"])[target]
    if sorted(merged["targets"]) != sorted(TARGETS):
        raise ValueError(f"release requires targets {', '.join(TARGETS)}")
    return merged


def write(assets: Path, merged: Release) -> None:
    (assets / "provenance.json").write_text(json.dumps(merged, indent=2, sort_keys=True) + "\n")
    write_sha256sums(assets)


def main(argv: list[str]) -> int:
    if len(argv) < 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    assets = Path(argv[1])
    parts = [object_mapping(json.loads(Path(path).read_text())) for path in argv[2:]]
    write(assets, merge(assets, parts))
    print(f"ok: release provenance {digest(assets / 'provenance.json')}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
