//// Tiny in-memory raster surface used by the PNG renderers.
////
//// Pixels are kept in a sparse `Dict(Int, Dict(Int, Rgba))` keyed by
//// `y -> x -> colour`; rendering operations blend onto whatever is
//// already there (or onto the background) using
//// [`color.over`](./color.html#over). The whole grid is materialised
//// only at the end via [`to_grid/1`](#to_grid), so per-pixel writes
//// stay cheap even on the Erlang target.
////
//// This module is intentionally private.

import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import sparklinekit/internal/color.{type Rgba}

/// A 2-D drawing surface backed by a sparse pixel map.
pub type Canvas {
  Canvas(
    width: Int,
    height: Int,
    background: Rgba,
    pixels: Dict(Int, Dict(Int, Rgba)),
  )
}

/// Create a new canvas of `width x height` filled with `background`.
pub fn new(width: Int, height: Int, background: Rgba) -> Canvas {
  Canvas(
    width: width,
    height: height,
    background: background,
    pixels: dict.new(),
  )
}

// Blends `colour` over the pixel at `(x, y)`. Writes outside the canvas
// are dropped.
fn put(canvas: Canvas, x: Int, y: Int, colour: Rgba) -> Canvas {
  case in_bounds(canvas, x, y) {
    False -> canvas
    True -> {
      let row = case dict.get(canvas.pixels, y) {
        Ok(row) -> row
        Error(Nil) -> dict.new()
      }
      let blended = color.over(colour, pixel_at(row, x, canvas.background))
      let row = dict.insert(row, x, blended)
      Canvas(..canvas, pixels: dict.insert(canvas.pixels, y, row))
    }
  }
}

/// Fill a rectangle with corners rounded by `radius`, which is clamped to
/// half the smaller side, as SVG draws a `<rect>` with that `rx`. Each
/// pixel takes `colour` at the share of its area the shape covers, so an
/// edge between two pixels, such as one on a half pixel, shades both.
pub fn fill_rounded_rect(
  canvas: Canvas,
  x: Float,
  y: Float,
  width: Float,
  height: Float,
  radius: Float,
  colour: Rgba,
) -> Canvas {
  let shape =
    Shape(
      left: x,
      top: y,
      right: x +. width,
      bottom: y +. height,
      radius: radius
        |> float.min(width /. 2.0)
        |> float.min(height /. 2.0)
        |> float.max(0.0),
    )
  let columns = covered_cells(shape.left, shape.right, canvas.width)
  use canvas, row <- list.fold(
    covered_cells(shape.top, shape.bottom, canvas.height),
    canvas,
  )
  use canvas, column <- list.fold(columns, canvas)
  let coverage = shape_coverage(shape, column, row)
  case coverage >. 0.0 {
    True -> put(canvas, column, row, color.with_alpha(colour, factor: coverage))
    False -> canvas
  }
}

/// The share of the pixel `[cell, cell + 1]` that `[from, to]` covers, in
/// one direction.
pub fn overlap(cell: Int, from: Float, to: Float) -> Float {
  let cell = int.to_float(cell)
  float.max(float.min(cell +. 1.0, to) -. float.max(cell, from), 0.0)
}

// The cells from `from` to `to` that are inside `0..size`.
fn covered_cells(from: Float, to: Float, size: Int) -> List(Int) {
  range(
    int.max(float.truncate(float.floor(from)), 0),
    int.min(float.truncate(float.ceiling(to)), size) - 1,
  )
}

type Shape {
  Shape(left: Float, top: Float, right: Float, bottom: Float, radius: Float)
}

// Pixels a rounded corner passes through are sampled on a grid of this
// many points a side; every other pixel is covered by a rectangle, whose
// share is exact.
const corner_samples = 16

fn shape_coverage(shape: Shape, column: Int, row: Int) -> Float {
  let Shape(left:, top:, right:, bottom:, radius:) = shape
  let x = int.to_float(column)
  let y = int.to_float(row)
  let in_corner =
    radius >. 0.0
    && { x <. left +. radius || x +. 1.0 >. right -. radius }
    && { y <. top +. radius || y +. 1.0 >. bottom -. radius }
  case in_corner {
    False -> overlap(column, left, right) *. overlap(row, top, bottom)
    True -> sampled_coverage(shape, x, y)
  }
}

fn sampled_coverage(shape: Shape, x: Float, y: Float) -> Float {
  let offsets =
    range(0, corner_samples - 1)
    |> list.map(fn(i) {
      { int.to_float(i) +. 0.5 } /. int.to_float(corner_samples)
    })
  let inside = {
    use count, dy <- list.fold(offsets, 0)
    use count, dx <- list.fold(offsets, count)
    case inside_shape(shape, x +. dx, y +. dy) {
      True -> count + 1
      False -> count
    }
  }
  int.to_float(inside) /. int.to_float(corner_samples * corner_samples)
}

fn inside_shape(shape: Shape, x: Float, y: Float) -> Bool {
  let Shape(left:, top:, right:, bottom:, radius:) = shape
  let dx = x -. float.clamp(x, min: left +. radius, max: right -. radius)
  let dy = y -. float.clamp(y, min: top +. radius, max: bottom -. radius)
  x >=. left
  && x <=. right
  && y >=. top
  && y <=. bottom
  && dx *. dx +. dy *. dy <=. radius *. radius
}

/// Draw an anti-aliased line from `(x0, y0)` to `(x1, y1)` using
/// Xiaolin Wu's algorithm, with `thickness` user units of stroke
/// width centred on the geometric line.
pub fn draw_line(
  canvas: Canvas,
  x0: Float,
  y0: Float,
  x1: Float,
  y1: Float,
  thickness: Float,
  colour: Rgba,
) -> Canvas {
  let dx = x1 -. x0
  let dy = y1 -. y0
  let steep = float.absolute_value(dy) >. float.absolute_value(dx)
  let #(major0, minor0, major1, minor1) = case steep {
    True -> #(y0, x0, y1, x1)
    False -> #(x0, y0, x1, y1)
  }
  let #(major0, minor0, major1, minor1) = case major0 >. major1 {
    True -> #(major1, minor1, major0, minor0)
    False -> #(major0, minor0, major1, minor1)
  }
  let major_length = major1 -. major0
  let minor_length = minor1 -. minor0
  let gradient = case major_length == 0.0 {
    True -> 1.0
    False -> minor_length /. major_length
  }
  let start_major = float.round(major0)
  let end_major = float.round(major1)
  let half_thick = thickness /. 2.0
  do_wu_line(
    canvas,
    start_major,
    end_major,
    minor0 +. gradient *. { int.to_float(start_major) -. major0 },
    gradient,
    steep,
    half_thick,
    colour,
  )
}

/// Draw a filled disc of `radius` user units centred at `(cx, cy)`.
/// Pixels on the rim are anti-aliased by the fractional area they
/// cover so small spots look round rather than blocky.
pub fn fill_circle(
  canvas: Canvas,
  cx: Float,
  cy: Float,
  radius: Float,
  colour: Rgba,
) -> Canvas {
  let x0 = float.round(cx -. radius -. 1.0)
  let x1 = float.round(cx +. radius +. 1.0)
  let y0 = float.round(cy -. radius -. 1.0)
  let y1 = float.round(cy +. radius +. 1.0)
  let xs = range(x0, x1)
  use canvas, y <- list.fold(range(y0, y1), canvas)
  use canvas, x <- list.fold(xs, canvas)
  plot_disc_pixel(canvas, x, y, cx, cy, radius, colour)
}

fn plot_disc_pixel(
  canvas: Canvas,
  x: Int,
  y: Int,
  cx: Float,
  cy: Float,
  radius: Float,
  colour: Rgba,
) -> Canvas {
  let dx = int.to_float(x) +. 0.5 -. cx
  let dy = int.to_float(y) +. 0.5 -. cy
  // The sum of two squares is never negative, so the root always exists.
  let distance = float.square_root(dx *. dx +. dy *. dy) |> result.unwrap(0.0)
  // Above 1.0 inside the disc, which `with_alpha` clamps.
  let coverage = radius +. 0.5 -. distance
  case coverage >. 0.0 {
    False -> canvas
    True -> put(canvas, x, y, color.with_alpha(colour, factor: coverage))
  }
}

/// Fills column `x` from `from` to `to` (in either order), rounded to whole
/// pixels. Each pixel takes `colour_at` of the y of its centre.
pub fn fill_column(
  canvas: Canvas,
  x: Int,
  from: Float,
  to: Float,
  colour_at: fn(Float) -> Rgba,
) -> Canvas {
  let top = float.round(float.min(from, to))
  let bottom = float.round(float.max(from, to))
  use canvas, y <- list.fold(range(top, bottom - 1), canvas)
  put(canvas, x, y, colour_at(int.to_float(y) +. 0.5))
}

/// Materialise the canvas into a row-major `List(List(Rgba))` ready
/// for [`png.encode`](./png.html#encode). Cells that were never
/// written take the canvas background colour.
pub fn to_grid(canvas: Canvas) -> List(List(Rgba)) {
  let xs = range(0, canvas.width - 1)
  range(0, canvas.height - 1)
  |> list.map(fn(y) {
    case dict.get(canvas.pixels, y) {
      Error(Nil) -> list.map(xs, fn(_) { canvas.background })
      Ok(row) -> list.map(xs, pixel_at(row, _, canvas.background))
    }
  })
}

/// Returns the integers from `first` to `last`, both included, or `[]` when
/// `first > last`.
pub fn range(first: Int, last: Int) -> List(Int) {
  case first > last {
    True -> []
    False -> do_range(last, first, [])
  }
}

fn do_range(current: Int, first: Int, acc: List(Int)) -> List(Int) {
  case current < first {
    True -> acc
    False -> do_range(current - 1, first, [current, ..acc])
  }
}

fn pixel_at(row: Dict(Int, Rgba), x: Int, background: Rgba) -> Rgba {
  case dict.get(row, x) {
    Ok(colour) -> colour
    Error(Nil) -> background
  }
}

fn in_bounds(canvas: Canvas, x: Int, y: Int) -> Bool {
  x >= 0 && x < canvas.width && y >= 0 && y < canvas.height
}

fn do_wu_line(
  canvas: Canvas,
  major: Int,
  end_major: Int,
  minor_centre: Float,
  gradient: Float,
  steep: Bool,
  half_thick: Float,
  colour: Rgba,
) -> Canvas {
  case major > end_major {
    True -> canvas
    False -> {
      let updated =
        plot_perpendicular(
          canvas,
          major,
          minor_centre,
          steep,
          half_thick,
          colour,
        )
      do_wu_line(
        updated,
        major + 1,
        end_major,
        minor_centre +. gradient,
        gradient,
        steep,
        half_thick,
        colour,
      )
    }
  }
}

fn plot_perpendicular(
  canvas: Canvas,
  major: Int,
  minor_centre: Float,
  steep: Bool,
  half_thick: Float,
  colour: Rgba,
) -> Canvas {
  let first = float.round(float.floor(minor_centre -. half_thick))
  let last = float.round(float.ceiling(minor_centre +. half_thick))
  use canvas, minor <- list.fold(range(first, last), canvas)
  let coverage = pixel_coverage(int.to_float(minor), minor_centre, half_thick)
  case coverage >. 0.0, steep {
    False, _ -> canvas
    True, True ->
      put(canvas, minor, major, color.with_alpha(colour, factor: coverage))
    True, False ->
      put(canvas, major, minor, color.with_alpha(colour, factor: coverage))
  }
}

// The length two intervals share: the pixel around `pixel_centre`, and the
// stroke around `line_centre`. Zero or less when they do not meet, and at
// most 1.0, the length of a pixel.
fn pixel_coverage(
  pixel_centre: Float,
  line_centre: Float,
  half_thick: Float,
) -> Float {
  float.min(pixel_centre +. 0.5, line_centre +. half_thick)
  -. float.max(pixel_centre -. 0.5, line_centre -. half_thick)
}
