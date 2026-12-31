use super::*;
use crate::Memory;

const GIB: f64 = (1u64 << 30) as f64;
fn capacity(bytes: u64) -> String {
    if bytes == 0 {
        return "0 B".into();
    }
    if bytes < 1 << 20 {
        return "<1 MB".into();
    }
    if bytes < 1 << 30 {
        return format!("{:.0} MB", bytes as f64 / (1 << 20) as f64);
    }
    format!("{:.1} GB", bytes as f64 / GIB)
}

impl Memory {
    fn used(self) -> u64 {
        self.app + self.wired + self.compressed
    }
    fn pressure_label(self, c: &Palette) -> (&'static str, Color) {
        match self.pressure {
            1 => ("正常", c.live),
            2 => ("警告", c.paused),
            4 => ("严重", c.pink),
            _ => ("未知", c.dim),
        }
    }
}

impl Dashboard {
    pub(super) fn memory_card(&self, p: &mut Painter<'_>, top: f32, hot: bool, c: &Palette) {
        let m = self.memory;
        card(p, top, top + 176., c);
        heading(p, top, IconName::Layers, "内存", c.purple, c);
        let trailing = if self.detail { RIGHT } else { RIGHT - 17. };
        let caption = if m.total == 0 {
            "暂无读数".into()
        } else {
            format!(
                "{:.1} / {:.0} GB",
                m.used() as f64 / GIB,
                m.total as f64 / GIB
            )
        };
        let color = if hot { c.blue } else { c.sub };
        right(p, bold(12.), trailing, top + 11.5, &caption, color);
        if !self.detail {
            p.icon(
                IconName::ChevronRight,
                Rect::new(RIGHT - 13., top + 11.5, 16., 16.),
                color,
            );
        }
        let center_xy = (80., top + 87.);
        let radius = 43.;
        let mut angle = -FRAC_PI_2;
        let segments = [
            ("应用内存", m.app, c.blue),
            ("联动内存", m.wired, c.purple),
            ("已压缩", m.compressed, c.pink),
            ("可用内存", m.total.saturating_sub(m.used()), c.track),
        ];
        if m.total == 0 {
            p.circle(center_xy, radius, 9., c.track);
        }
        for (index, (label, bytes, fill)) in segments.into_iter().enumerate() {
            let y = top + 43.5 + index as f32 * 24.;
            dot(p, 160., y + 8., 3.8, fill);
            p.text(font(12.5), (172., y), label, c.sub);
            let readout = if m.total == 0 {
                "—".into()
            } else {
                capacity(bytes)
            };
            right(p, bold(12.5), RIGHT, y, &readout, c.ink);
            if bytes == 0 || m.total == 0 {
                continue;
            }
            let sweep = TAU * (bytes as f64 / m.total as f64) as f32;
            let gap = if bytes == m.total {
                0.
            } else {
                (sweep * 0.2).min(0.023)
            };
            let mut arc = Path::new();
            arc.arc(center_xy, radius, angle + gap, angle + sweep - gap);
            p.stroke_path(&arc, StrokeStyle::new(9.), fill);
            angle += sweep;
        }
        let used = if m.total == 0 {
            "—".into()
        } else {
            format!(
                "{}%",
                (100. * m.used() as f64 / m.total as f64).round() as u32
            )
        };
        center(p, bold(22.), center_xy.0, top + 66., &used, c.ink);
        center(p, font(11.), center_xy.0, top + 93., "已使用", c.dim);
        p.line((LEFT, top + 141.), (RIGHT, top + 141.), 0.75, c.edge);
        let (pressure, tint) = m.pressure_label(c);
        p.text(font(11.5), (LEFT, top + 150.), "内存压力", c.sub);
        dot(p, 86., top + 158., 3.5, tint);
        p.text(bold(11.5), (95., top + 150.), pressure, tint);
        let swap = if m.total == 0 || m.swap_used < 0 {
            "—".into()
        } else {
            capacity(m.swap_used as u64)
        };
        right(p, bold(11.5), RIGHT, top + 150., &swap, c.ink);
        right(
            p,
            font(11.5),
            RIGHT - p.measure(bold(11.5), &swap) - 9.,
            top + 150.,
            "交换空间",
            c.sub,
        );
    }

    pub(super) fn memory_history(&self, p: &mut Painter<'_>, samples: &[Point], c: &Palette) {
        card(p, 232., 351., c);
        heading(p, 232., IconName::Clock, "使用率历史", c.purple, c);
        grid(p, MEMORY, c);
        let mut points = Vec::with_capacity(samples.len());
        let x = |s: &Point| RIGHT - SPAN * (s.age / self.seconds as f64) as f32;
        let y = |s: &Point| MEMORY.1 - (MEMORY.1 - MEMORY.0) * s.memory as f32;
        for s in samples {
            if s.memory < 0. || s.starts_segment != 0 {
                trace(p, &points, MEMORY.1, MEMORY.0, c.purple);
                points.clear();
            }
            if s.memory >= 0. {
                points.push((x(s), y(s)));
            }
        }
        trace(p, &points, MEMORY.1, MEMORY.0, c.purple);
        if let Some(&(end, last)) = points.last() {
            dot(p, end, last, 2.6, c.purple);
        }
        let over = inspectable(self.hover.0, self.hover.1, true);
        let selected = if over {
            let age = ((RIGHT - self.hover.0) / SPAN) as f64 * self.seconds as f64;
            closest(samples, age)
        } else {
            samples.last()
        };
        let mut caption = String::new();
        if let Some(s) = selected.filter(|s| s.memory >= 0.) {
            right(p, bold(13.), RIGHT, 242., &pct(s.memory), c.ink);
            if over {
                p.line((x(s), MEMORY.0), (x(s), MEMORY.1), 0.75, c.sub);
                dot(p, x(s), y(s), 3., c.ink);
                caption = format!("{:.0} 秒前", s.age);
            }
        } else {
            right(p, bold(13.), RIGHT, 242., "—", c.dim);
        }
        if !samples.iter().any(|s| s.memory >= 0.) {
            self.pending(p, MEMORY, "等待内存样本", c);
        }
        self.axis(p, 328., &caption, c);
    }

    pub(super) fn process_list(&self, p: &mut Painter<'_>, c: &Palette) {
        card(p, 359., 570., c);
        heading(p, 359., IconName::List, "进程占用", c.blue, c);
        if self.process_total > 0 {
            let coverage = format!("可读 {} / {}", self.readable, self.process_total);
            right(p, font(11.), RIGHT, 372., &coverage, c.dim);
        }
        if self.processes.is_empty() {
            let text = if self.paused {
                "暂停采样"
            } else if self.process_total < 0 {
                "正在读取进程…"
            } else {
                "暂无可读进程"
            };
            center(p, font(12.), 184., 457., text, c.dim);
            return;
        }
        let peak = self.processes[0].bytes.max(1) as f32;
        for (i, proc) in self.processes.iter().enumerate() {
            let y = 400. + 32.5 * i as f32;
            if i != 0 {
                p.line((LEFT, y - 6.5), (RIGHT, y - 6.5), 0.5, c.rule);
            }
            let len = proc
                .name
                .iter()
                .position(|&b| b == 0)
                .unwrap_or(proc.name.len());
            let mut name = String::from_utf8_lossy(&proc.name[..len]).into_owned();
            let f = font(12.);
            if p.measure(f, &name) > 140. {
                while p.measure(f, &name) > 128. {
                    name.pop();
                }
                name.push('…');
            }
            p.text(f, (LEFT, y + 1.), &name, c.ink);
            right(
                p,
                font(10.5),
                212.,
                y + 2.,
                &format!("#{}", proc.pid),
                c.dim,
            );
            let width = 48. * proc.bytes as f32 / peak;
            p.rounded(Rect::new(222., y + 7., 48., 5.), 2.5, c.rule);
            p.rounded(Rect::new(222., y + 7., width, 5.), 2.5, c.blue);
            right(p, bold(12.), RIGHT, y + 1., &capacity(proc.bytes), c.ink);
        }
    }
}

// VM readings are point-in-time samples. Never interpolate across a pause.
fn closest(samples: &[Point], age: f64) -> Option<&Point> {
    let i = samples.partition_point(|s| s.age > age);
    let next = samples.get(i)?;
    if (next.age - age).abs() < 0.001 {
        return Some(next);
    }
    if i == 0 || next.starts_segment != 0 {
        return None;
    }
    let prev = &samples[i - 1];
    if prev.memory < 0. || next.memory < 0. {
        return None;
    }
    Some(if prev.age - age < age - next.age {
        prev
    } else {
        next
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn memory_hover_tracks_samples_without_filling_gaps() {
        let point = |age, memory, starts_segment| Point {
            age,
            memory,
            starts_segment,
            ..Default::default()
        };
        let samples = [
            point(12., 0.1, 1),
            point(9., 0.4, 0),
            point(6., 0.5, 1),
            point(3., -1., 0),
            point(0., 0.8, 0),
        ];
        assert!(closest(&samples, 13.).is_none());
        assert_eq!(closest(&samples, 10.).unwrap().memory, 0.4);
        assert!(closest(&samples, 7.).is_none());
        assert_eq!(closest(&samples, 6.).unwrap().memory, 0.5);
        assert!(closest(&samples, 4.).is_none());
        assert!(closest(&samples, 1.).is_none());
        assert_eq!(closest(&samples, 0.).unwrap().memory, 0.8);
    }

    #[test]
    fn memory_readings_keep_capacity_and_pressure_separate() {
        assert_eq!(capacity(0), "0 B");
        assert_eq!(capacity(1 << 14), "<1 MB");
        assert_eq!(capacity(512 << 20), "512 MB");
        assert_eq!(capacity(3 << 29), "1.5 GB");
        let c = Palette::new(false);
        for (pressure, label) in [(1, "正常"), (2, "警告"), (4, "严重"), (0, "未知")] {
            let vm = Memory {
                pressure,
                app: 10,
                wired: 2,
                compressed: 3,
                swap_used: 4,
                ..Default::default()
            };
            assert_eq!(vm.used(), 15);
            assert_eq!(vm.pressure_label(&c).0, label);
        }
    }
}
