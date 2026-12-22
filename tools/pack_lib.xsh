##! Normalize npm package tarballs into deterministic gzip-compressed PAX tarballs.

use archive

const BLOCK = 512
const RECORD = 10240

type Header = {name: Str, mode: Int, size: Int, typeflag: Str, linkname: Str}

type Member = {
  name: Str,
  kind: archive.EntryKind,
  mode: Int,
  size: Int,
  linkname: Str,
}

pure typeflag(kind: archive.EntryKind) -> Result[Str, Error] {
  match kind {
    archive.EntryKind.File => Ok("0")
    archive.EntryKind.Directory => Ok("5")
    archive.EntryKind.Symlink => Ok("2")
    archive.EntryKind.Hardlink => Ok("1")
    archive.EntryKind.CharDevice => Ok("3")
    archive.EntryKind.BlockDevice => Ok("4")
    archive.EntryKind.Fifo => Ok("6")
    else => { fail "unsupported member type in package tarball" }
  }
}

proc read_members(source: Path) -> Result[List[Member], Error] {
  let entries = archive.list(source, .Tar, compression: .Gzip)? |> collect()
  var members: List[Member] = []
  for entry in entries {
    let parsed = entry.path.bytes().utf8()?
    let name = match entry.kind {
      archive.EntryKind.Directory => if parsed.ends_with("/") { parsed[0..parsed.count_chars() - 1] } else { parsed }
      else => parsed
    }
    let link = if let target = entry.link_name {
      target.bytes().utf8()?
    } else {
      ""
    }
    let mode = entry.mode ?? 0
    let size = entry.size ?? 0
    members += [Member(
      name:, kind: entry.kind, mode:, size:,
      linkname: link,
    )]
  }
  Ok(members |> sort-by { |member| member.name } |> collect())
}

pure ascii(text: Str) -> Bool {
  text.byte_len() == text.count_chars()
}

proc ascii_field(text: Str, width: Int) -> Result[Bytes, Error] {
  let data = bytes.from_text(text)
  var values: List[Int] = []
  var index = 0
  while index < data.len() and values.len() < width {
    let lead = data.byte_at(index) ?? 0
    values += [if lead < 128 { lead } else { 63 }]
    index += if lead < 128 { 1 } else if lead < 224 { 2 } else if lead < 240 { 3 } else { 4 }
  }
  Ok(bytes.concat([bytes.from_ints(values)?, bytes.zero(width - values.len())?]))
}

pure fits_octal(value: Int, width: Int) -> Bool {
  var limit = 1
  for _ in range(width - 1) {
    limit = limit * 8
  }
  value >= 0 and value < limit
}

proc octal_field(value: Int, width: Int) -> Result[Bytes, Error] {
  var digits = ""
  var rest = value
  for _ in range(width - 1) {
    digits = f"{rest % 8}{digits}"
    rest = rest / 8
  }
  Ok(bytes.concat([bytes.from_text(digits), bytes.zero(1)?]))
}

proc ustar_block(header: Header) -> Result[Bytes, Error] {
  let before = bytes.concat([
    ascii_field(header.name, 100)?,
    octal_field(header.mode, 8)?,
    octal_field(0, 8)?,
    octal_field(0, 8)?,
    octal_field(header.size, 12)?,
    octal_field(0, 12)?,
  ])
  let after = bytes.concat([
    bytes.from_text(header.typeflag),
    ascii_field(header.linkname, 100)?,
    bytes.from_text("ustar"),
    bytes.zero(1)?,
    bytes.from_text("00"),
    bytes.zero(BLOCK - 265)?,
  ])
  var checksum = 256
  for part in [before, after] {
    for index in range(part.len()) {
      checksum += part.byte_at(index) ?? 0
    }
  }
  let field = bytes.concat([octal_field(checksum, 7)?, bytes.from_text(" ")])
  Ok(bytes.concat([before, field, after]))
}

proc pax_record(keyword: Str, value: Str) -> Str {
  let base = keyword.byte_len() + value.byte_len() + 3
  var total = 0
  var digits = 0
  loop {
    total = base + f"{digits}".byte_len()
    if total == digits { break }
    digits = total
  }
  f"{total} {keyword}={value}\n"
}

proc member_header(header: Header) -> Result[Bytes, Error] {
  var records = ""
  if !ascii(header.name) or header.name.byte_len() > 100 {
    records += pax_record("path", header.name)
  }
  if !ascii(header.linkname) or header.linkname.byte_len() > 100 {
    records += pax_record("linkpath", header.linkname)
  }
  if !fits_octal(header.size, 12) {
    records += pax_record("size", f"{header.size}")
  }
  if records == "" {
    return ustar_block(header)
  }
  var plain = Header(name: header.name, mode: header.mode, size: header.size, typeflag: header.typeflag,
                     linkname: header.linkname)
  if !fits_octal(header.size, 12) {
    plain = Header(name: plain.name, mode: plain.mode, size: 0, typeflag: plain.typeflag,
                   linkname: plain.linkname)
  }
  let payload = bytes.from_text(records)
  let extended = Header(name: "././@PaxHeader", mode: 0, size: payload.len(), typeflag: "x", linkname: "")
  let padding = (payload.len() + BLOCK - 1) / BLOCK * BLOCK - payload.len()
  Ok(bytes.concat([
    ustar_block(extended)?, payload, bytes.zero(padding)?, ustar_block(plain)?,
  ]))
}

proc header_for(member: Member) -> Result[Header, Error] {
  let flag = typeflag(member.kind)?
  let directory = match member.kind {
    archive.EntryKind.Directory => true
    else => false
  }
  let name = if directory and !member.name.ends_with("/") {
    member.name + "/"
  } else {
    member.name
  }
  let linkname = match member.kind {
    archive.EntryKind.Symlink => member.linkname
    archive.EntryKind.Hardlink => member.linkname
    else => ""
  }
  let size = match member.kind {
    archive.EntryKind.File => member.size
    else => 0
  }
  Ok(Header(name:, mode: member.mode, size:, typeflag: flag, linkname:))
}

proc write_tar(members: List[Member], tree: Path, destination: Path) -> Result[Unit, Error] {
  destination.write("")?
  var offset = 0
  for member in members {
    let header = header_for(member)?
    let blocks = member_header(header)?
    let _ = bytes.write_at(destination, offset, blocks)?
    offset += blocks.len()
    if header.typeflag == "0" and header.size > 0 {
      let source = tree / member.name
      let content = source.read_bytes()?
      if content.len() != header.size {
        fail f"file changed while packing: {member.name}"
      }
      let _ = bytes.write_at(destination, offset, content)?
      let padding = (header.size + BLOCK - 1) / BLOCK * BLOCK - header.size
      if padding > 0 {
        let _ = bytes.write_at(destination, offset + header.size, bytes.zero(padding)?)?
      }
      offset += header.size + padding
    }
  }
  let end = offset + 2 * BLOCK
  bytes.resize(destination, (end + RECORD - 1) / RECORD * RECORD)?
  Ok(())
}

## Normalize one gzip tarball into `output`.
export proc pack(source: Path, output: Path) -> Result[Unit, Error] {
  let members = read_members(source)?
  let temporary = fs.tempdir()?
  defer { temporary.close()? }
  let base = temporary.host_path()?
  let tree = base / "tree"
  archive.extract(
    source, tree, .Tar, compression: .Gzip, collision: .Replace,
    links: .Contained, special: .Refuse, modes: .Plain,
  )?
  let tar = base / "packed.tar"
  write_tar(members, tree, tar)?
  if (output.is_symlink() ?? false) or (output.exists() ?? false) {
    output.remove(missing_ok: true)?
  }
  archive.compress(tar, output, format: .Gzip, level: 9)?
  Ok(())
}
