##! Fetch and package normalization tool behavior.

use archive
use common
use fetch_lib
use hashing
use locks
use pack_lib
use support

proc local_download(url: Str, limit: Int?, dest: Path, timeout: Duration) -> Result[Unit, Error] {
  let _ = url
  let _ = limit
  let _ = timeout
  let source = dest.parent() / "download-source"
  let data = source.read_bytes()?
  dest.write(data)?
  Ok()
}

proc fetch_item(name: Str, url: Str, sha: Str, size: Int?) -> locks.Input {
  locks.Input(
    name:, version: "1", sha256: sha, urls: [url], size:, role: null, target: null,
    license: null, purpose: null, extra: {},
  )
}

test fetch_reuses_verified_inputs_in_requested_order { |ctx|
  let root = support.scratch(ctx, "fetch-order")?
  let destination = root / "cache"
  destination.mkdir(parents: true)?
  let lock_path = root / "sources.lock.json"
  var entries: List[Any] = []
  var cached: Map[Any] = {}
  for item in [
    {name: "first", contents: bytes.from_text("fixture one")},
    {name: "second", contents: bytes.from_text("fixture two")},
  ] {
    let path = destination / f"{item.name}.datX"
    path.write(item.contents)?
    cached = cached.set(item.name, path)
    var entry: Map[Any] = {}
    entry = entry.set("name", item.name)
    entry = entry.set("version", "1")
    entry = entry.set("size", item.contents.len())
    entry = entry.set("sha256", hashing.sha256_file(path)?)
    entry = entry.set("url", f"https://example.invalid/pin/{path.name()}/")
    entries += [entry]
  }
  var document: Map[Any] = {}
  document = document.set("schema_version", 1)
  document = document.set("inputs", entries)
  common.write_json_sorted(lock_path, document)?
  let first = cached.get("first")?.require(Path)?
  let second = cached.get("second")?.require(Path)?
  let before_first = fs.stat(first)?.mtime_ns
  let before_second = fs.stat(second)?.mtime_ns
  let repo = support.repo_root()?
  let result = support.run_tool(ctx, "fetch.xsh", [lock_path.display(), destination.display(), "second", "first"], repo)?
  assert result.code == 0, result.stderr
  assert result.stdout.lines() == [second.display(), first.display()], result.stdout
  assert fs.stat(first)?.mtime_ns == before_first, "first mtime changed"
  assert fs.stat(second)?.mtime_ns == before_second, "second mtime changed"
  let source = locks.load_sources(lock_path)?
  let item = locks.find_input(source, "first")?
  first.write(bytes.from_text("corrupt"))?
  let download_source = destination / "download-source"
  download_source.write(bytes.from_text("fixture one"))?
  let _ = fetch_lib.fetch_into(item, first, local_download, 120s)?
  assert first.read_bytes()? == bytes.from_text("fixture one"), "corrupt cache was not replaced"
}

test fetch_with_no_names_creates_the_requested_cache { |ctx|
  let root = support.scratch(ctx, "fetch-empty")?
  let destination = root / "new" / "cache"
  let lock_path = root / "sources.lock.json"
  common.write_json_sorted(lock_path, support.map_two("schema_version", 1, "inputs", []))?
  let repo = support.repo_root()?
  let result = support.run_tool(ctx, "fetch.xsh", [lock_path.display(), destination.display()], repo)?
  assert result.code == 0, result.stderr
  assert result.stdout == "", result.stdout
  assert common.is_dir(destination), "destination missing"
  let children = fs.children(destination)? |> collect()
  assert children.len() == 0, "destination not empty"
}

test fetch_requires_a_lock_and_destination { |ctx|
  let repo = support.repo_root()?
  for arguments in [[], ["unused.lock"]] {
    let result = support.run_tool(ctx, "fetch.xsh", arguments, repo)?
    let shown = arguments.join(separator: " ")
    assert result.code == 2, f"{shown}: {result.stderr}"
    assert result.stdout == "", result.stdout
    assert result.stderr.starts_with("usage: tools/fetch.xsh SOURCES_LOCK DOWNLOAD_DIR [INPUT ...]\n"), result.stderr
  }
}

test fetch_rejects_wrong_digest_and_size { |ctx|
  let root = support.scratch(ctx, "fetch-pin")?
  let destination = root / "cache"
  destination.mkdir(parents: true)?
  let download_source = destination / "download-source"
  let sha_abc = hash.sha256(bytes.from_text("abc")).hex()
  let sha_abd = hash.sha256(bytes.from_text("abd")).hex()
  download_source.write(bytes.from_text("abcd"))?
  let too_many = fetch_item("too-many", "https://example.invalid/one", support.repeated("0", 64), 3)
  match fetch_lib.fetch_into(too_many, destination / "one.bin", local_download, 120s) {
    Ok(_) => test.fail("oversized download accepted")
    Err(failure) => assert failure.message == "too-many: no URL served the pinned bytes: too-many: https://example.invalid/one served more than the pinned 3 bytes", failure.message
  }
  assert !common.exists(destination / "one.bin"), "oversized file published"
  download_source.write(bytes.from_text("abc"))?
  let wrong_digest = fetch_item("wrong-digest", "https://example.invalid/two", sha_abd, 3)
  match fetch_lib.fetch_into(wrong_digest, destination / "two.bin", local_download, 120s) {
    Ok(_) => test.fail("wrong digest accepted")
    Err(failure) => assert failure.message == f"wrong-digest: no URL served the pinned bytes: wrong-digest: https://example.invalid/two served sha256 {sha_abc}, pinned {sha_abd}", failure.message
  }
  assert !common.exists(destination / "two.bin"), "wrong digest file published"
  let good_item = fetch_item("good", "https://example.invalid/good", sha_abc, 3)
  let published = fetch_lib.fetch_into(good_item, destination / "good.bin", local_download, 120s)?
  assert published.display() == (destination / "good.bin").display(), "published path"
  assert published.read_bytes()? == bytes.from_text("abc"), "published bytes"
}

test pack_normalizes_metadata_and_order_without_changing_contents { |ctx|
  let root = support.scratch(ctx, "pack-normalize")?
  let payload = bytes.from_text("export default 1\n")
  var first_entries: List[support.TarEntry] = [
    {...support.file_entry("pkg/file.js", payload), uid: 101, gid: 101, uname: "builder-1", gname: "builder-1", mtime: 1001},
    {...support.dir_entry("pkg"), uid: 101, gid: 101, uname: "builder-1", gname: "builder-1", mtime: 1001},
    {...support.link_entry("pkg/alias.js", "file.js"), uid: 101, gid: 101, uname: "builder-1", gname: "builder-1", mtime: 1001},
    {...support.link_entry("pkg/missing.js", "absent.js"), uid: 101, gid: 101, uname: "builder-1", gname: "builder-1", mtime: 1001},
  ]
  var second_entries: List[support.TarEntry] = []
  for entry in [first_entries[3], first_entries[2], first_entries[1], first_entries[0]] {
    second_entries += [{...entry, uid: 102, gid: 102, uname: "builder-2", gname: "builder-2", mtime: 1002}]
  }
  let input1 = root / "input-1.tgz"
  let input2 = root / "input-2.tgz"
  support.write_tar_fixture(ctx, input1, first_entries, .Gzip)?
  support.write_tar_fixture(ctx, input2, second_entries, .Gzip)?
  let output1 = root / "output-1.tgz"
  let output2 = root / "output-2.tgz"
  let repo = support.repo_root()?
  let cli_result = support.run_tool(ctx, "pack.xsh", [input1.display(), output1.display()], repo)?
  assert cli_result.code == 0, cli_result.stderr
  let _ = pack_lib.pack(input2, output2)?
  assert output1.read_bytes()? == output2.read_bytes()?, "normalized outputs differ"
  let entries = archive.list(output1, .Tar, compression: .Gzip)? |> collect()
  let expected = [
    {name: "pkg", kind: "dir", mode: 0o755, linkname: ""},
    {name: "pkg/alias.js", kind: "symlink", mode: 0o777, linkname: "file.js"},
    {name: "pkg/file.js", kind: "file", mode: 0o644, linkname: ""},
    {name: "pkg/missing.js", kind: "symlink", mode: 0o777, linkname: "absent.js"},
  ]
  assert entries.len() == expected.len(), f"{entries.len()}"
  let raw = archive.decompress_bytes(output1, format: .Gzip)?
  var offset = 0
  for index in range(entries.len()) {
    let entry = entries[index]
    var name = entry.path.bytes().utf8()?
    let directory = match entry.kind {
      archive.EntryKind.Directory => true
      else => false
    }
    while directory and name.ends_with("/") and name.byte_len() > 0 {
      name = name[0..name.byte_len() - 1]
    }
    let want = expected[index]
    assert name == want.name, name
    let same_kind = match entry.kind {
      archive.EntryKind.Directory => want.kind == "dir"
      archive.EntryKind.Symlink => want.kind == "symlink"
      archive.EntryKind.File => want.kind == "file"
      else => false
    }
    assert same_kind, f"kind for {name}"
    assert (entry.mode ?? 0) == want.mode, f"mode for {name}"
    assert (entry.uid ?? 1) == 0, f"uid for {name}"
    assert (entry.gid ?? 1) == 0, f"gid for {name}"
    assert (entry.modified ?? 1) == 0, f"mtime for {name}"
    let link = if let target = entry.link_name {
      target.bytes().utf8()?
    } else {
      ""
    }
    assert link == want.linkname, f"link for {name}"
    let uname_zero = raw.slice(offset + 265, 32) == bytes.zero(32)?
    let gname_zero = raw.slice(offset + 297, 32) == bytes.zero(32)?
    assert uname_zero and gname_zero, f"owner names for {name}"
    let size = entry.size ?? 0
    offset += 512 + (size + 511) / 512 * 512
  }
  let extracted = root / "extracted"
  archive.extract(output1, extracted, .Tar, compression: .Gzip, links: .Contained, modes: .Plain)?
  assert (extracted / "pkg" / "file.js").read_bytes()? == payload, "payload changed"
}
