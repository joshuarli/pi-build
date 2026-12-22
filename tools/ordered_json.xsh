##! JSON trees that keep object member order for byte-preserving records.

use python_json

## One ordered object member.
export type Field = {key: Str, value: Node}

## A JSON value with object members in their original order.
export enum Node { Obj(List[Field]), Arr(List[Node]), Scalar(Str) }

type Parsed = {node: Node, next: Int}

pure text_at(data: Bytes, index: Int) -> Int {
  data.byte_at(index) ?? 0
}

pure space(code: Int) -> Bool {
  code == 32 or code == 9 or code == 10 or code == 13
}

pure delimiter(code: Int) -> Bool {
  space(code) or code == 44 or code == 93 or code == 125
}

proc skip_space(data: Bytes, start: Int) -> Int {
  var index = start
  while index < data.len() and space(text_at(data, index)) {
    index += 1
  }
  index
}

proc scan_string(data: Bytes, start: Int) -> Result[Int, Error] {
  if text_at(data, start) != 34 {
    fail "expected a JSON string"
  }
  var index = start + 1
  while index < data.len() {
    let code = text_at(data, index)
    if code == 34 {
      return Ok(index + 1)
    }
    if code == 92 {
      index += 2
    } else {
      index += 1
    }
  }
  fail "unterminated JSON string"
}

proc scalar_node(value: Any) -> Result[Node, Error] {
  Ok(Scalar(python_json.render(value)?))
}

## Build a scalar node from a dynamic JSON value.
export proc scalar(value: Any) -> Result[Node, Error] {
  scalar_node(value)
}

## Build an object node from ordered fields.
export proc object_node(fields: List[Field]) -> Node {
  Obj(fields)
}

proc parse_value(data: Bytes, start: Int) -> Result[Parsed, Error] {
  let index = skip_space(data, start)
  if index >= data.len() {
    fail "unexpected end of JSON"
  }
  let code = text_at(data, index)
  if code == 123 {
    return parse_object(data, index)
  }
  if code == 91 {
    return parse_array(data, index)
  }
  if code == 34 {
    let end = scan_string(data, index)?
    let text = data.slice(index, end - index).utf8()?
    return Ok(Parsed(node: scalar_node(json.decode(text)?)?, next: end))
  }
  var end = index
  while end < data.len() and !delimiter(text_at(data, end)) {
    end += 1
  }
  if end == index {
    fail "unexpected JSON token"
  }
  let text = data.slice(index, end - index).utf8()?
  return Ok(Parsed(node: scalar_node(json.decode(text)?)?, next: end))
}

proc parse_object(data: Bytes, start: Int) -> Result[Parsed, Error] {
  var fields: List[Field] = []
  var index = skip_space(data, start + 1)
  if index < data.len() and text_at(data, index) == 125 {
    return Ok(Parsed(node: Obj(fields), next: index + 1))
  }
  loop {
    index = skip_space(data, index)
    let key_end = scan_string(data, index)?
    let key_text = data.slice(index, key_end - index).utf8()?
    let decoded = json.decode(key_text)?
    let key = match decoded {
      value is Str => value
      else => { fail "JSON object key must be a string" }
    }
    index = skip_space(data, key_end)
    if index >= data.len() or text_at(data, index) != 58 {
      fail "expected ':' after JSON object key"
    }
    let parsed = parse_value(data, index + 1)?
    fields += [Field(key:, value: parsed.node)]
    index = skip_space(data, parsed.next)
    if index >= data.len() {
      fail "unterminated JSON object"
    }
    if text_at(data, index) == 44 {
      index += 1
      continue
    }
    if text_at(data, index) == 125 {
      return Ok(Parsed(node: Obj(fields), next: index + 1))
    }
    fail "expected ',' or '}' in JSON object"
  }
  fail "unterminated JSON object"
}

proc parse_array(data: Bytes, start: Int) -> Result[Parsed, Error] {
  var items: List[Node] = []
  var index = skip_space(data, start + 1)
  if index < data.len() and text_at(data, index) == 93 {
    return Ok(Parsed(node: Arr(items), next: index + 1))
  }
  loop {
    let parsed = parse_value(data, index)?
    items += [parsed.node]
    index = skip_space(data, parsed.next)
    if index >= data.len() {
      fail "unterminated JSON array"
    }
    if text_at(data, index) == 44 {
      index += 1
      continue
    }
    if text_at(data, index) == 93 {
      return Ok(Parsed(node: Arr(items), next: index + 1))
    }
    fail "expected ',' or ']' in JSON array"
  }
  fail "unterminated JSON array"
}

## Parse JSON text into an ordered tree.
export proc parse(text: Str) -> Result[Node, Error] {
  let data = bytes.from_text(text)
  let parsed = parse_value(data, 0)?
  let tail = skip_space(data, parsed.next)
  if tail != data.len() {
    fail "trailing data after JSON value"
  }
  Ok(parsed.node)
}

proc indentation(depth: Int) -> Str {
  var text = ""
  for _ in range(depth) {
    text += "  "
  }
  text
}

proc render_node(node: Node, depth: Int) -> Result[Str, Error] {
  match node {
    Scalar(text) => Ok(text)
    Arr(items) => {
      if items.len() == 0 {
        return Ok("[]")
      }
      let inner = indentation(depth + 1)
      var lines: List[Str] = []
      for item in items {
        lines += [inner + render_node(item, depth + 1)?]
      }
      Ok("[\n" + lines.join(separator: ",\n") + "\n" + indentation(depth) + "]")
    }
    Obj(fields) => {
      if fields.len() == 0 {
        return Ok("{}")
      }
      let inner = indentation(depth + 1)
      var lines: List[Str] = []
      for field in fields {
        let key = python_json.render(field.key)?
        lines += [f"{inner}{key}: {render_node(field.value, depth + 1)?}"]
      }
      Ok("{\n" + lines.join(separator: ",\n") + "\n" + indentation(depth) + "}")
    }
  }
}

## Render an ordered tree as Python's `json.dumps(value, indent=2)` does.
export proc render(node: Node) -> Result[Str, Error] {
  render_node(node, 0)
}

proc set_field(node: Node, key: Str, value: Node) -> Result[Node, Error] {
  match node {
    Obj(fields) => {
      var replaced: List[Field] = []
      var found = false
      for field in fields {
        if field.key == key {
          replaced += [Field(key:, value:)]
          found = true
        } else {
          replaced += [field]
        }
      }
      if !found {
        replaced += [Field(key:, value:)]
      }
      Ok(Obj(replaced))
    }
    else => { fail "expected a JSON object" }
  }
}

## Replace or append a member at the object path `path`.
export proc set_path(node: Node, path: List[Str], value: Node) -> Result[Node, Error] {
  if path.len() == 0 {
    return Ok(value)
  }
  let key = path[0]
  let rest = path[1..path.len()]
  match node {
    Obj(fields) => {
      var child: Node? = null
      for field in fields {
        if field.key == key {
          child = field.value
        }
      }
      if rest.len() == 0 {
        return set_field(node, key, value)
      }
      if let existing = child {
        let updated = set_path(existing, rest, value)?
        return set_field(node, key, updated)
      }
      fail f"missing JSON object member: {key}"
    }
    else => { fail f"expected a JSON object at {key}" }
  }
}
