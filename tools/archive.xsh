##! Create, verify and unpack Pi runtime archives.

use archive_lib

const USAGE = """usage: tools/archive.xsh [-h] {archive,unpack,verify} ...

commands:
  archive SOURCE OUTPUT PRODUCT VERSION TARGET PROFILE SOURCE_REVISION
  unpack ARCHIVE DESTINATION
  verify ARCHIVE MANIFEST TARGET PROFILE"""

proc fail(message: Str, code: Int) {
  eprint f"{USAGE}\ntools/archive.xsh: error: {message}"
  exit code
}

if args.len() == 0 {
  fail("the following arguments are required: command", 2)
}
if args[0] == "-h" or args[0] == "--help" {
  print $USAGE
  exit 0
}

let command = args[0]
let rest = args[1..args.len()]

if command != "archive" and command != "unpack" and command != "verify" {
  fail(f"invalid choice: {command}", 2)
}

if rest.len() == 1 and (rest[0] == "-h" or rest[0] == "--help") {
  print $USAGE
  exit 0
}

if command == "archive" {
  if rest.len() != 7 {
    fail("archive requires SOURCE OUTPUT PRODUCT VERSION TARGET PROFILE SOURCE_REVISION", 2)
  }
  match archive_lib.build_archive(
    Path(rest[0]), Path(rest[1]), rest[2], rest[3], rest[4], rest[5], rest[6],
  ) {
    Ok(manifest) => {
      let text = json.encode(manifest)?
      print $text
      exit 0
    }
    Err(failure) => {
      eprint f"archive: {failure.message}"
      exit 1
    }
  }
}

if command == "unpack" {
  if rest.len() != 2 {
    fail("unpack requires ARCHIVE DESTINATION", 2)
  }
  match archive_lib.unpack(Path(rest[0]), Path(rest[1])) {
    Ok(_) => { exit 0 }
    Err(failure) => {
      eprint f"unpack: {failure.message}"
      exit 1
    }
  }
}

if rest.len() != 4 {
  fail("verify requires ARCHIVE MANIFEST TARGET PROFILE", 2)
}
match archive_lib.verify(Path(rest[0]), Path(rest[1]), rest[2], rest[3]) {
  Ok(manifest) => {
    let text = json.encode(manifest)?
    print $text
    exit 0
  }
  Err(failure) => {
    eprint f"verify: {failure.message}"
    exit 1
  }
}
