##! Fetch pinned inputs from sources.lock.json with laputa-buildlib.

use fetch_lib
use locks

const USAGE = """usage: tools/fetch.xsh SOURCES_LOCK DOWNLOAD_DIR [INPUT ...]

Each INPUT names an entry in sources.lock.json. The download is published
atomically and only when its size and SHA-256 match the pin; a file that
already verifies is returned untouched."""

proc fetch_main(arguments: List[Str]) -> Result[Unit, Error] {
  if arguments.len() < 2 {
    eprint $USAGE
    exit 2
  }
  let lock = locks.load_sources(Path(arguments[0]))?
  let download = Path(arguments[1])
  download.mkdir(parents: true)?
  for name in arguments[2..arguments.len()] {
    let item = locks.find_input(lock, name)?
    let destination = fetch_lib.ensure_input(item, download)?
    print $destination.display()
  }
  Ok()
}

match fetch_main(args) {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"fetch: {failure.message}"
    exit 1
  }
}
