//// Convert each shape into a list of points called a RenderPath.

import gleam/float
import gleam/int
import gleam/list
import shape.{type Path, type Point, type Shape, Arc, Circle, Line, Point, Polygon}

/// One path as canvas.mjs setDrawing consumes it (field by field): the
/// polyline, stroke colour/width, and the start and end times (in tenths of a second)
/// between which the reveal runs — so the renderer's clock needs no shape
/// knowledge.
pub type RenderPath {
  RenderPath(
    points: List(Point),
    thickness: Float,
    color: String,
    start: Float,
    end: Float,
  )
}

// ── The canvas (canvas.mjs) ───────────────────────────────────────────────────

/// Replace the drawing being animated in the page's
/// `<canvas id="animation-canvas">` element. If that element doesn't appear within
/// about 10 seconds, this logs an error to the browser console. This keeps the
/// current time, so a drawing that replaces a finished one appears complete. To
/// animate it from the start, also call reset_clock.
@external(javascript, "./canvas.mjs", "setDrawing")
pub fn set_drawing(paths: List(RenderPath)) -> Nil

/// Set the animation's speed, as a multiple of its normal speed: 1.0 is normal and
/// is where it starts, 0.0 pauses, and a negative rate plays it backward.
/// Time stops at the start of the drawing and when its last path finishes, so
/// playing a finished drawing again takes a call to reset_clock.
@external(javascript, "./canvas.mjs", "setSpeed")
pub fn set_speed(rate: Float) -> Nil

/// Jump the animation back to its start, where the canvas is empty.
@external(javascript, "./canvas.mjs", "resetClock")
pub fn reset_clock() -> Nil

// How many pieces Segments cuts each shape into. Colors repeat if the theme
// has fewer entries than this.
const segment_count = 8

pub fn render_path(path: Path, color: String) -> RenderPath {
  case paint(path, [color], False, 0) {
    [rendered, ..] -> rendered
    [] -> RenderPath([], path.thickness, color, path.start, path.end)
  }
}

/// Turn one path into the polylines the canvas strokes. With segments off, the
/// whole shape is one stroke, colored from the theme by path_index so later
/// shapes take the next color. With segments on, the outline is cut into equal
/// pieces, each in the next theme color, and the path's time span is divided
/// across them in order.
pub fn paint(
  path: Path,
  colors: List(String),
  segmented: Bool,
  path_index: Int,
) -> List(RenderPath) {
  let colors = case colors {
    [] -> ["#24356e"]
    _ -> colors
  }
  let outline = outline(path.shape)
  let groups = case segmented {
    True -> split_outline(outline, segment_count)
    False -> [outline]
  }
  let count = list.length(groups)
  let origin = case segmented {
    True -> path_index * segment_count
    False -> path_index
  }
  list.index_map(groups, fn(points, i) {
    RenderPath(
      points,
      path.thickness,
      color_at(colors, origin + i),
      piece_time(path.start, path.end, i, count),
      piece_time(path.start, path.end, i + 1, count),
    )
  })
}

fn piece_time(start: Float, end: Float, index: Int, count: Int) -> Float {
  case end >. start && count > 0 {
    True -> start +. { end -. start } *. int.to_float(index) /. int.to_float(count)
    False -> case index <= 0 {
      True -> start
      False -> end
    }
  }
}

fn color_at(colors: List(String), index: Int) -> String {
  let n = list.length(colors)
  case n {
    0 -> "#24356e"
    _ -> nth_string(colors, index % n)
  }
}

fn nth_string(colors: List(String), index: Int) -> String {
  case colors {
    [] -> "#24356e"
    [color, ..rest] ->
      case index {
        0 -> color
        _ -> nth_string(rest, index - 1)
      }
  }
}

fn outline(shape: Shape) -> List(Point) {
  case shape {
    Line(a, b) -> [a, b]
    Circle(center, radius) -> arc_points(center, float.absolute_value(radius), 0.0, 360.0, 48)
    Arc(center, radius, start, sweep) -> {
      let steps = float.round(float.absolute_value(sweep) /. 6.0)
      let steps = case steps < 12 {
        True -> 12
        False -> case steps > 96 {
          True -> 96
          False -> steps
        }
      }
      arc_points(center, float.absolute_value(radius), start, sweep, steps)
    }
    Polygon(points) -> close_polygon(points)
  }
}

fn close_polygon(points: List(Point)) -> List(Point) {
  case points {
    [] -> []
    [first, ..] ->
      case list.last(points) {
        Ok(last) ->
          case first.x == last.x && first.y == last.y {
            True -> points
            False -> list.append(points, [first])
          }
        Error(_) -> points
      }
  }
}

fn arc_points(
  center: Point,
  radius: Float,
  start_deg: Float,
  sweep_deg: Float,
  steps: Int,
) -> List(Point) {
  case steps < 1 {
    True -> [center]
    False ->
      list.map(ints(0, steps), fn(i) {
        let t = int.to_float(i) /. int.to_float(steps)
        let rad = { start_deg +. sweep_deg *. t } *. pi /. 180.0
        Point(center.x +. radius *. cos(rad), center.y +. radius *. sin(rad))
      })
  }
}

fn split_outline(points: List(Point), pieces: Int) -> List(List(Point)) {
  case list.length(points) < 2 || pieces < 1 {
    True -> []
    False ->
      list.map(ints(0, pieces - 1), fn(i) { slice_piece(points, i, pieces) })
  }
}

// Nine samples from the start of this piece through its end, so a curve stays
// curved inside one color and neighboring pieces meet.
fn slice_piece(points: List(Point), index: Int, pieces: Int) -> List(Point) {
  list.map(ints(0, 8), fn(step) {
    let t =
      { int.to_float(index) +. int.to_float(step) /. 8.0 } /. int.to_float(pieces)
    along(points, t)
  })
}

fn along(points: List(Point), t: Float) -> Point {
  let t = case t <. 0.0 {
    True -> 0.0
    False -> case t >. 1.0 {
      True -> 1.0
      False -> t
    }
  }
  let edges = list.length(points) - 1
  case edges <= 0 {
    True -> nth_point(points, 0)
    False -> {
      let scaled = t *. int.to_float(edges)
      let max_i = edges - 1
      let i0 = float.truncate(float.floor(scaled))
      let i = case i0 > max_i {
        True -> max_i
        False -> case i0 < 0 {
          True -> 0
          False -> i0
        }
      }
      let local = scaled -. int.to_float(i)
      interpolate(nth_point(points, i), nth_point(points, i + 1), local)
    }
  }
}

fn nth_point(points: List(Point), index: Int) -> Point {
  case points {
    [] -> Point(0.0, 0.0)
    [point, ..rest] ->
      case index <= 0 {
        True -> point
        False -> nth_point(rest, index - 1)
      }
  }
}

fn interpolate(a: Point, b: Point, t: Float) -> Point {
  Point(a.x +. { b.x -. a.x } *. t, a.y +. { b.y -. a.y } *. t)
}

const pi = 3.141592653589793

fn ints(from: Int, to: Int) -> List(Int) {
  case from > to {
    True -> []
    False -> [from, ..ints(from + 1, to)]
  }
}

fn sin(x: Float) -> Float {
  let x = reduce(x)
  let x2 = x *. x
  let x3 = x2 *. x
  let x5 = x3 *. x2
  let x7 = x5 *. x2
  let x9 = x7 *. x2
  x -. x3 /. 6.0 +. x5 /. 120.0 -. x7 /. 5040.0 +. x9 /. 362880.0
}

fn cos(x: Float) -> Float {
  sin(x +. pi /. 2.0)
}

fn reduce(x: Float) -> Float {
  let tau = 2.0 *. pi
  let x = x -. float.floor(x /. tau) *. tau
  case x >. pi {
    True -> x -. tau
    False ->
      case x <. float.negate(pi) {
        True -> x +. tau
        False -> x
      }
  }
}
