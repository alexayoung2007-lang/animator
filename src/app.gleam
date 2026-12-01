//// Animator -- an application for program-generated drawings.

import builtins
import data
import drawing
import editor
import errors
import gleam/float
import gleam/int
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import lustre
import lustre/attribute as attr
import lustre/effect.{type Effect}
import lustre/element.{type Element}
import lustre/element/html
import lustre/element/keyed
import lustre/event
import parser
import render
import shape.{type Path}

/// Your app's public address, once you've deployed it in Problem 13, such as
/// "https://your-username.github.io/animator/".
pub const public_url = "https://alexayoung2007-lang.github.io/animator/"

/// Set to True if you would like your app's URL included in the course gallery.
pub const include_app_in_gallery = False

/// A link to your video from Problem 14, which anyone with the link can watch.
pub const video_url = ""

/// Set to True if you would like your video included in the course gallery.
pub const include_video_in_gallery = False

// The select option that asks for a new drawing's name. Drawing names are never
// empty: prompt_drawing_name returns "" when the user cancels.
const new_drawing = ""

// Themes color every path. With Segments off, each whole shape takes the next
// theme color. With Segments on, the pieces of a shape do the same.
const themes = [
  #("Bloom", ["#24356e", "#6a7cff", "#c45b8a", "#e07a4c", "#f2c14e"]),
  #("Ink", ["#24356e"]),
  #("Ocean", ["#0b3a5b", "#1d6a8a", "#3aa7c9", "#7ed0e0", "#d6f3f0"]),
  #("Sunset", ["#5c1a3a", "#c23b5a", "#e07a4c", "#f2c14e", "#f7e1c1"]),
  #("Forest", ["#1c3d2e", "#2f6b4f", "#6a9a4a", "#c6d36b", "#e7f0c3"]),
  #(
    "Rainbow",
    ["#e23b3b", "#f08a2a", "#f2c14e", "#3aaa5a", "#2f7de1", "#5b4db8", "#a347d1"],
  ),
]

// shape_slider is an Int in [0, 100], the range the editor's reference describes.
const shape_min = 0

const shape_max = 100

// Speed is a multiple of normal: 1 plays forward, 0 pauses, and a negative rate
// plays the drawing backward.
const speed_min = -5.0

const speed_max = 5.0

// ── Model ──────────────────────────────────────────────────────────────────────

pub type Model {
  Model(
    // The code in the editor.
    source: String,
    // Whether the code editor is shown.
    code_open: Bool,
    // Pixel width of the code column after the user drags it. 0 keeps the
    // stylesheet's starting width.
    code_width: Int,
    output: String,
    // The Int passed to draw. Starts at 10, matching the value used before the slider.
    shape_slider: Int,
    // Playback rate. 1.0 is the canvas's own initial speed.
    speed: Float,
    // Saved drawings, including which one is open.
    library: data.Library,
    // Bumped when creating a drawing is cancelled, so the menu shows the open
    // drawing again instead of staying on "New drawing…".
    menu_nonce: Int,
    // Name of the palette in `themes`.
    theme: String,
    // When True, each shape is cut into pieces that play in order, one color each.
    segments: Bool,
  )
}

pub type Msg {
  SetCode(String)
  SetShape(String)
  SetSpeed(String)
  // Evaluate the drawing that was restored or chosen, without remounting.
  OpenSaved
  SelectDrawing(String)
  SetTheme(String)
  ToggleSegments(Bool)

  // Layout controls
  ToggleCode
  SetCodeWidth(Int)
}

// ── Init ───────────────────────────────────────────────────────────────────────

pub fn init(_flags: Nil) -> #(Model, Effect(Msg)) {
  let library = data.load()
  let source = data.current_source(library)
  #(
    Model(
      source:,
      code_open: True,
      code_width: 0,
      output: "",
      shape_slider: 10,
      speed: 1.0,
      library:,
      menu_nonce: 0,
      theme: "Bloom",
      segments: False,
    ),
    // Effects that happen automatically at the start go here.
    effect.batch([
      editor.mount(source, SetCode),
      editor.bind_resize(SetCodeWidth),
      effect.from(fn(dispatch) { dispatch(OpenSaved) }),
    ]),
  )
}

// Parse and evaluate a draw function at the given shape-slider value, returning
// the rendered paths on success, or a human-readable message on failure.
fn run_source(shape_slider: Int, source: String) -> Result(List(Path), String) {
  case parser.parse_program(source, builtins.global_frame()) {
    Error(msg) -> Error(msg)
    Ok(program) ->
      drawing.try_draw(shape_slider, program)
      // Convert Error(EvalError) to Error(String) with a useful error message.
      |> result.map_error(errors.error_message)
  }
}

// ── Update ─────────────────────────────────────────────────────────────────────

pub fn update(model: Model, msg: Msg) -> #(Model, Effect(Msg)) {
  case msg {
    ToggleCode -> #(Model(..model, code_open: !model.code_open), effect.none())
    SetCodeWidth(width) -> #(
      Model(..model, code_width: width),
      effect.none(),
    )

    // After each keystroke in the editor, evaluate user code and report errors.
    // A new program plays from the start. The speed slider's rate is left alone.
    // The typed source is saved even when it does not run.
    SetCode(text) -> {
      let library = data.write_current(model.library, text)
      data.save(library)
      redraw(Model(..model, library:), text, model.shape_slider, True, False)
    }

    // A new shape replaces the drawing but keeps the clock, so a finished
    // animation stays finished and shows the new paths complete.
    SetShape(text) ->
      case int.parse(text) {
        Ok(shape) -> redraw(model, model.source, shape, False, False)
        Error(_) -> #(model, effect.none())
      }

    OpenSaved -> redraw(model, model.source, model.shape_slider, True, True)

    SelectDrawing(name) ->
      case name == new_drawing {
        True -> create_drawing(model)
        False -> open_drawing(model, name)
      }

    SetSpeed(text) ->
      case parse_rate(text) {
        Ok(rate) -> #(
          Model(..model, speed: rate),
          effect.from(fn(_dispatch) { render.set_speed(rate) }),
        )
        Error(_) -> #(model, effect.none())
      }

    // Recolor or resplit the current drawing without rewinding the clock.
    SetTheme(name) ->
      case theme_colors(name) {
        Ok(_) ->
          redraw(Model(..model, theme: name), model.source, model.shape_slider, False, False)
        Error(_) -> #(model, effect.none())
      }

    ToggleSegments(on) ->
      redraw(
        Model(..model, segments: on),
        model.source,
        model.shape_slider,
        False,
        False,
      )
  }
}

// A range input reports whole numbers as "1" or "-2", which float.parse rejects
// because they have no decimal point.
fn theme_colors(name: String) -> Result(List(String), Nil) {
  case list.key_find(themes, name) {
    Ok(colors) -> Ok(colors)
    Error(_) -> Error(Nil)
  }
}

fn parse_rate(text: String) -> Result(Float, Nil) {
  case float.parse(text) {
    Ok(rate) -> Ok(rate)
    Error(_) -> result.map(int.parse(text), int.to_float)
  }
}

// "" from the prompt means the user cancelled or left the name blank. An existing
// name is opened; a new one starts from an empty draw function.
fn create_drawing(model: Model) -> #(Model, Effect(Msg)) {
  case string.trim(data.prompt_drawing_name()) {
    "" -> #(Model(..model, menu_nonce: model.menu_nonce + 1), effect.none())
    // add keeps an existing drawing's source. A brand-new name gets the blank.
    name -> open_library(model, data.add(model.library, name, data.blank_source))
  }
}

fn open_drawing(model: Model, name: String) -> #(Model, Effect(Msg)) {
  open_library(model, data.select(model.library, name))
}

// Show library's open drawing: mount its source, and draw nothing when it
// cannot be parsed or evaluated.
fn open_library(model: Model, library: data.Library) -> #(Model, Effect(Msg)) {
  let source = data.current_source(library)
  data.save(library)
  let model = Model(..model, library:, source:)
  let #(model, draw) = redraw(model, source, model.shape_slider, True, True)
  #(model, effect.batch([editor.mount(source, SetCode), draw]))
}

// Evaluate source at shape and, on success, push the paths to the canvas.
// restart jumps the clock back to an empty canvas; a shape-slider drag does not.
// clear_on_error draws nothing when this source cannot run. A keystroke leaves
// the previous drawing up instead.
fn redraw(
  model: Model,
  source: String,
  shape: Int,
  restart: Bool,
  clear_on_error: Bool,
) -> #(Model, Effect(Msg)) {
  case run_source(shape, source) {
    Ok(paths) -> #(
      Model(..model, output: "", source: source, shape_slider: shape),
      effect.batch([
        show_paths(paths, model.theme, model.segments, restart),
        editor.show_error(0),
      ]),
    )
    Error(msg) -> {
      let report = editor.show_error(error_line(msg))
      let effect = case clear_on_error {
        True ->
          effect.batch([
            show_paths([], model.theme, model.segments, True),
            report,
          ])
        False -> report
      }
      #(
        Model(..model, output: msg, source: source, shape_slider: shape),
        effect,
      )
    }
  }
}

// ── View ──────────────────────────────────────────────────────────────────
//
// Two side-by-side panes: the code editor on the left and its rendered output on
// the right. The code column can be dragged wider or narrower, and hidden to
// give the drawing the full width.

pub fn view(model: Model) -> Element(Msg) {
  let app_class = case model.code_open {
    True -> "app"
    False -> "app code-hidden"
  }
  let code_style = case model.code_width > 0 {
    True -> [attr.style("width", int.to_string(model.code_width) <> "px")]
    False -> []
  }
  // The code column still exists even when hidden (CSS collapses it) so the
  // mounted CodeMirror editor keeps its state across show/hide.
  html.div([attr.class(app_class)], [
    html.div([attr.class("code-col"), ..code_style], [
      editor.view_panel(ToggleCode),
      html.div(
        [attr.class("code-resize"), attr.attribute("title", "Drag to resize")],
        [],
      ),
    ]),
    html.div([attr.class("stage")], [
      view_anim(model),
      view_controls(model),
    ]),
  ])
}

// Replace the canvas drawing. set_drawing keeps the current time, so a finished
// clock would show the new paths complete; reset_clock makes a code edit play
// from the start. An empty list is still sent, and the speed slider is not reset.
fn show_paths(
  paths: List(Path),
  theme: String,
  segmented: Bool,
  restart: Bool,
) -> Effect(Msg) {
  let colors = case theme_colors(theme) {
    Ok(colors) -> colors
    Error(_) -> ["#24356e"]
  }
  let rendered =
    list.index_map(paths, fn(path, i) { render.paint(path, colors, segmented, i) })
    |> list.flatten
  effect.from(fn(_dispatch) {
    case restart {
      True -> render.reset_clock()
      False -> Nil
    }
    render.set_drawing(rendered)
  })
}

fn view_controls(model: Model) -> Element(Msg) {
  let menu_key = model.library.current <> "#" <> int.to_string(model.menu_nonce)
  html.div([attr.class("controls")], [
    keyed.div([attr.class("drawing-control")], [
      #(menu_key, view_drawing_select(model)),
    ]),
    slider(
      "Shape",
      int.to_string(model.shape_slider),
      int.to_string(shape_min),
      int.to_string(shape_max),
      "1",
      "shape-slider",
      SetShape,
    ),
    slider(
      "Speed",
      float.to_string(model.speed),
      float.to_string(speed_min),
      float.to_string(speed_max),
      "0.1",
      "speed-slider",
      SetSpeed,
    ),
    view_theme(model),
    view_segments(model),
  ])
}

fn view_theme(model: Model) -> Element(Msg) {
  html.label([attr.class("control theme-control")], [
    html.span([attr.class("control-label")], [html.text("Theme")]),
    html.select(
      [
        attr.class("drawing-select"),
        attr.attribute("data-test-id", "theme-select"),
        attr.property("value", json.string(model.theme)),
        event.on_change(SetTheme),
      ],
      list.map(themes, fn(theme) {
        let #(name, _) = theme
        html.option([attr.value(name), attr.selected(name == model.theme)], name)
      }),
    ),
  ])
}

fn view_segments(model: Model) -> Element(Msg) {
  html.label([attr.class("control segment-control")], [
    html.input([
      attr.type_("checkbox"),
      attr.checked(model.segments),
      attr.attribute("data-test-id", "segment-toggle"),
      event.on_check(ToggleSegments),
    ]),
    html.span([attr.class("control-label")], [html.text("Segments")]),
  ])
}

fn view_drawing_select(model: Model) -> Element(Msg) {
  let options =
    list.map(model.library.drawings, fn(drawing) {
      let #(name, _) = drawing
      html.option(
        [attr.value(name), attr.selected(name == model.library.current)],
        name,
      )
    })
    |> list.append([
      html.option([attr.value(new_drawing)], "New drawing…"),
    ])
  html.label([attr.class("control")], [
    html.span([attr.class("control-label")], [html.text("Drawing")]),
    html.select(
      [
        attr.class("drawing-select"),
        attr.attribute("data-test-id", "drawing-select"),
        // The value property, not the selected attribute, is what the browser
        // shows. Setting it keeps the menu on the open drawing.
        attr.property("value", json.string(model.library.current)),
        event.on_change(SelectDrawing),
      ],
      options,
    ),
  ])
}

fn slider(
  label: String,
  value: String,
  min: String,
  max: String,
  step: String,
  test_id: String,
  on_input: fn(String) -> Msg,
) -> Element(Msg) {
  html.label([attr.class("control")], [
    html.span([attr.class("control-label")], [html.text(label)]),
    html.input([
      attr.type_("range"),
      attr.min(min),
      attr.max(max),
      attr.step(step),
      attr.value(value),
      attr.attribute("data-test-id", test_id),
      event.on_input(on_input),
    ]),
    html.span([attr.class("control-value")], [html.text(value)]),
  ])
}

fn view_anim(model: Model) -> Element(Msg) {
  html.div([attr.class("canvas-area")], [
    view_reveal_code(model),
    html.canvas([attr.id("animation-canvas"), attr.class("canvas")]),
    view_output(model),
  ])
}

// Messages that know their source location end with " on line N" (parser and
// evaluator both). 0 means the message has no line to mark.
fn error_line(message: String) -> Int {
  case string.split(message, " on line ") {
    [_] -> 0
    parts ->
      case list.last(parts) {
        Ok(n) ->
          case int.parse(string.trim(n)) {
            Ok(line) -> line
            Error(_) -> 0
          }
        Error(_) -> 0
      }
  }
}

// The error from the last edit, if the code did not evaluate. A successful run
// is drawn on the canvas, so there is nothing to print. The banner sits over
// the bottom of the pane and leaves the last drawing visible.
fn view_output(model: Model) -> Element(Msg) {
  case model.output {
    "" -> element.none()
    text ->
      html.div([attr.class("error-banner"), attr.attribute("role", "alert")], [
        html.p([attr.class("error-title")], [html.text("Could not draw")]),
        html.p([attr.class("error-detail")], [html.text(text)]),
      ])
  }
}

// The button that brings the code column back, overlaid on the top-left of the
// right pane. Nothing is rendered while the column is already showing (its own
// header holds the button that hides it).
fn view_reveal_code(model: Model) -> Element(Msg) {
  case model.code_open {
    True -> element.none()
    False ->
      html.button(
        [
          attr.class("icon-btn reveal-code"),
          attr.attribute("title", "Show code"),
          event.on_click(ToggleCode),
        ],
        [html.text("⟩")],
      )
  }
}

// ── Main ───────────────────────────────────────────────────────────────────────

pub fn main() -> Nil {
  let app = lustre.application(init, update, view)
  let assert Ok(_) = lustre.start(app, "#app", Nil)
  Nil
}
