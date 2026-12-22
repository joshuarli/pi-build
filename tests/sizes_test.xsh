##! Verified archive size reporting and comparison behavior.

use common
use hashing
use support

type ArtifactFixture = {path: Path, manifest_path: Path, manifest: Map[Any]}

type ManifestCase = {field: Str, value: Any, message: Str, name: Str}

const SIZES_USAGE = "usage: tools/sizes.xsh [-h] [--threshold THRESHOLD] profile [reference]"
const THRESHOLD_ERROR = "usage: tools/sizes.xsh [-h] [--threshold THRESHOLD] profile [reference]\ntools/sizes.xsh: error: threshold must be a finite nonnegative percentage\n"

proc fixture(
  ctx: TestContext, directory: Path, target: Str, profile: Str, packages: Map[Any], data: Bytes,
) -> Result[ArtifactFixture, Error] {
  directory.mkdir(parents: true)?
  let path = directory / f"pi-{profile}-1-{target}.tar.xz"
  support.write_tar_fixture(ctx, path, [
    support.file_entry("node_modules/pkg/file", data),
  ], .Xz)?
  var manifest: Map[Any] = {}
  manifest = manifest.set("schema_version", 1)
  manifest = manifest.set("target", target)
  manifest = manifest.set("profile", profile)
  manifest = manifest.set("product", f"pi-{profile}")
  manifest = manifest.set("version", "1")
  manifest = manifest.set("archive", path.name())
  manifest = manifest.set("bytes", fs.stat(path, follow_symlinks: true)?.size)
  manifest = manifest.set("sha256", hashing.sha256_file(path)?)
  manifest = manifest.set("packages", packages)
  let manifest_path = directory / (path.name()[0..path.name().count_chars() - 7] + ".manifest.json")
  common.write_json_sorted(manifest_path, manifest)?
  Ok(ArtifactFixture(path:, manifest_path:, manifest:))
}

proc run_sizes(ctx: TestContext, root: Path, arguments: List[Str]) -> Result[support.RunResult, Error] {
  root.mkdir(parents: true)?
  support.run_tool(ctx, "sizes.xsh", arguments, root)
}

proc rewrite(fixture: ArtifactFixture, manifest: Map[Any]) -> Result[Unit, Error] {
  common.write_json_sorted(fixture.manifest_path, manifest)
}

test missing_archive_manifest_and_unreadable_manifest_fail { |ctx|
  let root = support.scratch(ctx, "sizes-missing")?
  let empty = run_sizes(ctx, root, ["full"])?
  assert empty.code == 1, empty.stderr
  assert empty.stdout == "", empty.stdout
  assert empty.stderr == "sizes: no archives in dist/full\n", empty.stderr
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  artifact.manifest_path.remove()?
  let no_manifest = run_sizes(ctx, root, ["full"])?
  assert no_manifest.code == 1, no_manifest.stderr
  let expected_missing = f"sizes: cannot read dist/full/{artifact.manifest_path.name()}: {root}/dist/full/{artifact.manifest_path.name()}: No such file or directory (os error 2)\n"
  assert no_manifest.stderr == expected_missing, no_manifest.stderr
  artifact.manifest_path.write("{")?
  let unreadable = run_sizes(ctx, root, ["full"])?
  assert unreadable.code == 1, unreadable.stderr
  assert unreadable.stderr == f"sizes: cannot read dist/full/{artifact.manifest_path.name()}: unexpected end of file\n", unreadable.stderr
  rewrite(artifact, artifact.manifest)?
  artifact.path.remove()?
  let other = fixture(ctx, root / "dist/full", "other", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let missing_archive = run_sizes(ctx, root, ["full"])?
  assert missing_archive.code == 1, missing_archive.stderr
  assert missing_archive.stderr == f"sizes: missing archive: dist/full/{artifact.path.name()}\n", missing_archive.stderr
  let _ = other
}

test identity_and_archive_integrity_fail { |ctx|
  let root = support.scratch(ctx, "sizes-identity")?
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  for item in [
    {field: "target", value: "other"},
    {field: "profile", value: "headless-usr"},
  ] {
    rewrite(artifact, artifact.manifest.set(item.field, item.value))?
    let result = run_sizes(ctx, root, ["full"])?
    assert result.code == 1, result.stderr
    assert result.stderr == f"sizes: artifact identity mismatch: dist/full/{artifact.path.name()}\n", result.stderr
  }
  rewrite(artifact, artifact.manifest)?
  let data = artifact.path.read_bytes()?
  let last = data.byte_at(data.len() - 1) ?? 0
  let changed = bytes.concat([data.slice(0, data.len() - 1), bytes.from_ints([(last + 1) % 256])?])?
  artifact.path.write(changed)?
  let result = run_sizes(ctx, root, ["full"])?
  assert result.code == 1, result.stderr
  assert result.stderr == "sizes: archive digest or size mismatch\n", result.stderr
}

test pairs_threshold_and_packages { |ctx|
  let root = support.scratch(ctx, "sizes-pairs")?
  let reference = root / "reference"
  let candidate = root / "dist/full"
  let _ = fixture(ctx, reference, "target-a", "full", support.map_two("pkg", 100, "removed", 10), bytes.from_text("fixture"))?
  let artifact = fixture(ctx, candidate, "target-a", "full", support.map_two("pkg", 120, "new", 10), bytes.from_text("fixture"))?
  let size = artifact.manifest.get("bytes")?.require(Int)?
  let report = f"target-a compressed={size} -> {size} (+0) payload=110 -> 130 (+20)\n  new: 0 -> 10 (+10)\n  pkg: 100 -> 120 (+20)\n"
  let result = run_sizes(ctx, root, ["full", reference.display()])?
  assert result.code == 1, result.stderr
  assert result.stdout == report, result.stdout
  let relaxed = run_sizes(ctx, root, ["full", reference.display(), "--threshold", "30"])?
  assert relaxed.code == 0, relaxed.stderr
  assert relaxed.stdout == report, relaxed.stdout
  rewrite(artifact, artifact.manifest.set("packages", support.map_two("pkg", 100, "removed", 10)))?
  let same = run_sizes(ctx, root, ["full", reference.display()])?
  assert same.code == 0, same.stderr
  rewrite(artifact, artifact.manifest.set("packages", support.map_one("pkg", 1)))?
  let smaller = run_sizes(ctx, root, ["full", reference.display()])?
  assert smaller.code == 0, smaller.stderr
  assert smaller.stdout == f"target-a compressed={size} -> {size} (+0) payload=110 -> 1 (-109)\n", smaller.stdout
  let _ = fixture(ctx, reference, "target-b", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let mismatch = run_sizes(ctx, root, ["full", reference.display()])?
  assert mismatch.code == 1, mismatch.stderr
  assert mismatch.stderr == "sizes: target pairs mismatch: reference only=[target-b], candidate only=[]\n", mismatch.stderr
  let _ = fixture(ctx, candidate, "target-c", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let both_mismatch = run_sizes(ctx, root, ["full", reference.display()])?
  assert both_mismatch.code == 1, both_mismatch.stderr
  assert both_mismatch.stderr == "sizes: target pairs mismatch: reference only=[target-b], candidate only=[target-c]\n", both_mismatch.stderr
  let missing_path = root / "missing"
  let missing = run_sizes(ctx, root, ["full", missing_path.display()])?
  assert missing.code == 1, missing.stderr
  assert missing.stderr == f"sizes: no archives in {missing_path}\n", missing.stderr
}

test compressed_growth_fails_even_when_payload_is_equal { |ctx|
  let root = support.scratch(ctx, "sizes-growth")?
  let reference = root / "reference"
  let _ = fixture(ctx, reference, "target-a", "full", support.map_one("pkg", 100), bytes.from_text(support.repeated("a", 4096)))?
  var raw_values: List[Int] = []
  for _ in range(16) {
    for value in range(256) {
      raw_values += [value]
    }
  }
  let candidate = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_ints(raw_values)?)?
  let _ = candidate
  let result = run_sizes(ctx, root, ["full", reference.display()])?
  assert result.code == 1, result.stderr
  assert "payload=100 -> 100 (+0)" in result.stdout, result.stdout
}

test without_digest_still_verifies_size { |ctx|
  let root = support.scratch(ctx, "sizes-size-only")?
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let manifest = artifact.manifest.remove("sha256")
  rewrite(artifact, manifest)?
  let ok = run_sizes(ctx, root, ["full"])?
  assert ok.code == 0, ok.stderr
  rewrite(artifact, manifest.set("bytes", manifest.get("bytes")?.require(Int)? + 1))?
  let failed = run_sizes(ctx, root, ["full"])?
  assert failed.code == 1, failed.stderr
  assert failed.stderr == f"sizes: archive identity or size mismatch: dist/full/{artifact.path.name()}\n", failed.stderr
}

test exact_reports_and_threshold_boundary { |ctx|
  let root = support.scratch(ctx, "sizes-boundary")?
  let reference = root / "reference"
  let _ = fixture(ctx, reference, "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let candidate = fixture(ctx, root / "dist/full", "target-a", "full", support.map_two("pkg", 105, "new", 0), bytes.from_text("fixture"))?
  let size = candidate.manifest.get("bytes")?.require(Int)?
  let direct = run_sizes(ctx, root, ["full"])?
  assert direct.code == 0, direct.stderr
  assert direct.stdout == f"target-a compressed={size} payload=105\n", direct.stdout
  let report = f"target-a compressed={size} -> {size} (+0) payload=100 -> 105 (+5)\n  pkg: 100 -> 105 (+5)\n"
  let comparison = run_sizes(ctx, root, ["full", reference.display()])?
  assert comparison.code == 0, comparison.stderr
  assert comparison.stdout == report, comparison.stdout
  let strict = run_sizes(ctx, root, ["full", reference.display(), "--threshold", "4"])?
  assert strict.code == 1, strict.stderr
  assert strict.stdout == report, strict.stdout
  rewrite(candidate, candidate.manifest.set("packages", support.map_one("pkg", 99)))?
  let smaller = run_sizes(ctx, root, ["full", reference.display()])?
  assert smaller.code == 0, smaller.stderr
  assert smaller.stdout == f"target-a compressed={size} -> {size} (+0) payload=100 -> 99 (-1)\n", smaller.stdout
}

test exact_errors_and_pair_differences { |ctx|
  let root = support.scratch(ctx, "sizes-errors")?
  let empty = run_sizes(ctx, root, ["full"])?
  assert empty.code == 1, empty.stderr
  assert empty.stderr == "sizes: no archives in dist/full\n", empty.stderr
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let changed_name = artifact.manifest.set("archive", "wrong.tar.xz")
  rewrite(artifact, changed_name)?
  let mismatch = run_sizes(ctx, root, ["full"])?
  assert mismatch.code == 1, mismatch.stderr
  assert mismatch.stderr == f"sizes: artifact identity mismatch: dist/full/{artifact.path.name()}\n", mismatch.stderr
  rewrite(artifact, artifact.manifest)?
  let _ = fixture(ctx, root / "dist/full", "other", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let reference = root / "reference"
  let _ = fixture(ctx, reference, "target-b", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let pairs = run_sizes(ctx, root, ["full", reference.display()])?
  assert pairs.code == 1, pairs.stderr
  assert pairs.stderr == "sizes: target pairs mismatch: reference only=[target-b], candidate only=[other, target-a]\n", pairs.stderr
}

test manifest_validation { |ctx|
  let root = support.scratch(ctx, "sizes-manifest")?
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let cases: List[ManifestCase] = [
    {field: "target", value: "", message: "artifact identity mismatch", name: artifact.path.name()},
    {field: "target", value: 1, message: "artifact identity mismatch", name: artifact.path.name()},
    {field: "profile", value: "other", message: "artifact identity mismatch", name: artifact.path.name()},
    {field: "product", value: "other", message: "artifact identity mismatch", name: artifact.path.name()},
    {field: "version", value: "2", message: "artifact identity mismatch", name: artifact.path.name()},
    {field: "packages", value: [], message: "invalid package sizes", name: artifact.manifest_path.name()},
    {field: "packages", value: support.map_one("pkg", -1), message: "invalid package sizes", name: artifact.manifest_path.name()},
    {field: "packages", value: support.map_one("pkg", true), message: "invalid package sizes", name: artifact.manifest_path.name()},
    {field: "bytes", value: -1, message: "invalid archive size", name: artifact.manifest_path.name()},
    {field: "bytes", value: true, message: "invalid archive size", name: artifact.manifest_path.name()},
  ]
  for item in cases {
    rewrite(artifact, artifact.manifest.set(item.field, item.value))?
    let result = run_sizes(ctx, root, ["full"])?
    assert result.code == 1, f"{item.field}: {result.stderr}"
    assert result.stderr == f"sizes: {item.message}: dist/full/{item.name}\n", result.stderr
  }
  let without_digest = artifact.manifest.remove("sha256").set("schema_version", 2)
  rewrite(artifact, without_digest)?
  let result = run_sizes(ctx, root, ["full"])?
  assert result.code == 1, result.stderr
  assert result.stderr == f"sizes: archive identity or size mismatch: dist/full/{artifact.path.name()}\n", result.stderr
}

test invalid_thresholds { |ctx|
  let root = support.scratch(ctx, "sizes-threshold")?
  for threshold in ["-1", "nan", "inf"] {
    let result = run_sizes(ctx, root, ["--threshold", threshold, "full"])?
    assert result.code == 2, threshold
    assert result.stdout == "", result.stdout
    assert result.stderr == THRESHOLD_ERROR, result.stderr
  }
}

test digest_is_checked_and_xz_format_is_required { |ctx|
  let root = support.scratch(ctx, "sizes-digest")?
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  rewrite(artifact, artifact.manifest.set("sha256", support.repeated("0", 64)))?
  let digest = run_sizes(ctx, root, ["full"])?
  assert digest.code == 1, digest.stderr
  assert digest.stdout == "", digest.stdout
  assert digest.stderr == "sizes: archive digest or size mismatch\n", digest.stderr
  support.write_tar_fixture(ctx, artifact.path, [
    support.file_entry("file", bytes.from_text("")),
  ], .Gzip)?
  let gzip_manifest = artifact.manifest.remove("sha256").set("bytes", fs.stat(artifact.path, follow_symlinks: true)?.size)
  rewrite(artifact, gzip_manifest)?
  let gzip = run_sizes(ctx, root, ["full"])?
  assert gzip.code == 1, gzip.stderr
  assert gzip.stderr == "sizes: Corrupt: stream/file format not recognized\n", gzip.stderr
}

test duplicate_and_empty_target_identity { |ctx|
  let root = support.scratch(ctx, "sizes-duplicate")?
  let directory = root / "dist/full"
  let artifact = fixture(ctx, directory, "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let second = directory / "pi-full-2-target-a.tar.xz"
  second.write(artifact.path.read_bytes()?)?
  let second_manifest = directory / "pi-full-2-target-a.manifest.json"
  common.write_json_sorted(second_manifest, artifact.manifest.set("version", "2").set("archive", second.name()))?
  let duplicate = run_sizes(ctx, root, ["full"])?
  assert duplicate.code == 1, duplicate.stderr
  assert duplicate.stderr == "sizes: duplicate target: target-a\n", duplicate.stderr
  second.remove()?
  second_manifest.remove()?
  let empty = directory / "pi-full-1-.tar.xz"
  artifact.path.rename(to: empty)?
  artifact.manifest_path.remove()?
  let empty_manifest = directory / "pi-full-1-.manifest.json"
  common.write_json_sorted(empty_manifest, artifact.manifest.set("target", "").set("archive", empty.name()))?
  let empty_result = run_sizes(ctx, root, ["full"])?
  assert empty_result.code == 1, empty_result.stderr
  assert empty_result.stderr == f"sizes: artifact identity mismatch: dist/full/{empty.name()}\n", empty_result.stderr
}

test zero_size_and_threshold_errors { |ctx|
  let root = support.scratch(ctx, "sizes-zero")?
  let artifact = fixture(ctx, root / "dist/full", "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  rewrite(artifact, artifact.manifest.set("bytes", 0))?
  let result = run_sizes(ctx, root, ["full"])?
  assert result.code == 1, result.stderr
  assert result.stderr == "sizes: archive digest or size mismatch\n", result.stderr
  let threshold = run_sizes(ctx, root, ["full", "--threshold", "-1"])?
  assert threshold.code == 2, threshold.stderr
  assert threshold.stdout == "", threshold.stdout
  assert threshold.stderr == THRESHOLD_ERROR, threshold.stderr
}

test default_and_zero_threshold_and_multiple_targets { |ctx|
  let root = support.scratch(ctx, "sizes-defaults")?
  let reference = root / "reference"
  let candidate = root / "dist/full"
  let _ = fixture(ctx, reference, "target-a", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let _ = fixture(ctx, candidate, "target-a", "full", support.map_one("pkg", 106), bytes.from_text("fixture"))?
  assert (run_sizes(ctx, root, ["full", reference.display()])?).code == 1, "default threshold"
  assert (run_sizes(ctx, root, ["full", reference.display(), "--threshold", "0"])?).code == 1, "zero threshold"
  let _ = fixture(ctx, reference, "target-b", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let _ = fixture(ctx, candidate, "target-b", "full", support.map_one("pkg", 100), bytes.from_text("fixture"))?
  let result = run_sizes(ctx, root, ["full", reference.display()])?
  assert result.code == 1, result.stderr
  assert "target-a compressed=" in result.stdout, result.stdout
  assert "target-b compressed=" in result.stdout, result.stdout
}
