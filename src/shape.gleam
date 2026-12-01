//// The drawing Path types produced by the evaluator and rendered by the
//// animator.
////
//// The canvas maps a 1000-wide box centred on the origin onto its full size, and
//// x, y, and thickness are all in those units.

/// A point in world coordinates.
pub type Point {
  Point(x: Float, y: Float)
}

pub type Shape {
  Line(start: Point, end: Point)
  // A full circle. radius is in the same units as Point.
  Circle(center: Point, radius: Float)
  // start and sweep are degrees. 0 points to the right, and a positive sweep
  // moves toward positive y, which is downward on the canvas.
  Arc(center: Point, radius: Float, start: Float, sweep: Float)
  // The last point is joined back to the first when the shape is drawn.
  Polygon(points: List(Point))
}

pub type Path {
  // start and end are the times (in tenths of a second) between which the path is
  // drawn: the reveal runs linearly from nothing at start to the complete shape at
  // end. A path with end <= start appears complete the moment it starts.
  Path(shape: Shape, start: Float, end: Float, thickness: Float)
}
