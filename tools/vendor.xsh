##! Audit or refresh selected upstream Pi source snapshots; never install packages.

use common
use vendor_lib

const USAGE = "usage: tools/vendor.xsh [-h] [--ref NAME=REF] {check,plan,update}"

const HELP = """Audit or refresh selected upstream Pi source snapshots; never install packages.

usage: tools/vendor.xsh [-h] [--ref NAME=REF] {check,plan,update}

positional arguments:
  {check,plan,update}
    check   verify snapshots against sources/upstreams.json
    plan    report upstream main revisions without changing snapshots
    update  refresh snapshots from upstream and update sources/upstreams.json

options:
  -h, --help      show this help message and exit
  --ref NAME=REF  Select a compatible upstream branch/tag for a source (update only)"""

proc parser_error(message: Str) {
  eprint $USAGE
  eprint f"tools/vendor.xsh: error: {message}"
  exit 2
}

var action = ""
var positionals: List[Str] = []
var raw_refs: List[Str] = []
var index = 0
while index < args.len() {
  let argument = args[index]
  if argument == "-h" or argument == "--help" {
    print $HELP
    exit 0
  }
  if argument == "--ref" {
    if index + 1 >= args.len() {
      parser_error("argument --ref: expected one argument")
    }
    raw_refs += [args[index + 1]]
    index += 2
    continue
  }
  if argument.starts_with("--ref=") {
    raw_refs += [argument[6..argument.count_chars()]]
    index += 1
    continue
  }
  if argument.starts_with("-") and argument != "-" {
    parser_error(f"unrecognized arguments: {argument}")
  }
  positionals += [argument]
  index += 1
}

if positionals.len() == 0 {
  parser_error("the following arguments are required: action")
}
if positionals.len() > 1 {
  let extra = positionals[1..positionals.len()].join(separator: " ")
  parser_error(f"unrecognized arguments: {extra}")
}
action = positionals[0]
if action != "check" and action != "plan" and action != "update" {
  parser_error(f"invalid choice: {action}")
}

var refs: Map[Str] = {}
for assignment in raw_refs {
  let found = assignment.find("=")
  if found == null {
    parser_error(f"invalid or duplicate --ref: {assignment}")
  }
  let at = found ?? 0
  let name = assignment[0..at]
  let ref = assignment[at + 1..assignment.count_chars()]
  if !(name in vendor_lib.SUPPORTED) or ref == "" or name in refs {
    parser_error(f"invalid or duplicate --ref: {assignment}")
  }
  refs = refs.set(name, ref)
}

proc execute(
  action: Str, refs: Map[Str], root: Path, manifest_path: Path,
) -> Result[Unit, Error] {
  let manifest = vendor_lib.load(root, manifest_path)?
  if (action == "check" or action == "plan") and refs.keys().len() > 0 {
    parser_error("--ref is only valid with update")
  }
  if action == "check" {
    vendor_lib.check_manifest(manifest, root)?
    return Ok()
  }
  if action == "plan" {
    for line in vendor_lib.plan(manifest)? {
      print $line
    }
    return Ok()
  }
  vendor_lib.check_manifest(manifest, root)?
  let message = vendor_lib.update(manifest, refs, root, manifest_path)?
  print $message
  Ok()
}

let root = common.root()?
match execute(action, refs, root, root / "sources" / "upstreams.json") {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"pi-vendor: {failure.message}"
    exit 1
  }
}
