use super::{Action, Dashboard, Point, hit};
use cpui::{Color, Font, FontWeight, Painter, Path, Rect, StrokeStyle};
use std::f32::consts::{FRAC_PI_2, TAU};

const LEFT: f32 = 20.;
const RIGHT: f32 = 324.;
const SPAN: f32 = RIGHT - LEFT;
const NET: (f32, f32) = (102., 170.);
const CPU: (f32, f32) = (248., 298.);
const CORES: (f32, f32) = (353., 383.);

pub(super) fn inspectable(x: f32, y: f32) -> bool {
    (LEFT..=RIGHT).contains(&x) && [NET, CPU, CORES].iter().any(|&(t, b)| (t..=b).contains(&y))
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
    live: Color,
    paused: Color,
    selected: Color,
}

impl Palette {
    fn new(light: bool) -> Self {
        let pair = |dark, day| Color::hex(if light { day } else { dark });
        Self {
            canvas: pair(0x18191e, 0xedeef1),
            card: pair(0x222329, 0xffffff),
            edge: pair(0x393a41, 0xd8d9df),
            rule: pair(0x35363d, 0xe7e8ed),
            ink: pair(0xf7f8fa, 0x1b1c21),
            sub: pair(0xc8c9d1, 0x494c57),
            dim: pair(0xa3a6b3, 0x666a78),
            track: pair(0x474952, 0xdde0e7),
            blue: pair(0x53b3ff, 0x0576db),
            purple: pair(0xaf9aff, 0x7956dd),
            live: pair(0x5bdaa1, 0x138056),
            paused: pair(0xffbc64, 0x995705),
            selected: pair(0x494b55, 0xffffff),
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
    p.rounded(Rect::new(8., top, 328., bottom - top), 12., c.edge);
    p.rounded(
        Rect::new(8.75, top + 0.75, 326.5, bottom - top - 1.5),
        11.25,
        c.card,
    );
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
fn arrow(p: &mut Painter<'_>, x: f32, y: f32, sign: f32, c: Color) {
    p.line((x, y - 5. * sign), (x, y + 5. * sign), 1.7, c);
    for side in [-1., 1.] {
        p.line((x, y + 5. * sign), (x + 4. * side, y + sign), 1.7, c);
    }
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
        self.header(p, &c);
        let samples = &self.points[self.points.partition_point(|s| s.age > self.seconds as f64)..];
        let mut storage = [Column::default(); 76];
        let cols = &mut storage[..if self.seconds == 60 { 60 } else { 76 }];
        bins(samples, self.seconds, cols);
        self.traffic(p, samples, cols, &c);
        self.cpu(p, samples, cols, &c);
    }

    fn header(&self, p: &mut Painter<'_>, c: &Palette) {
        let over = hit(self.hover.0, self.hover.1);
        p.text(bold(14.), (15., 12.5), "OstataMenu", c.ink);
        if over == Action::Pause {
            p.rounded(Rect::new(102., 9., 62., 24.), 6., c.rule);
        }
        let (status, color) = match (self.paused, over == Action::Pause) {
            (true, true) => ("继续", c.live),
            (true, false) => ("已暂停", c.paused),
            (false, true) => ("暂停", c.paused),
            _ => ("实时", c.live),
        };
        dot(p, 112., 21.5, 3., color);
        p.text(font(11.5), (121., 14.), status, color);
        p.rounded(Rect::new(175., 8.5, 118., 25.), 7., c.edge);
        for (x, secs, title, key) in [
            (175., 60, "1 分钟", Action::Minute),
            (234., 300, "5 分钟", Action::Five),
        ] {
            let active = self.seconds == secs;
            if active || over == key {
                p.rounded(
                    Rect::new(x + 2., 10.5, 55., 21.),
                    5.5,
                    if active { c.selected } else { c.track },
                );
            }
            center(
                p,
                if active { bold(11.5) } else { font(11.5) },
                x + 29.5,
                13.5,
                title,
                if active { c.ink } else { c.sub },
            );
        }
        if over == Action::Menu {
            p.rounded(Rect::new(303., 9., 30., 24.), 6., c.rule);
        }
        for i in 0..3 {
            dot(p, 312. + 6. * i as f32, 21., 1.5, c.ink);
        }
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

    fn traffic(&self, p: &mut Painter<'_>, samples: &[Point], cols: &[Column], c: &Palette) {
        card(p, 42., 203., c);
        p.text(bold(14.), (LEFT, 50.), "网络", c.ink);
        let hover = self.hovered(cols, NET);
        let (up, down) = match &hover {
            Some(h) => {
                p.text(font(11.), (59., 52.), &h.range, c.dim);
                h.column.net.values()
            }
            None => samples.last().map(|s| (s.up, s.down)),
        }
        .unwrap_or((-1., -1.));
        if hit(self.hover.0, self.hover.1) == Action::Interfaces {
            p.rounded(
                Rect::new(
                    305. - p.measure(font(11.5), &self.network),
                    47.,
                    26. + p.measure(font(11.5), &self.network),
                    23.,
                ),
                6.,
                c.rule,
            );
        }
        right(p, font(11.5), 309., 51.5, &self.network, c.sub);
        p.line((315., 57.), (319., 61.), 1.4, c.sub);
        p.line((319., 61.), (323., 57.), 1.4, c.sub);
        for (x, sign, label, value, color) in [
            (LEFT, -1., "上传", up, c.purple),
            (182., 1., "下载", down, c.blue),
        ] {
            arrow(p, x + 5., 84., sign, color);
            p.text(bold(11.5), (x + 14., 76.5), label, c.sub);
            let (number, unit) = rate(value);
            let f = bold(20.);
            p.text(f, (x + 44., 70.5), &number, c.ink);
            p.text(
                font(11.5),
                (x + 48. + p.measure(f, &number), 79.),
                unit,
                c.sub,
            );
        }
        grid(p, NET, c);
        let peak = samples.iter().fold(0.0_f64, |m, v| m.max(v.down).max(v.up));
        let mid = (NET.0 + NET.1) / 2.;
        let half = mid - NET.0 - 1.;
        let step = SPAN / cols.len() as f32;
        for (i, col) in cols.iter().enumerate() {
            let Some((up, down)) = col.net.values() else {
                continue;
            };
            let x = RIGHT - step * (i + 1) as f32 + 0.5;
            for (dir, v, col) in [(-1., up, c.purple), (1., down, c.blue)] {
                if v <= 0. {
                    continue;
                }
                let h = (half * (v / peak.max(1.)) as f32).max(0.75);
                let y = if dir < 0. { mid - 0.5 - h } else { mid + 0.5 };
                p.rect(Rect::new(x, y, step - 1., h), col);
            }
        }
        p.line((LEFT, mid), (RIGHT, mid), 1., c.track);
        if let Some(h) = hover {
            let x = h.center;
            p.line((x, NET.0), (x, NET.1), 1., c.ink);
            dot(p, x, mid, 2.5, c.ink);
        }
        if !samples.iter().any(|s| s.down >= 0.) {
            p.rounded(Rect::new(116., 125., 112., 22.), 4., c.card);
            center(
                p,
                font(11.5),
                172.,
                128.,
                if self.paused {
                    "监控已暂停"
                } else {
                    "等待网络样本"
                },
                c.dim,
            );
        }
        p.text(
            font(10.5),
            (LEFT, 178.),
            format_args!("{} 分钟前", self.seconds / 60),
            c.dim,
        );
        if peak > 0. {
            let (v, u) = rate(peak);
            center(p, font(10.5), 172., 178., &format!("峰值  {v} {u}"), c.dim);
        }
        right(
            p,
            font(10.5),
            RIGHT,
            178.,
            if self.paused { "暂停时" } else { "现在" },
            c.dim,
        );
    }

    fn cpu(&self, p: &mut Painter<'_>, samples: &[Point], cols: &[Column], c: &Palette) {
        card(p, 211., 388., c);
        p.text(bold(14.), (LEFT, 221.), "CPU", c.ink);
        let hover = self.hovered(cols, CPU);
        let (user, system) = match &hover {
            Some(h) => {
                p.text(font(11.), (59., 223.), &h.range, c.dim);
                h.column.cpu.values()
            }
            None => samples.last().map(|s| (s.user, s.system)),
        }
        .unwrap_or((-1., -1.));
        let total = (user + system).min(1.);
        right(p, bold(20.), RIGHT, 216., &pct(total), c.ink);
        grid(p, CPU, c);
        let step = SPAN / cols.len() as f32;
        let height = CPU.1 - CPU.0;
        for (i, col) in cols.iter().enumerate() {
            let Some((u, s)) = col.cpu.values() else {
                continue;
            };
            let x = RIGHT - step * (i + 1) as f32 + 0.5;
            let uh = height * u as f32;
            let sh = height * s as f32;
            p.rect(Rect::new(x, CPU.1 - uh, step - 1., uh), c.blue);
            p.rect(Rect::new(x, CPU.1 - uh - sh, step - 1., sh), c.purple);
        }
        if let Some(h) = hover {
            let x = h.center;
            p.line((x, CPU.0), (x, CPU.1), 1., c.ink);
        }
        if !samples.iter().any(|s| s.user >= 0.) {
            p.rounded(Rect::new(116., 262., 112., 22.), 4., c.card);
            center(
                p,
                font(11.5),
                172.,
                265.,
                if self.paused {
                    "监控已暂停"
                } else {
                    "等待 CPU 样本"
                },
                c.dim,
            );
        }
        for (x, label, value, color) in [
            (20., "用户", user, c.blue),
            (126., "系统", system, c.purple),
            (232., "空闲", 1. - total, c.dim),
        ] {
            dot(p, x + 3.5, 313., 3.25, color);
            p.text(font(11.5), (x + 12., 305.5), label, c.sub);
            p.text(bold(11.5), (x + 40., 305.5), pct(value), c.ink);
        }
        p.line((LEFT, 328.), (RIGHT, 328.), 0.75, c.edge);
        p.text(bold(12.), (LEFT, 335.), "逻辑核心", c.sub);
        let n = self.cores.len();
        if n == 0 {
            right(p, font(11.5), RIGHT, 335., "—", c.dim);
            return;
        }
        let step = SPAN / n as f32;
        let hot =
            (LEFT..=RIGHT).contains(&self.hover.0) && (CORES.0..=CORES.1).contains(&self.hover.1);
        let idx = (((self.hover.0 - LEFT) / step) as usize).min(n - 1);
        let caption = if hot {
            format!("核心 {}    {}", idx + 1, pct(self.cores[idx]))
        } else {
            format!("{n} 核")
        };
        right(
            p,
            font(11.5),
            RIGHT,
            335.,
            &caption,
            if hot { c.ink } else { c.dim },
        );
        for (i, &v) in self.cores.iter().enumerate() {
            let x = LEFT + (i as f32 + 0.5) * step;
            let color = if hot && idx == i {
                c.ink
            } else if v > 0.8 {
                c.purple
            } else {
                c.blue
            };
            if step >= 16. {
                let r = (step * 0.365).min(11.);
                p.circle((x, 367.), r, 2.75, c.track);
                if v > 0. {
                    let mut arc = Path::new();
                    arc.arc(
                        (x, 367.),
                        r,
                        -FRAC_PI_2,
                        -FRAC_PI_2 + TAU * v.min(1.) as f32,
                    );
                    p.stroke_path(&arc, StrokeStyle::new(2.75), color);
                }
            } else {
                let w = (step - 1.).max(0.5);
                p.rect(Rect::new(x - w / 2., 357., w, 20.), c.track);
                if v > 0. {
                    let h = 20. * v as f32;
                    p.rect(Rect::new(x - w / 2., 377. - h, w, h), color);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(age: f64, load: f64) -> Point {
        Point {
            age,
            user: load,
            system: 0.,
            up: 0.,
            down: load * 1000.,
        }
    }

    #[test]
    fn hover_reads_the_whole_interval_for_cpu_and_traffic() {
        let samples = [sample(6., -1.), sample(3., 0.1), sample(0., 0.9)];
        let mut cols = [Column::default(); 60];
        bins(&samples, 60, &mut cols);
        let x = RIGHT - SPAN * 2.5 / 60.;
        let mut d = Dashboard {
            seconds: 60,
            hover: (x, CPU.0),
            ..Default::default()
        };
        let h = d.hovered(&cols, CPU).unwrap();
        assert_eq!(h.range, "2–3 秒前");
        assert_eq!(h.center, x);
        assert_eq!(h.column.cpu.values(), Some((0.9, 0.)));
        assert!(d.hovered(&cols, NET).is_none());
        d.hover.1 = NET.1;
        let h = d.hovered(&cols, NET).unwrap();
        assert_eq!(h.column.net.values(), Some((0., 900.)));
    }

    #[test]
    fn five_minute_hover_shows_the_weighted_column_at_the_edges() {
        let samples = [
            sample(6., -1.),
            sample(5., 0.1),
            sample(4., 0.1),
            sample(3., 0.1),
            sample(2., 0.1),
            sample(1., 0.1),
            sample(0., 1.),
        ];
        let mut cols = [Column::default(); 76];
        bins(&samples, 300, &mut cols);
        let mut d = Dashboard {
            seconds: 300,
            hover: (RIGHT, CPU.1),
            ..Default::default()
        };
        for x in [RIGHT, RIGHT - 2.] {
            d.hover.0 = x;
            let h = d.hovered(&cols, CPU).unwrap();
            assert_eq!(h.center, RIGHT - 2.);
            assert_eq!(h.range, "0.0–3.9 秒前");
            assert_eq!(pct(h.column.cpu.values().unwrap().0), "32.8%");
        }
        d.hover.0 = LEFT;
        let h = d.hovered(&cols, CPU).unwrap();
        assert_eq!(h.center, LEFT + 2.);
        assert_eq!(h.range, "296.1–300.0 秒前");
        assert_eq!(h.column.cpu.values(), None);
        d.hover.0 = LEFT - 0.1;
        assert!(d.hovered(&cols, CPU).is_none());
    }

    #[test]
    fn hover_does_not_bridge_a_pause_between_different_sampling_periods() {
        let samples = [
            sample(7., -1.),
            sample(4., 0.1),
            sample(1., -1.),
            sample(0., 0.9),
        ];
        let mut cols = [Column::default(); 60];
        bins(&samples, 60, &mut cols);
        let mut d = Dashboard {
            seconds: 60,
            ..Default::default()
        };
        for (age, expected) in [(0.5, Some(0.9)), (1.5, None), (3.5, None), (4.5, Some(0.1))] {
            d.hover = (RIGHT - SPAN * age / 60., CPU.0);
            let h = d.hovered(&cols, CPU).unwrap();
            assert_eq!(h.column.cpu.values().map(|v| v.0), expected);
            assert_eq!(
                h.column.net.values().map(|v| v.1),
                expected.map(|v| v * 1000.)
            );
        }
    }

    #[test]
    fn rate_units_round_cleanly() {
        assert_eq!(rate(-1.), ("—".to_owned(), ""));
        assert_eq!(rate(0.), ("0".to_owned(), "B/s"));
        assert_eq!(rate(999_950.), ("1.0".to_owned(), "MB/s"));
        assert_eq!(rate(4_500_000_000.), ("4.5".to_owned(), "GB/s"));
    }
    #[test]
    fn controls_and_graphs_do_not_overlap() {
        assert!(hit(263., 21.) == Action::Five);
        assert!(hit(204., 21.) == Action::Minute);
        assert!(hit(129., 21.) == Action::Pause);
        assert!(hit(318., 21.) == Action::Menu);
        assert!(hit(243., 58.) == Action::Interfaces);
        for y in [124., 277., 367.] {
            assert!(hit(259., y) == Action::Inspect);
        }
        for y in [80., 186., 235., 311., 343.] {
            assert!(hit(259., y) == Action::None);
        }
    }
    #[test]
    fn columns_weight_elapsed_time_and_keep_missing_network_separate() {
        let samples = [
            Point {
                age: 3.,
                up: -1.,
                down: -1.,
                user: -1.,
                system: -1.,
            },
            Point {
                age: 1.,
                up: -1.,
                down: -1.,
                user: 0.5,
                system: 0.25,
            },
            Point {
                age: 0.,
                up: 300.,
                down: 120.,
                user: 0.2,
                system: 0.4,
            },
        ];
        let mut cols = [Column::default(); 2];
        bins(&samples, 4, &mut cols);
        assert_eq!(cols[0].net.values(), Some((300., 120.)));
        assert_eq!(cols[1].net.values(), None);
        assert_eq!(cols[0].cpu.values(), Some((0.35, 0.325)));
        assert_eq!(cols[1].cpu.values(), Some((0.5, 0.25)));
        assert_eq!(cols[1].cpu.seconds, 1.);
    }
}
