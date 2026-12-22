##! Report verified release archive sizes and compare against a reference.

use sizes_lib

const USAGE = "usage: tools/sizes.xsh [-h] [--threshold THRESHOLD] profile [reference]"

proc parser_error(message: Str) {
  eprint $USAGE
  eprint f"tools/sizes.xsh: error: {message}"
  exit 2
}

pure valid_threshold(value: Float) -> Bool {
  if !(value == value) {
    return false
  }
  if value - value != 0.0 {
    return false
  }
  value >= 0.0
}

var threshold = 5.0
var positionals: List[Str] = []
var index = 0
while index < args.len() {
  let argument = args[index]
  if argument == "-h" or argument == "--help" {
    print $USAGE
    exit 0
  }
  if argument == "--threshold" {
    if index + 1 >= args.len() {
      parser_error("argument --threshold: expected one argument")
    }
    match args[index + 1].parse_float() {
      Ok(value) => {
        if !valid_threshold(value) {
          parser_error("threshold must be a finite nonnegative percentage")
        }
        threshold = value
      }
      Err(_) => parser_error("threshold must be a finite nonnegative percentage")
    }
    index += 2
    continue
  }
  if argument.starts_with("--threshold=") {
    let raw = argument[12..argument.count_chars()]
    match raw.parse_float() {
      Ok(value) => {
        if !valid_threshold(value) {
          parser_error("threshold must be a finite nonnegative percentage")
        }
        threshold = value
      }
      Err(_) => parser_error("threshold must be a finite nonnegative percentage")
    }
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
  parser_error("the following arguments are required: profile")
}
if positionals.len() > 2 {
  let extra = positionals[2..positionals.len()].join(separator: " ")
  parser_error(f"unrecognized arguments: {extra}")
}

let profile = positionals[0]
let reference = if positionals.len() == 2 { positionals[1] } else { null }

match sizes_lib.report(profile, reference, threshold) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"sizes: {failure.message}"
    exit 1
  }
}
