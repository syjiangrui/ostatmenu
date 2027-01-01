use super::*;
use crate::Core;

pub(super) const HISTORY: (f32, f32) = (90., 145.);
pub(super) const GROUPS: (f32, f32) = (222., 343.);

fn frequency(cores: impl Iterator<Item = Core>) -> String {
    let mut active = 0.;
    let mut weighted = 0.;
    let mut idle = false;
    for core in cores {
        if core.ghz < 0. {
            continue;
        }
        idle |= core.ghz == 0.;
        weighted += core.ghz * core.active_ticks as f64;
        active += core.active_ticks as f64;
    }
    if active > 0. {
        format!("{:.2} GHz", weighted / active)
    } else if idle {
        "空闲".into()
    } else {
        "—".into()
    }
}

fn indicator(
    p: &mut Painter<'_>,
    (x, y): (f32, f32),
    step: f32,
    v: f64,
    color: Color,
    c: &Palette,
    numbered: bool,
) {
    if step >= if numbered { 23. } else { 16. } {
        let r = if numbered {
            (step * 0.4).min(13.5)
        } else {
            (step * 0.36).min(10.)
        };
        p.circle((x, y), r, 2.8, c.track);
        if v > 0. {
            let mut arc = Path::new();
            arc.arc((x, y), r, -FRAC_PI_2, -FRAC_PI_2 + TAU * v.min(1.) as f32);
            p.stroke_path(&arc, StrokeStyle::new(2.8), color);
        } else if v < 0. {
            p.line((x - 2., y - r), (x + 2., y - r), 2.8, c.dim);
        }
    } else {
        let width = (step - 1.).max(0.5);
        let left = x - width / 2.;
        p.rect(Rect::new(left, y - 10., width, 20.), c.track);
        if v > 0. {
            let h = 20. * v as f32;
            p.rect(Rect::new(left, y + 10. - h, width, h), color);
        }
    }
}

impl Dashboard {
    pub(super) fn cpu_history(
        &self,
        p: &mut Painter<'_>,
        samples: &[Point],
        cols: &[Column],
        c: &Palette,
    ) {
        let detail = self.page == Page::Cpu;
        let (top, bottom, bounds) = if detail {
            (48., 178., HISTORY)
        } else {
            (394., 570., CPU)
        };
        card(p, top, bottom, c);
        heading(p, top, IconName::Cpu, "CPU", c.blue, c);
        let hover = self.hovered(cols, bounds);
        let (user, system) = match &hover {
            Some(h) => h.column.cpu.values(),
            None => samples.last().map(|s| (s.user, s.system)),
        }
        .unwrap_or((-1., -1.));
        let total = (user + system).min(1.);
        if detail {
            p.text(bold(21.), (85., top + 4.5), pct(total), c.ink);
            if let Some(h) = &hover {
                right(p, font(11.5), RIGHT, top + 12., &h.range, c.sub);
            } else {
                let avg = frequency(self.cores.iter().copied());
                right(
                    p,
                    font(11.5),
                    RIGHT - p.measure(bold(15.), &avg) - 9.,
                    top + 12.,
                    "活跃均频",
                    c.dim,
                );
                right(p, bold(15.), RIGHT, top + 9., &avg, c.ink);
            }
        } else {
            let hot = hit(self.hover.0, self.hover.1, self.page) == Action::Cpu;
            if let Some(h) = &hover {
                p.text(font(11.), (86., 407.), &h.range, c.dim);
            }
            right(p, bold(21.), RIGHT - 17., 398.5, &pct(total), c.ink);
            p.icon(
                IconName::ChevronRight,
                Rect::new(RIGHT - 13., 405.5, 16., 16.),
                if hot { c.blue } else { c.sub },
            );
        }
        grid(p, bounds, c);
        let step = SPAN / cols.len() as f32;
        let height = bounds.1 - bounds.0;
        for (i, col) in cols.iter().enumerate() {
            let Some((u, s)) = col.cpu.values() else {
                continue;
            };
            let x = RIGHT - step * (i + 1) as f32 + 0.5;
            let uh = height * u as f32;
            let sh = height * s as f32;
            p.rect(Rect::new(x, bounds.1 - uh, step - 1., uh), c.blue);
            p.rect(Rect::new(x, bounds.1 - uh - sh, step - 1., sh), c.purple);
        }
        if let Some(h) = hover {
            p.line((h.center, bounds.0), (h.center, bounds.1), 1., c.ink);
        }
        if !cols.iter().any(|col| col.cpu.seconds > 0.) {
            self.pending(p, bounds, "等待 CPU 样本", c);
        }
        for (x, label, value, color) in [
            (LEFT, "用户", user, c.blue),
            (139., "系统", system, c.purple),
            (254., "空闲", 1. - total, c.dim),
        ] {
            dot(p, x + 3.5, bounds.1 + 16., 3.25, color);
            p.text(font(11.5), (x + 12., bounds.1 + 8.5), label, c.sub);
            p.text(bold(11.5), (x + 42., bounds.1 + 8.5), pct(value), c.ink);
        }
    }

    pub(super) fn core_at(&self, (x, y): (f32, f32)) -> Option<usize> {
        let n = self.cores.len();
        if n == 0 || !(LEFT..=RIGHT).contains(&x) || !(CORES.0..=CORES.1).contains(&y) {
            return None;
        }
        Some((((x - LEFT) / (SPAN / n as f32)) as usize).min(n - 1))
    }

    pub(super) fn cpu_overview(
        &self,
        p: &mut Painter<'_>,
        samples: &[Point],
        cols: &[Column],
        c: &Palette,
    ) {
        self.cpu_history(p, samples, cols, c);
        p.line((LEFT, 513.), (RIGHT, 513.), 0.75, c.edge);
        p.text(font(11.5), (LEFT, 520.), "逻辑核心", c.sub);
        let n = self.cores.len();
        if n == 0 {
            right(p, font(11.5), RIGHT, 520., "—", c.dim);
            return;
        }
        let step = SPAN / n as f32;
        let selected = self.core_at(self.hover);
        let caption = if let Some(idx) = selected {
            format!("核心 {}    {}", idx + 1, pct(self.cores[idx].load))
        } else {
            format!("{n} 核")
        };
        right(
            p,
            font(11.5),
            RIGHT,
            520.,
            &caption,
            if selected.is_some() { c.ink } else { c.dim },
        );
        for (i, core) in self.cores.iter().enumerate() {
            let v = core.load;
            let x = LEFT + (i as f32 + 0.5) * step;
            let color = if selected == Some(i) {
                c.ink
            } else if v > 0.8 {
                c.purple
            } else {
                c.blue
            };
            indicator(p, (x, 550.), step, v, color, c, false);
        }
    }
    pub(super) fn core_groups(&self, p: &mut Painter<'_>, c: &Palette) {
        card(p, 186., 351., c);
        for i in 0..4 {
            let x = LEFT + 9. * (i % 2) as f32;
            let y = 198. + 9. * (i / 2) as f32;
            p.rounded(
                Rect::new(x, y, 6.5, 6.5),
                1.5,
                if i == 3 { c.purple } else { c.blue },
            );
        }
        p.text(bold(14.), (LEFT + 22., 196.), "核心负载", c.ink);
        let groups = [
            (1, "能效核", c.blue),
            (2, "性能核", c.purple),
            (
                3,
                "超级核",
                if self.light {
                    Color::hex(0xce620f)
                } else {
                    Color::hex(0xffab61)
                },
            ),
            (0, "逻辑核", c.sub),
        ];
        let visible: Vec<_> = groups
            .into_iter()
            .filter(|(kind, _, _)| self.cores.iter().any(|core| core.kind == *kind))
            .collect();
        if visible.is_empty() {
            center(p, font(12.), 184., 270., "等待核心读数", c.dim);
            return;
        }
        let height = (GROUPS.1 - GROUPS.0) / visible.len() as f32;
        let max_count = visible
            .iter()
            .map(|(kind, _, _)| self.cores.iter().filter(|core| core.kind == *kind).count())
            .max()
            .unwrap();
        let step = (178. / max_count as f32).min(35.);
        let mut selected = None;
        for (row, (kind, label, color)) in visible.into_iter().enumerate() {
            let y = GROUPS.0 + height * (row as f32 + 0.5);
            if row != 0 {
                p.line(
                    (LEFT, y - height / 2.),
                    (RIGHT, y - height / 2.),
                    0.5,
                    c.rule,
                );
            }
            dot(p, LEFT + 3.5, y, 3.5, color);
            p.text(font(12.), (LEFT + 12., y - 8.), label, c.sub);
            let members = self
                .cores
                .iter()
                .enumerate()
                .filter(|(_, core)| core.kind == kind);
            let avg = frequency(members.clone().map(|(_, core)| *core));
            right(p, bold(12.), RIGHT, y - 8., &avg, c.ink);
            for (i, (id, core)) in members.enumerate() {
                let x = 88. + step * (i as f32 + 0.5);
                let hot = (self.hover.0 - x).abs() < step / 2. && (self.hover.1 - y).abs() <= 17.;
                if hot {
                    selected = Some((
                        format!(
                            "{} {}    {}    {}",
                            label,
                            id + 1,
                            pct(core.load),
                            frequency(std::iter::once(*core))
                        ),
                        color,
                    ));
                    dot(p, x, y, 15., color.alpha(0.20));
                }
                indicator(
                    p,
                    (x, y),
                    step,
                    core.load,
                    if hot { c.ink } else { color },
                    c,
                    true,
                );
                if step >= 23. {
                    center(
                        p,
                        bold(if step < 27. { 9. } else { 10.5 }),
                        x,
                        y - 7.,
                        &(id + 1).to_string(),
                        if hot { c.ink } else { c.sub },
                    );
                }
            }
        }
        if let Some((text, color)) = selected {
            right(p, bold(11.5), RIGHT, 198., &text, color);
        } else {
            right(
                p,
                font(11.5),
                RIGHT,
                198.,
                &format!("{} 核   ·   分组均频", self.cores.len()),
                c.dim,
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frequency_is_weighted_by_active_time_not_core_count() {
        let idle = Core::default();
        let missing = Core { ghz: -1., ..idle };
        let slow = Core {
            ghz: 1.5,
            active_ticks: 300,
            ..idle
        };
        let fast = Core {
            ghz: 3.5,
            active_ticks: 100,
            ..idle
        };
        assert_eq!(
            frequency([slow, fast, idle, missing].into_iter()),
            "2.00 GHz"
        );
        assert_eq!(frequency([idle].into_iter()), "空闲");
        assert_eq!(frequency([missing].into_iter()), "—");
    }
}
