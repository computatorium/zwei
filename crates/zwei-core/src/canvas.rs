//! `zwei.gfx` natives. Drawing calls append to a binary display list that the
//! host replays with Core Graphics.
//!
//! Wire format, little endian: opcode `u8`, then `f32` operands. Strings are
//! `u16` length + UTF-8. A colour is a tag byte: 0 + RGBA, or 1 + alpha + token.
use crate::state::State;
use mlua::{Lua, MultiValue, Table, Value as LV, Variadic};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::rc::Rc;

pub mod op {
    pub const COLOR: u8 = 1;
    pub const RECT: u8 = 3;
    pub const ELLIPSE: u8 = 4;
    pub const LINE: u8 = 5;
    pub const POLY: u8 = 6;
    pub const ARC: u8 = 7;
    pub const TEXT: u8 = 8;
    pub const FONT: u8 = 9;
    pub const WIDTH: u8 = 10;
    pub const PUSH: u8 = 11;
    pub const POP: u8 = 12;
    pub const MOVE: u8 = 13;
    pub const ROTATE: u8 = 14;
    pub const SCALE: u8 = 15;
    pub const SHADOW: u8 = 16;
    pub const SYMBOL: u8 = 17;
    pub const CLIP: u8 = 19;
    pub const PAINT: u8 = 21;
    pub const ALPHA: u8 = 22;
    pub const DASH: u8 = 23;
    pub const CURVE: u8 = 25;
    pub const GLASS: u8 = 26;
    pub const PATH: u8 = 27;
    pub const IMAGE: u8 = 28;
    pub const CAP: u8 = 29;
    pub const JOIN: u8 = 30;
}

#[derive(Clone)]
pub enum Color {
    Rgba([f32; 4]),
    Token(String, f32),
}

type Ctm = [f32; 6];
const IDENTITY: Ctm = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];

#[derive(Default)]
pub struct Canvas {
    rec: RefCell<Vec<u8>>,
    pub out: RefCell<Vec<u8>>,
    drawing: Cell<bool>,
    pub size: Cell<(f32, f32)>,
    pub mouse: Cell<(f32, f32)>,
    stack: RefCell<Vec<(Ctm, bool)>>,
    palette: RefCell<HashMap<String, Color>>,
}

/// Ends the frame even if drawing panics.
struct Done<'a>(&'a Cell<bool>);

impl Drop for Done<'_> {
    fn drop(&mut self) {
        self.0.set(false);
    }
}

impl Canvas {
    /// Record one frame. Nested draws are refused so the outer list stays intact.
    pub fn record(
        &self,
        w: f32,
        h: f32,
        draw: impl FnOnce() -> mlua::Result<bool>,
    ) -> mlua::Result<bool> {
        if self.drawing.replace(true) {
            return Ok(false);
        }
        {
            let mut buffer = self.rec.borrow_mut();
            if buffer.capacity() > 1 << 20 && buffer.len() < buffer.capacity() / 4 {
                buffer.shrink_to(64 * 1024);
            }
            buffer.clear();
            let mut stack = self.stack.borrow_mut();
            stack.clear();
            stack.push((IDENTITY, true));
        }
        self.palette.borrow_mut().clear();
        self.size.set((w, h));
        let res = {
            let _done = Done(&self.drawing);
            draw()
        };
        self.stack.borrow_mut().clear();
        std::mem::swap(&mut *self.rec.borrow_mut(), &mut *self.out.borrow_mut());
        res
    }

    fn buf(&self) -> mlua::Result<Buf<'_>> {
        if !self.drawing.get() {
            return Err(mlua::Error::runtime(
                "gfx: drawing only works inside a draw callback",
            ));
        }
        Ok(Buf(self.rec.borrow_mut()))
    }

    fn top(&self) -> (Ctm, bool) {
        self.stack
            .borrow()
            .last()
            .copied()
            .unwrap_or((IDENTITY, true))
    }

    fn concat(&self, m: Ctm) {
        if let Some((t, _)) = self.stack.borrow_mut().last_mut() {
            let c = *t;
            *t = [
                m[0] * c[0] + m[1] * c[2],
                m[0] * c[1] + m[1] * c[3],
                m[2] * c[0] + m[3] * c[2],
                m[2] * c[1] + m[3] * c[3],
                m[4] * c[0] + m[5] * c[2] + c[4],
                m[4] * c[1] + m[5] * c[3] + c[5],
            ];
        }
    }

    fn local(&self, x: f32, y: f32) -> (f32, f32) {
        let [a, b, c, d, tx, ty] = self.top().0;
        let det = a * d - b * c;
        if !det.is_finite() || det.abs() < 1e-9 {
            return (-1e9, -1e9);
        }
        let (px, py) = (x - tx, y - ty);
        ((d * px - c * py) / det, (a * py - b * px) / det)
    }

    fn over(&self, x: f32, y: f32, w: f32, h: f32, radius: f32) -> bool {
        let (mx, my) = self.mouse.get();
        let (px, py) = self.local(mx, my);
        if !self.top().1 || !(px >= x && px < x + w && py >= y && py < y + h) {
            return false;
        }
        let r = radius.min(w.min(h) / 2.);
        if r <= 0. {
            return true;
        }
        let dx = (px - x - w / 2.).abs() - (w / 2. - r);
        let dy = (py - y - h / 2.).abs() - (h / 2. - r);
        dx.max(0.).powi(2) + dy.max(0.).powi(2) <= r * r
    }

    fn resolve(&self, c: Color) -> Color {
        match &c {
            Color::Token(name, a) => match self.palette.borrow().get(name) {
                Some(Color::Rgba(v)) => Color::Rgba([v[0], v[1], v[2], v[3] * a]),
                Some(Color::Token(n, b)) => Color::Token(n.clone(), a * b),
                None => c,
            },
            _ => c,
        }
    }
}

struct Buf<'a>(std::cell::RefMut<'a, Vec<u8>>);

impl Buf<'_> {
    fn op(&mut self, o: u8) -> &mut Self {
        self.0.push(o);
        self
    }
    fn u8(&mut self, v: u8) -> &mut Self {
        self.0.push(v);
        self
    }
    fn f(&mut self, v: f64) -> &mut Self {
        // NaN/inf reach Swift as Int(_:) traps and invalid geometry.
        let v = if v.is_finite() {
            v.clamp(-1e7, 1e7)
        } else {
            0.0
        };
        self.0.extend_from_slice(&(v as f32).to_le_bytes());
        self
    }
    fn fs(&mut self, vs: &[f64]) -> &mut Self {
        for v in vs {
            self.f(*v);
        }
        self
    }
    fn s(&mut self, s: &str) -> &mut Self {
        let mut end = s.len().min(u16::MAX as usize);
        while !s.is_char_boundary(end) {
            end -= 1;
        }
        self.0.extend_from_slice(&(end as u16).to_le_bytes());
        self.0.extend_from_slice(&s.as_bytes()[..end]);
        self
    }
    fn n(&mut self, vs: &[f64]) -> &mut Self {
        let n = vs.len().min(u16::MAX as usize);
        self.0.extend_from_slice(&(n as u16).to_le_bytes());
        self.fs(&vs[..n])
    }
    fn color(&mut self, c: &Color) -> &mut Self {
        match c {
            Color::Rgba(v) => {
                self.u8(0);
                for x in v {
                    self.f(x.clamp(0.0, 1.0) as f64);
                }
            }
            Color::Token(name, a) => {
                self.u8(1).f(a.clamp(0.0, 1.0) as f64).s(name);
            }
        }
        self
    }
}

fn num(v: Option<&LV>) -> Option<f64> {
    match v {
        Some(LV::Integer(i)) => Some(*i as f64),
        Some(LV::Number(n)) => Some(*n),
        _ => None,
    }
}

fn hex(s: &str) -> Option<[f32; 4]> {
    let h = s.strip_prefix('#')?;
    let p = |i: usize| {
        u8::from_str_radix(h.get(i..i + 2)?, 16)
            .ok()
            .map(|v| v as f32 / 255.0)
    };
    match h.len() {
        6 => Some([p(0)?, p(2)?, p(4)?, 1.0]),
        8 => Some([p(0)?, p(2)?, p(4)?, p(6)?]),
        3 => {
            let q = |i: usize| {
                u8::from_str_radix(h.get(i..i + 1)?, 16)
                    .ok()
                    .map(|v| (v * 17) as f32 / 255.0)
            };
            Some([q(0)?, q(1)?, q(2)?, 1.0])
        }
        _ => None,
    }
}

/// `r, g, b[, a]` · `{r, g, b[, a]}` · `"#rrggbb[aa]"[, a]` · `"token"[, a]`
fn color(args: &[LV]) -> Color {
    match args.first() {
        Some(LV::String(s)) => {
            let s = s.to_string_lossy();
            let a = num(args.get(1)).unwrap_or(1.0) as f32;
            match hex(&s) {
                Some(mut c) => {
                    c[3] *= a;
                    Color::Rgba(c)
                }
                None => Color::Token(s, a),
            }
        }
        Some(LV::Table(t)) => {
            if let Ok(LV::String(_)) = t.raw_get::<LV>(1) {
                let inner = [
                    t.raw_get::<LV>(1).unwrap_or(LV::Nil),
                    t.raw_get::<LV>(2).unwrap_or(LV::Nil),
                ];
                let c = color(&inner);
                return match (c, num(args.get(1))) {
                    (Color::Rgba(mut v), Some(a)) => {
                        v[3] *= a as f32;
                        Color::Rgba(v)
                    }
                    (Color::Token(n, b), Some(a)) => Color::Token(n, b * a as f32),
                    (c, None) => c,
                };
            }
            let g = |i: usize, d: f32| t.raw_get::<Option<f32>>(i).ok().flatten().unwrap_or(d);
            let mut c = [g(1, 0.0), g(2, 0.0), g(3, 0.0), g(4, 1.0)];
            if let Some(a) = num(args.get(1)) {
                c[3] *= a as f32;
            }
            Color::Rgba(c)
        }
        _ => {
            let g = |i: usize, d: f64| num(args.get(i)).unwrap_or(d) as f32;
            Color::Rgba([g(0, 0.0), g(1, 0.0), g(2, 0.0), g(3, 1.0)])
        }
    }
}

fn mode(m: &str) -> u8 {
    u8::from(m == "line")
}

fn opt<T: mlua::FromLua>(t: &Option<Table>, k: &str) -> Option<T> {
    t.as_ref()
        .and_then(|t| t.raw_get::<Option<T>>(k).ok().flatten())
}

pub fn install(lua: &Lua, st: &Rc<State>) -> mlua::Result<()> {
    let g = lua.create_table()?;

    macro_rules! draw {
        ($name:literal, |$c:ident, $b:ident, $args:tt : $ty:ty| $body:expr) => {{
            let state = st.clone();
            g.raw_set(
                $name,
                lua.create_function(move |_: &Lua, $args: $ty| {
                    let $c = &state.canvas;
                    let mut $b = $c.buf()?;
                    $body;
                    Ok(())
                })?,
            )?;
        }};
    }

    draw!("color", |c, b, args: MultiValue| {
        let args: Vec<LV> = args.into_iter().collect();
        if let Some(LV::Table(t)) = args.first() {
            if let Ok(Some(kind)) = t.raw_get::<Option<String>>("kind") {
                let col = |k: &str| c.resolve(color(&[t.raw_get::<LV>(k).unwrap_or(LV::Nil)]));
                let n = |k: &str, d: f64| t.raw_get::<Option<f64>>(k).ok().flatten().unwrap_or(d);
                b.op(op::PAINT).u8(u8::from(kind == "radial")).fs(&[
                    n("angle", 90.0),
                    n("x", 0.5),
                    n("y", 0.5),
                ]);
                b.color(&col("from")).color(&col("to"));
                return Ok(());
            }
        }
        b.op(op::COLOR).color(&c.resolve(color(&args)));
    });
    draw!("alpha", |_c, b, a: f64| b.op(op::ALPHA).f(a));
    draw!("width", |_c, b, w: f64| b.op(op::WIDTH).f(w));
    draw!("dash", |_c, b, (on, off): (Option<f64>, Option<f64>)| {
        let on = on.unwrap_or(0.0);
        b.op(op::DASH).fs(&[on, off.unwrap_or(on)]);
    });
    draw!("cap", |_c, b, k: String| b.op(op::CAP).u8(
        match k.as_str() {
            "butt" => 0,
            "square" => 2,
            _ => 1,
        }
    ));
    draw!("join", |_c, b, k: String| b.op(op::JOIN).u8(
        match k.as_str() {
            "miter" => 0,
            "bevel" => 2,
            _ => 1,
        }
    ));
    draw!("font", |_c,
                   b,
                   (a, weight, design): (
        LV,
        Option<String>,
        Option<String>
    )| {
        let style = match &a {
            LV::String(s) => s.to_string_lossy(),
            _ => String::new(),
        };
        b.op(op::FONT)
            .f(num(Some(&a)).unwrap_or_default())
            .s(&style)
            .s(weight.as_deref().unwrap_or_default())
            .s(design.as_deref().unwrap_or_default());
    });
    draw!("shadow", |c, b, args: MultiValue| {
        let args: Vec<LV> = args.into_iter().collect();
        let col = if args.len() > 3 {
            c.resolve(color(&args[3..]))
        } else {
            Color::Rgba([0.0, 0.0, 0.0, 0.3])
        };
        let g = |i: usize| num(args.get(i)).unwrap_or(0.0);
        b.op(op::SHADOW).fs(&[g(0), g(1), g(2)]).color(&col);
    });
    draw!("push", |c, b, _a: ()| {
        let top = c.top();
        c.stack.borrow_mut().push(top);
        b.op(op::PUSH);
    });
    draw!("pop", |c, b, _a: ()| {
        if c.stack.borrow().len() > 1 {
            c.stack.borrow_mut().pop();
            b.op(op::POP);
        }
    });
    draw!("move", |c, b, (x, y): (f64, f64)| {
        c.concat([1.0, 0.0, 0.0, 1.0, x as f32, y as f32]);
        b.op(op::MOVE).fs(&[x, y]);
    });
    draw!("rotate", |c, b, a: f64| {
        let (s, co) = (a as f32).sin_cos();
        c.concat([co, s, -s, co, 0.0, 0.0]);
        b.op(op::ROTATE).f(a);
    });
    draw!("scale", |c, b, (sx, sy): (f64, Option<f64>)| {
        let sy = sy.unwrap_or(sx);
        c.concat([sx as f32, 0.0, 0.0, sy as f32, 0.0, 0.0]);
        b.op(op::SCALE).fs(&[sx, sy]);
    });
    draw!("clip", |c,
                   b,
                   (x, y, w, h, r): (
        f64,
        f64,
        f64,
        f64,
        Option<f64>
    )| {
        let r = r.unwrap_or(0.0);
        let hit = c.over(x as f32, y as f32, w as f32, h as f32, r as f32);
        if let Some(top) = c.stack.borrow_mut().last_mut() {
            top.1 = hit;
        }
        b.op(op::CLIP).fs(&[x, y, w, h, r]);
    });

    draw!("rect", |_c,
                   b,
                   (m, x, y, w, h, r): (
        String,
        f64,
        f64,
        f64,
        f64,
        Option<f64>
    )| {
        b.op(op::RECT)
            .u8(mode(&m))
            .fs(&[x, y, w, h, r.unwrap_or(0.0)]);
    });
    draw!("circle", |_c, b, (m, x, y, r): (String, f64, f64, f64)| {
        b.op(op::ELLIPSE).u8(mode(&m)).fs(&[x, y, r, r]);
    });
    draw!("ellipse", |_c,
                      b,
                      (m, x, y, rx, ry): (
        String,
        f64,
        f64,
        f64,
        f64
    )| {
        b.op(op::ELLIPSE).u8(mode(&m)).fs(&[x, y, rx, ry]);
    });
    draw!("arc", |_c,
                  b,
                  (m, x, y, r, a1, a2): (
        String,
        f64,
        f64,
        f64,
        f64,
        f64
    )| {
        b.op(op::ARC).u8(mode(&m)).fs(&[x, y, r, a1, a2]);
    });
    draw!("poly", |_c, b, (m, pts): (String, Variadic<f64>)| b
        .op(op::POLY)
        .u8(mode(&m))
        .n(&pts));
    draw!("line", |_c, b, pts: Variadic<f64>| b.op(op::LINE).n(&pts));
    draw!("curve", |_c, b, p: Variadic<f64>| {
        if p.len() >= 8 {
            b.op(op::CURVE).fs(&p[..8]);
        }
    });
    draw!("path", |_c,
                   b,
                   (m, segs, x, y, s): (
        String,
        Table,
        Option<f64>,
        Option<f64>,
        Option<f64>
    )| {
        let v: Vec<f64> = segs.sequence_values::<f64>().flatten().collect();
        b.op(op::PATH)
            .u8(mode(&m))
            .fs(&[x.unwrap_or(0.0), y.unwrap_or(0.0), s.unwrap_or(1.0)])
            .n(&v);
    });
    draw!("text", |_c,
                   b,
                   (s, x, y, o): (
        mlua::LuaString,
        Option<f64>,
        Option<f64>,
        Option<Table>
    )| {
        let align = match opt::<String>(&o, "align").as_deref() {
            Some("center") => 1,
            Some("right") => 2,
            _ => 0,
        };
        let valign = u8::from(opt::<String>(&o, "valign").as_deref() == Some("middle"));
        let lines = opt::<f64>(&o, "lines").unwrap_or(1.0) as u8;
        b.op(op::TEXT)
            .fs(&[
                x.unwrap_or(0.0),
                y.unwrap_or(0.0),
                opt::<f64>(&o, "w").unwrap_or(0.0),
            ])
            .u8(align)
            .u8(valign)
            .u8(lines)
            .s(&s.to_string_lossy());
    });
    draw!("symbol", |_c,
                     b,
                     (name, x, y, size, o): (
        String,
        f64,
        f64,
        Option<f64>,
        Option<Table>
    )| {
        let w = match opt::<String>(&o, "weight").as_deref() {
            Some("light") => 4,
            Some("medium") => 1,
            Some("semibold") => 2,
            Some("bold") => 3,
            Some("heavy") => 5,
            _ => 0,
        };
        b.op(op::SYMBOL)
            .fs(&[x, y, size.unwrap_or(16.0)])
            .u8(w)
            .s(&name);
    });
    draw!("image", |_c,
                    b,
                    (src, x, y, w, h, o): (
        String,
        f64,
        f64,
        Option<f64>,
        Option<f64>,
        Option<Table>
    )| {
        let w = w.unwrap_or(32.0);
        b.op(op::IMAGE)
            .fs(&[x, y, w, h.unwrap_or(w), opt::<f64>(&o, "r").unwrap_or(0.0)])
            .s(&src);
    });
    draw!("glass", |c,
                    b,
                    (x, y, w, h, r, o): (
        f64,
        f64,
        f64,
        f64,
        Option<f64>,
        Option<Table>
    )| {
        let [a, bb, cc, d, tx, ty] = c.top().0.map(f64::from);
        let (gx, gy) = (a * x + cc * y + tx, bb * x + d * y + ty);
        let (w, h, r) = (w * a.abs(), h * d.abs(), r.map(|r| r * a.abs()));
        let clear = opt::<String>(&o, "style").as_deref() == Some("clear");
        let tint = match o.as_ref().map(|t| t.raw_get::<LV>("tint")) {
            Some(Ok(v)) if !v.is_nil() => c.resolve(color(&[v])),
            _ => Color::Rgba([0.0; 4]),
        };
        b.op(op::GLASS)
            .fs(&[gx, gy, w, h, r.unwrap_or(16.0)])
            .u8(u8::from(clear))
            .color(&tint);
    });

    let s = st.clone();
    g.raw_set(
        "palette",
        lua.create_function(move |_, t: Option<Table>| {
            let mut p = s.canvas.palette.borrow_mut();
            p.clear();
            if let Some(t) = t {
                for (k, v) in t.pairs::<String, LV>().flatten() {
                    p.insert(k, color(&[v]));
                }
            }
            Ok(())
        })?,
    )?;
    let s = st.clone();
    g.raw_set(
        "size",
        lua.create_function(move |_, ()| Ok(s.canvas.size.get()))?,
    )?;
    let s = st.clone();
    g.raw_set(
        "mouse",
        lua.create_function(move |_, ()| {
            let (x, y) = s.canvas.mouse.get();
            Ok(s.canvas.local(x, y))
        })?,
    )?;
    let s = st.clone();
    g.raw_set(
        "over",
        lua.create_function(move |_, (x, y, w, h): (f32, f32, f32, f32)| {
            Ok(s.canvas.over(x, y, w, h, 0.0))
        })?,
    )?;
    let s = st.clone();
    g.raw_set(
        "pointer",
        lua.create_function(move |_, (x, y): (f32, f32)| {
            s.canvas.mouse.set((x, y));
            Ok(())
        })?,
    )?;

    lua.globals().raw_set("_zwei_gfx", g)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hit_testing_respects_transforms_clips_and_frame_boundaries() {
        let canvas = Canvas::default();
        canvas.mouse.set((11., 11.));
        canvas
            .record(20., 20., || {
                canvas.concat([1., 0., 0., 1., 10., 10.]);
                assert!(canvas.over(0., 0., 10., 10., 0.));
                assert!(!canvas.over(0., 0., 10., 10., 5.));
                assert!(!canvas.over(0., 0., 1., 1., 0.));
                canvas.stack.borrow_mut().push((IDENTITY, false));
                assert!(!canvas.over(0., 0., 20., 20., 0.));
                canvas.stack.borrow_mut().pop();
                assert!(canvas.over(0., 0., 10., 10., 0.));
                Ok(false)
            })
            .unwrap();
        assert!(!canvas.over(0., 0., 10., 10., 0.));
    }

    #[test]
    fn rgba_is_finite_and_in_range() {
        let list = RefCell::new(Vec::new());
        Buf(list.borrow_mut()).color(&Color::Rgba([f32::NAN, -2., 2., f32::INFINITY]));
        let bytes = list.borrow();
        assert_eq!(bytes.len(), 17);
        for &chunk in bytes[1..].as_chunks::<4>().0 {
            assert!((0.0..=1.0).contains(&f32::from_le_bytes(chunk)));
        }
    }
}
