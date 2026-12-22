##! Verified downloads of pinned sources.lock.json inputs.

use locks

## The final path component of a URL after trimming trailing slashes.
export pure url_leaf(url: Str) -> Str {
  var text = url
  while text.ends_with("/") and text.byte_len() > 0 {
    text = text[0..text.byte_len() - 1]
  }
  let parts = text.split("/")
  if parts.len() == 0 {
    return ""
  }
  parts[parts.len() - 1]
}

## Fetch one input into `destination` through an explicit downloader.
export proc fetch_into(
  item: locks.Input, destination: Path, fetch: locks.Download, timeout: Duration,
) -> Result[Path, Error] {
  destination.parent().mkdir(parents: true)?
  locks.fetch_input_with(item, destination, fetch, timeout)
}

## Fetch one input into the download directory with buildlib's network client.
export proc ensure_input(item: locks.Input, download: Path) -> Result[Path, Error] {
  let destination = download / url_leaf(item.urls[0])
  fetch_into(item, destination, locks.download, 120s)
}
