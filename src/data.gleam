//// The library of saved drawings. A drawing is a name and the source of its draw
//// function.

import examples
import gleam/int
import gleam/list
import gleam/string

// ── localStorage (data_ffi.mjs) ───────────────────────────────────────────────

/// The string stored in localStorage under key, or an Error if there isn't one.
@external(javascript, "./data_ffi.mjs", "storageGet")
pub fn storage_get(key: String) -> Result(String, Nil)

/// Store value in localStorage under key, replacing anything already there. If that
/// isn't possible, this logs the reason to the browser console.
@external(javascript, "./data_ffi.mjs", "storageSet")
pub fn storage_set(key: String, value: String) -> Nil

// ── The new-drawing prompt (data_ffi.mjs) ─────────────────────────────────────

/// Prompt the user to name a new drawing; "" (empty string) means they
/// cancelled or left it blank.
@external(javascript, "./data_ffi.mjs", "promptDrawingName")
pub fn prompt_drawing_name() -> String

// ── The library ───────────────────────────────────────────────────────────────

/// Every saved drawing, and the name of the one that is open.
pub type Library {
  Library(drawings: List(#(String, String)), current: String)
}

// One localStorage entry holds the whole library. Sources are stored verbatim,
// so text the user typed is present in the stored string unchanged.
const storage_key = "drawings"

/// Source for a drawing the user has just named and not yet written.
pub const blank_source = "fn draw(shape_slider: Int) -> List(Path) {\n  []\n}\n"

/// The examples, with the first one open. Used when nothing is saved yet, or
/// when the saved text cannot be read.
pub fn fresh() -> Library {
  case examples.all {
    [#(name, _), ..] -> Library(drawings: examples.all, current: name)
    [] -> Library(drawings: [], current: "")
  }
}

/// The library from localStorage, or the examples when there is none.
pub fn load() -> Library {
  case storage_get(storage_key) {
    Error(_) -> fresh()
    Ok(text) ->
      case decode(text) {
        Ok(library) -> library
        Error(_) -> fresh()
      }
  }
}

/// Replace the saved library.
pub fn save(library: Library) -> Nil {
  storage_set(storage_key, encode(library))
}

/// The source of the open drawing, or "" when that name is missing.
pub fn current_source(library: Library) -> String {
  case lookup(library.drawings, library.current) {
    Ok(source) -> source
    Error(_) -> ""
  }
}

/// Replace the open drawing's source, leaving the other drawings as they are.
pub fn write_current(library: Library, source: String) -> Library {
  Library(
    ..library,
    drawings: list.map(library.drawings, fn(drawing) {
      let #(name, _) = drawing
      case name == library.current {
        True -> #(name, source)
        False -> drawing
      }
    }),
  )
}

/// Make name the open drawing. An unknown name leaves the library unchanged.
pub fn select(library: Library, name: String) -> Library {
  case lookup(library.drawings, name) {
    Ok(_) -> Library(..library, current: name)
    Error(_) -> library
  }
}

/// Add a drawing and make it the open one. A name already in the library is
/// selected instead, and its source is kept.
pub fn add(library: Library, name: String, source: String) -> Library {
  case lookup(library.drawings, name) {
    Ok(_) -> Library(..library, current: name)
    Error(_) ->
      Library(
        drawings: list.append(library.drawings, [#(name, source)]),
        current: name,
      )
  }
}

fn lookup(
  drawings: List(#(String, String)),
  name: String,
) -> Result(String, Nil) {
  case drawings {
    [] -> Error(Nil)
    [#(n, source), ..rest] ->
      case n == name {
        True -> Ok(source)
        False -> lookup(rest, name)
      }
  }
}

// Length-prefixed chunks: "<grapheme count>\n" then that many graphemes. The
// first chunk is the open drawing's name, and each drawing follows as a name
// chunk and a source chunk. Sources are copied through as themselves.
fn encode(library: Library) -> String {
  put(library.current)
  <> list.fold(library.drawings, "", fn(acc, drawing) {
    let #(name, source) = drawing
    acc <> put(name) <> put(source)
  })
}

fn put(text: String) -> String {
  int.to_string(string.length(text)) <> "\n" <> text
}

fn decode(text: String) -> Result(Library, Nil) {
  case read(text) {
    Ok(#(current, rest)) ->
      case read_drawings(rest, []) {
        Ok(drawings) -> Ok(normalize(drawings, current))
        Error(_) -> Error(Nil)
      }
    Error(_) -> Error(Nil)
  }
}

fn normalize(
  drawings: List(#(String, String)),
  current: String,
) -> Library {
  case drawings {
    [] -> fresh()
    [#(first, _), ..] ->
      case lookup(drawings, current) {
        Ok(_) -> Library(drawings:, current:)
        Error(_) -> Library(drawings:, current: first)
      }
  }
}

fn read_drawings(
  rest: String,
  acc: List(#(String, String)),
) -> Result(List(#(String, String)), Nil) {
  case rest {
    "" -> Ok(list.reverse(acc))
    _ ->
      case read(rest) {
        Ok(#(name, rest)) ->
          case read(rest) {
            Ok(#(source, rest)) -> read_drawings(rest, [#(name, source), ..acc])
            Error(_) -> Error(Nil)
          }
        Error(_) -> Error(Nil)
      }
  }
}

fn read(text: String) -> Result(#(String, String), Nil) {
  case string.split_once(text, "\n") {
    Ok(#(count, after)) ->
      case int.parse(count) {
        Ok(n) -> {
          // Slice by graphemes on both sides. drop_start measures the prefix in
          // UTF-8 bytes and then cuts the JavaScript string in code units, so a
          // character like é shifts every chunk after it and the library fails
          // to load.
          let chunk = string.slice(after, 0, n)
          let rest = string.slice(after, n, string.length(after) - n)
          Ok(#(chunk, rest))
        }
        Error(_) -> Error(Nil)
      }
    Error(_) -> Error(Nil)
  }
}
