mod cpu;
mod memory;
mod processes;
#[cfg(test)]
mod tests;

use super::{Action, Dashboard, Page, Point, hit};
use cpui::{
    Color, ColorStop, FillRule, Font, FontWeight, GradientShape, IconName, LineJoin, Painter, Path,
    Rect, StrokeStyle,
};
use std::f32::consts::{FRAC_PI_2, TAU};

const LEFT: f32 = 24.;
const RIGHT: f32 = 344.;
const SPAN: f32 = RIGHT - LEFT;
const NET: (f32, f32) = (113., 170.);
const CPU: (f32, f32) = (435., 482.);
const CORES: (f32, f32) = (533., 563.);
const MEMORY: (f32, f32) = (271., 321.);

pub(super) fn inspectable(x: f32, y: f32, page: Page) -> bool {
    let bands: &[_] = match page {
        Page::Memory => &[MEMORY],
        Page::Cpu => &[cpu::HISTORY, cpu::GROUPS],
        Page::Overview => &[NET],
    };
    (LEFT..=RIGHT).contains(&x) && bands.iter().any(|&(t, b)| (t..=b).contains(&y))
}

struct Palette {
    canvas: Color,
    card: Color,
    edge: Color,
    rule: Color,
    ink: Color,
    sub: Color,
    dim: Color,
    track: Color,
    blue: Color,
    purple: Color,
    pink: Color,
    live: Color,
    paused: Color,
    selected: Color,
}

impl Palette {
    fn new(light: bool) -> Self {
        let pair = |dark, day| Color::hex(if light { day } else { dark });
        Self {
            canvas: pair(0x16171e, 0xeef0f5),
            card: pair(0x21232e, 0xffffff),
            edge: pair(0x373a48, 0xd5dae4),
            rule: pair(0x343746, 0xe7eaf0),
            ink: pair(0xf7f8fe, 0x191d2b),
            sub: pair(0xc9cddd, 0x474f63),
            dim: pair(0x9da4bc, 0x646d82),
            track: pair(0x424657, 0xdfe4ee),
            blue: pair(0x579eff, 0x2373ed),
            purple: pair(0xb197ff, 0x8451e8),
            pink: pair(0xfc73ae, 0xda367a),
            live: pair(0x56d8a1, 0x087d58),
            paused: pair(0xffbb67, 0xa75d05),
            selected: pair(0x4a4e60, 0xffffff),
        }
    }
}

fn font(size: f32) -> Font {
    Font::ui(size).tabular_nums()
}
fn bold(size: f32) -> Font {
    font(size).weight(FontWeight::SEMIBOLD)
}
fn right(p: &mut Painter<'_>, f: Font, x: f32, y: f32, s: &str, c: Color) {
    p.text(f, (x - p.measure(f, s), y), s, c);
}
fn center(p: &mut Painter<'_>, f: Font, x: f32, y: f32, s: &str, c: Color) {
    p.text(f, (x - p.measure(f, s) / 2., y), s, c);
}
fn dot(p: &mut Painter<'_>, x: f32, y: f32, r: f32, c: Color) {
    p.rounded(Rect::new(x - r, y - r, r * 2., r * 2.), r, c);
}
fn card(p: &mut Painter<'_>, top: f32, bottom: f32, c: &Palette) {
    p.rounded(Rect::new(10., top, 348., bottom - top), 13., c.edge);
    p.rounded(
        Rect::new(10.75, top + 0.75, 346.5, bottom - top - 1.5),
        12.25,
        c.card,
    );
}
fn heading(p: &mut Painter<'_>, top: f32, icon: IconName, title: &str, color: Color, c: &Palette) {
    p.icon(icon, Rect::new(LEFT - 1., top + 11., 17., 17.), color);
    p.text(bold(14.), (LEFT + 22., top + 10.), title, c.ink);
}
fn grid(p: &mut Painter<'_>, (y, bottom): (f32, f32), c: &Palette) {
    for i in 0..=2 {
        let y = y + (bottom - y) * i as f32 / 2.;
        p.line((LEFT, y), (RIGHT, y), 0.5, c.rule);
    }
    for i in 1..4 {
        let x = LEFT + SPAN * i as f32 / 4.;
        p.line((x, y), (x, bottom), 0.5, c.rule);
    }
}

// Draw a contiguous trace. Missing intervals are split by the caller.
fn trace(p: &mut Painter<'_>, points: &[(f32, f32)], baseline: f32, extent: f32, color: Color) {
    let (Some(&(start, y)), Some(&(end, _))) = (points.first(), points.last()) else {
        return;
    };
    if points.len() == 1 {
        dot(p, start, y, 1.8, color);
        return;
    }
    let mut path = Path::new();
    path.move_to(start, y);
    for &(x, y) in &points[1..] {
        path.line_to(x, y);
    }
    p.stroke_path(&path, StrokeStyle::new(1.45).join(LineJoin::Round), color);
    path.line_to(end, baseline).line_to(start, baseline).close();
    p.fill_path_gradient(
        &path,
        FillRule::NonZero,
        GradientShape::Linear(if extent < baseline { 180. } else { 0. }),
        &[
            ColorStop::new(color.alpha(0.4), 0.),
            ColorStop::new(color.alpha(0.045), 1.),
        ],
        Rect::new(LEFT, extent.min(baseline), SPAN, (extent - baseline).abs()),
    );
}
fn rate(v: f64) -> (String, &'static str) {
    if !v.is_finite() || v < 0. {
        return ("—".into(), "");
    }
    let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"];
    let mut n = v;
    let mut i = 0;
    while n >= 999.5 && i < units.len() - 1 {
        n /= 1000.;
        i += 1;
    }
    let number = if n >= 99.95 || i == 0 {
        format!("{n:.0}")
    } else {
        format!("{n:.1}")
    };
    (number, units[i])
}
fn pct(v: f64) -> String {
    if (0.0..=1.0).contains(&v) {
        format!("{:.1}%", v * 100.)
    } else {
        "—".into()
    }
}
// Integrate each sample over the period it represents. CPU and network can have
// independent gaps. A 3-second background sample covers three 1-second columns.
#[derive(Clone, Copy, Default)]
struct Pair {
    a: f64,
    b: f64,
    seconds: f64,
}
impl Pair {
    fn add(&mut self, a: f64, b: f64, secs: f64) {
        if a >= 0. && b >= 0. {
            self.a += a * secs;
            self.b += b * secs;
            self.seconds += secs;
        }
    }
    fn values(self) -> Option<(f64, f64)> {
        (self.seconds > 0.).then(|| (self.a / self.seconds, self.b / self.seconds))
    }
}
#[derive(Clone, Copy, Default)]
struct Column {
    net: Pair,
    cpu: Pair,
}

struct Hover<'a> {
    column: &'a Column,
    center: f32,
    range: String,
}

fn bins(samples: &[Point], seconds: u32, cols: &mut [Column]) {
    let span = seconds as f64 / cols.len() as f64;
    let mut older = seconds as f64;
    for s in samples {
        let first = (s.age / span).floor() as usize;
        let end = (older / span).ceil() as usize;
        for (i, b) in cols.iter_mut().enumerate().take(end).skip(first) {
            let overlap = older.min((i + 1) as f64 * span) - s.age.max(i as f64 * span);
            if overlap <= 0. {
                continue;
            }
            b.net.add(s.up, s.down, overlap);
            b.cpu.add(s.user, s.system, overlap);
        }
        older = s.age;
    }
}

impl Dashboard {
    pub(super) fn draw(&self, p: &mut Painter<'_>) {
        let (w, h) = p.size();
        let c = Palette::new(self.light);
        p.rect(Rect::new(0., 0., w, h), c.canvas);
        p.opaque();
        let over = hit(self.hover.0, self.hover.1, self.page);
        self.header(p, over, &c);
        let samples = &self.points[self.points.partition_point(|s| s.age > self.seconds as f64)..];
        if self.page == Page::Memory {
            self.memory_card(p, 48., false, &c);
            self.memory_history(p, samples, &c);
            self.process_list(p, &c);
        } else {
            let mut storage = [Column::default(); 76];
            let cols = &mut storage[..if self.seconds == 60 { 60 } else { 76 }];
            bins(samples, self.seconds, cols);
            if self.page == Page::Cpu {
                self.cpu_history(p, samples, cols, &c);
                self.core_groups(p, &c);
                self.process_list(p, &c);
            } else {
                self.traffic(p, samples, cols, &c);
                self.memory_card(p, 210., over == Action::Memory, &c);
                self.cpu_overview(p, samples, cols, &c);
            }
        }
    }

    fn header(&self, p: &mut Painter<'_>, over: Action, c: &Palette) {
        if self.page != Page::Overview {
            let color = if over == Action::Back { c.ink } else { c.blue };
            p.icon(IconName::ChevronLeft, Rect::new(11., 14., 20., 20.), color);
            p.text(bold(13.), (33., 15.5), "返回总览", color);
        } else {
            for (i, height) in [8., 16., 11., 20.].into_iter().enumerate() {
                p.rounded(
                    Rect::new(16. + i as f32 * 4.5, 24. - height * 0.5, 3., height),
                    1.5,
                    if i == 3 { c.live } else { c.blue },
                );
            }
            p.text(bold(14.5), (40., 14.), "oStatMenu", c.ink);
        }
        let (label, color) = match (self.paused, over == Action::Pause) {
            (true, true) => ("继续", c.live),
            (true, false) => ("已暂停", c.paused),
            (false, true) => ("暂停", c.paused),
            _ => ("实时", c.live),
        };
        let width = p.measure(font(11.5), label);
        p.rounded(
            Rect::new(129., 13., width + 26., 22.),
            11.,
            color.alpha(0.115),
        );
        dot(p, 140., 24., 3., color);
        p.text(font(11.5), (148., 16.5), label, color);
        p.rounded(Rect::new(198., 10.5, 120., 27.), 8., c.edge);
        for (x, secs, title, key) in [
            (198., 60, "1 分钟", Action::Minute),
            (258., 300, "5 分钟", Action::Five),
        ] {
            let active = self.seconds == secs;
            if active || over == key {
                p.rounded(
                    Rect::new(x + 2., 12.5, 56., 23.),
                    6.,
                    if active { c.selected } else { c.track },
                );
            }
            center(
                p,
                if active { bold(11.5) } else { font(11.5) },
                x + 30.,
                16.5,
                title,
                if active { c.ink } else { c.sub },
            );
        }
        if over == Action::Menu {
            dot(p, 341., 24., 13., c.edge);
        }
        for i in 0..3 {
            dot(p, 335. + i as f32 * 6., 24., 1.55, c.ink);
        }
    }

    fn axis(&self, p: &mut Painter<'_>, y: f32, caption: &str, c: &Palette) {
        p.text(
            font(10.5),
            (LEFT, y),
            format_args!("{} 分钟前", self.seconds / 60),
            c.dim,
        );
        center(p, font(10.5), 184., y, caption, c.dim);
        right(
            p,
            font(10.5),
            RIGHT,
            y,
            if self.paused { "暂停时" } else { "现在" },
            c.dim,
        );
    }

    fn hovered<'a>(&self, cols: &'a [Column], (top, bottom): (f32, f32)) -> Option<Hover<'a>> {
        let (x, y) = self.hover;
        if !(LEFT..=RIGHT).contains(&x) || !(top..=bottom).contains(&y) {
            return None;
        }
        // Column zero is the rightmost (newest). The left edge belongs to the oldest.
        let step = SPAN / cols.len() as f32;
        let i = (((RIGHT - x) / step) as usize).min(cols.len() - 1);
        let span = self.seconds as f64 / cols.len() as f64;
        let start = i as f64 * span;
        let end = (i + 1) as f64 * span;
        let digits = usize::from(self.seconds == 300);
        Some(Hover {
            column: &cols[i],
            center: RIGHT - step * (i as f32 + 0.5),
            range: format!("{start:.digits$}–{end:.digits$} 秒前"),
        })
    }

    fn pending(&self, p: &mut Painter<'_>, (top, bottom): (f32, f32), label: &str, c: &Palette) {
        let y = (top + bottom) * 0.5;
        let label = if self.paused {
            "监控已暂停"
        } else {
            label
        };
        let x = (LEFT + RIGHT) * 0.5;
        let span = p.measure(font(11.5), label) * 0.5 + 9.;
        p.rect(Rect::new(x - span, y - 11., 2. * span, 22.), c.card);
        center(p, font(11.5), x, y - 8., label, c.dim);
    }

    fn traffic(&self, p: &mut Painter<'_>, samples: &[Point], cols: &[Column], c: &Palette) {
        card(p, 48., 202., c);
        heading(p, 48., IconName::Globe, "网络", c.blue, c);
        let hover = self.hovered(cols, NET);
        let (up, down) = match &hover {
            Some(h) => h.column.net.values(),
            None => samples.last().map(|s| (s.up, s.down)),
        }
        .unwrap_or((-1., -1.));
        let interface_color = if hit(self.hover.0, self.hover.1, self.page) == Action::Interfaces {
            c.blue
        } else {
            c.sub
        };
        right(
            p,
            font(11.5),
            RIGHT - 17.,
            60.,
            &self.network,
            interface_color,
        );
        p.icon(
            IconName::ChevronDown,
            Rect::new(RIGHT - 14., 60., 15., 15.),
            interface_color,
        );
        for (x, icon, label, value, color) in [
            (LEFT, IconName::ArrowUp, "上传", up, c.purple),
            (194., IconName::ArrowDown, "下载", down, c.blue),
        ] {
            let (number, unit) = rate(value);
            p.icon(icon, Rect::new(x - 2., 84., 17., 17.), color);
            p.text(font(11.5), (x + 17., 85.), label, c.sub);
            p.text(bold(21.), (x + 46., 77.), &number, c.ink);
            p.text(
                font(11.),
                (x + 50. + p.measure(bold(21.), &number), 88.),
                unit,
                c.dim,
            );
        }
        p.line((184., 82.), (184., 102.), 0.75, c.edge);
        grid(p, NET, c);
        let peak = samples.iter().fold(0.0_f64, |m, v| m.max(v.down).max(v.up));
        let mid = (NET.0 + NET.1) / 2.;
        let step = SPAN / cols.len() as f32;
        for (direction, color) in [(-1., c.purple), (1., c.blue)] {
            let mut points = Vec::with_capacity(cols.len());
            let base = mid + direction;
            let edge = mid + direction * ((NET.1 - NET.0) * 0.5 - 1.);
            for (i, col) in cols.iter().enumerate().rev() {
                if let Some((up, down)) = col.net.values() {
                    let value = if direction < 0. { up } else { down };
                    points.push((
                        RIGHT - step * (i as f32 + 0.5),
                        base + (edge - base) * (value / peak.max(1.)) as f32,
                    ));
                } else if !points.is_empty() {
                    trace(p, &points, base, edge, color);
                    points.clear();
                }
            }
            trace(p, &points, base, edge, color);
        }
        p.line((LEFT, mid), (RIGHT, mid), 0.5, c.track);
        let caption = if let Some(h) = hover {
            p.line((h.center, NET.0), (h.center, NET.1), 1., c.sub);
            dot(p, h.center, mid, 2.5, c.ink);
            h.range
        } else if peak > 0. {
            let (v, u) = rate(peak);
            format!("峰值  {v} {u}")
        } else {
            String::new()
        };
        if !cols.iter().any(|col| col.net.seconds > 0.) {
            self.pending(p, NET, "等待网络样本", c);
        }
        self.axis(p, 178., &caption, c);
    }
}
