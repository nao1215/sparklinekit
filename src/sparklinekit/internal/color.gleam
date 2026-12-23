//// Internal colour helpers: the colours the renderers accept, hex parsing
//// into 8-bit RGBA, and the inverse `Rgba -> "#rrggbbaa"` conversion used
//// when the renderers derive a tint from a base colour.
////
//// This module is intentionally private. Anything here may change
//// between minor versions.

import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam/string

/// Opaque 8-bit-per-channel RGBA value.
pub type Rgba {
  Rgba(r: Int, g: Int, b: Int, a: Int)
}

/// A colour the renderers accept, already checked.
pub type Paint {
  /// A hex colour. `text` is written into SVG output as the caller gave
  /// it, and `rgba` is what PNG output draws.
  Hex(text: String, rgba: Rgba)
  /// The CSS `currentColor`, at `opacity`. PNG output has no surrounding
  /// colour and draws it black.
  CurrentColor(opacity: Float)
  /// `none`: nothing is drawn.
  NoPaint
}

/// Reads `#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`, `none` and
/// `currentColor`. The keywords are matched without regard to ASCII case.
pub fn parse_paint(value: String) -> Result(Paint, Nil) {
  case string.lowercase(value) {
    "none" -> Ok(NoPaint)
    "currentcolor" -> Ok(CurrentColor(opacity: 1.0))
    _ -> parse_hex(value) |> result.map(Hex(text: value, rgba: _))
  }
}

/// The pixel colour of `paint` in PNG output.
pub fn paint_rgba(paint: Paint) -> Rgba {
  case paint {
    Hex(rgba:, ..) -> rgba
    CurrentColor(opacity:) -> with_alpha(black, factor: opacity)
    NoPaint -> transparent
  }
}

/// How SVG output writes `paint`: a colour without alpha, and an opacity
/// for the `fill-opacity`, `stroke-opacity` or `stop-opacity` attribute.
/// SVG 1.1 has no `#rgba` or `#rrggbbaa`, so those are written as
/// `#rrggbb` and an opacity; other hex colours are written as given.
pub fn svg_colour(paint: Paint) -> #(String, Float) {
  case paint {
    Hex(text:, rgba:) ->
      case string.length(text) {
        5 | 9 -> #(
          string.slice(to_hex_rgba(rgba), 0, 7),
          int.to_float(rgba.a) /. 255.0,
        )
        _ -> #(text, 1.0)
      }
    CurrentColor(opacity:) -> #("currentColor", opacity)
    NoPaint -> #("none", 1.0)
  }
}

/// `paint` with its opacity multiplied by `factor`.
pub fn fade(paint: Paint, factor factor: Float) -> Paint {
  case paint {
    Hex(rgba:, ..) -> {
      let rgba = with_alpha(rgba, factor:)
      Hex(text: to_hex_rgba(rgba), rgba:)
    }
    CurrentColor(opacity:) ->
      CurrentColor(opacity: float.clamp(opacity *. factor, min: 0.0, max: 1.0))
    NoPaint -> NoPaint
  }
}

// What `currentColor` is drawn as in PNG output.
const black: Rgba = Rgba(0, 0, 0, 255)

// What `none` is drawn as in PNG output.
const transparent: Rgba = Rgba(0, 0, 0, 0)

/// Parse a `#RGB`, `#RGBA`, `#RRGGBB`, or `#RRGGBBAA` string into an
/// `Rgba`. Returns `Error(Nil)` for any other shape. A single digit `d`
/// stands for `dd`, which is `d * 17`.
fn parse_hex(value: String) -> Result(Rgba, Nil) {
  case string.starts_with(value, "#") {
    False -> Error(Nil)
    True ->
      case
        string.drop_start(value, 1)
        |> string.to_graphemes
        |> list.try_map(parse_nibble)
      {
        Ok([r, g, b]) -> Ok(Rgba(r * 17, g * 17, b * 17, 255))
        Ok([r, g, b, a]) -> Ok(Rgba(r * 17, g * 17, b * 17, a * 17))
        Ok([r1, r0, g1, g0, b1, b0]) ->
          Ok(Rgba(r1 * 16 + r0, g1 * 16 + g0, b1 * 16 + b0, 255))
        Ok([r1, r0, g1, g0, b1, b0, a1, a0]) ->
          Ok(Rgba(r1 * 16 + r0, g1 * 16 + g0, b1 * 16 + b0, a1 * 16 + a0))
        Ok(_) | Error(Nil) -> Error(Nil)
      }
  }
}

/// Render an `Rgba` as `#rrggbbaa`.
pub fn to_hex_rgba(rgba: Rgba) -> String {
  let Rgba(r, g, b, a) = rgba
  "#" <> two_hex(r) <> two_hex(g) <> two_hex(b) <> two_hex(a)
}

/// Multiply the alpha channel by `factor` (clamped to `[0.0, 1.0]`)
/// to produce a translucent variant of `rgba`.
pub fn with_alpha(rgba: Rgba, factor factor: Float) -> Rgba {
  let factor = float.clamp(factor, min: 0.0, max: 1.0)
  Rgba(..rgba, a: float.round(int.to_float(rgba.a) *. factor))
}

/// Alpha-blend `front` over `back`. Both are 8-bit RGBA, and so is the
/// result.
pub fn over(front: Rgba, back: Rgba) -> Rgba {
  let front_alpha = int.to_float(front.a) /. 255.0
  let back_alpha = int.to_float(back.a) /. 255.0
  let alpha = front_alpha +. back_alpha *. { 1.0 -. front_alpha }
  let blend = fn(front_channel, back_channel) {
    blend_channel(front_channel, back_channel, front_alpha, back_alpha, alpha)
  }
  case alpha <=. 0.0 {
    True -> transparent
    False ->
      Rgba(
        r: blend(front.r, back.r),
        g: blend(front.g, back.g),
        b: blend(front.b, back.b),
        a: float.round(alpha *. 255.0),
      )
  }
}

fn blend_channel(
  front: Int,
  back: Int,
  front_alpha: Float,
  back_alpha: Float,
  alpha: Float,
) -> Int {
  let front = int.to_float(front) *. front_alpha
  let back = int.to_float(back) *. back_alpha *. { 1.0 -. front_alpha }
  float.round({ front +. back } /. alpha)
}

fn parse_nibble(grapheme: String) -> Result(Int, Nil) {
  case string.lowercase(grapheme) {
    "0" -> Ok(0)
    "1" -> Ok(1)
    "2" -> Ok(2)
    "3" -> Ok(3)
    "4" -> Ok(4)
    "5" -> Ok(5)
    "6" -> Ok(6)
    "7" -> Ok(7)
    "8" -> Ok(8)
    "9" -> Ok(9)
    "a" -> Ok(10)
    "b" -> Ok(11)
    "c" -> Ok(12)
    "d" -> Ok(13)
    "e" -> Ok(14)
    "f" -> Ok(15)
    _ -> Error(Nil)
  }
}

fn two_hex(channel: Int) -> String {
  int.to_base16(channel) |> string.lowercase |> string.pad_start(2, "0")
}
