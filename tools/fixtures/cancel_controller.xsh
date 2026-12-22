##! Signal cancellation fixture with an owned child process.

use common

let marker = Path(args[0])
defer common.reraise(marker)

on SIGINT [fs, process, error] {
  common.record_signal(marker, "INT")?
  exit 130
}

on SIGHUP [fs, process, error] {
  common.record_signal(marker, "HUP")?
  exit 129
}

on SIGQUIT [fs, process, error] {
  common.record_signal(marker, "QUIT")?
  exit 131
}

on SIGTERM [fs, process, error] {
  common.record_signal(marker, "TERM")?
  exit 143
}

match common.run_inherited(["/bin/sh", "-c", "printf '%s\\n' $$; exec sleep 30"]) {
  Ok(_) => { exit 0 }
  Err(failure) => {
    eprint f"pi-build: {failure.message}"
    exit 1
  }
}
