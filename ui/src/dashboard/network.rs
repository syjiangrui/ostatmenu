use super::*;

fn amount(bytes: f64) -> (String, &'static str) {
    decimal(bytes, &["B", "KB", "MB", "GB", "TB", "PB", "EB"], 2)
}

// Both cards use purple for upload and blue for download, in the same order
// as the live readings. Process bars are relative to the busiest process.
fn split_bar(p: &mut Painter<'_>, rect: Rect, up: f64, down: f64, c: &Palette) {
    let radius = rect.h / 2.;
    if up + down == 0. {
        p.rounded(rect, radius, c.rule);
        return;
    }
    let width = (rect.w * (up / (up + down)) as f32).round();
    let gap = if width > 0. && width < rect.w { 1. } else { 0. };
    if width > 0. {
        p.rounded(
            Rect::new(rect.x, rect.y, width, rect.h),
            radius.min(width / 2.),
            c.purple,
        );
    }
    let rest = rect.w - width - gap;
    if rest > 0. {
        p.rounded(
            Rect::new(rect.x + width + gap, rect.y, rest, rect.h),
            radius.min(rest / 2.),
            c.blue,
        );
    }
}

impl Dashboard {
    pub(super) fn traffic(
        &self,
        p: &mut Painter<'_>,
        samples: &[Point],
        cols: &[Column],
        c: &Palette,
    ) {
        card(p, 48., 202., c);
        heading(p, 48., IconName::Globe, "网络", c.blue, c);
        let hover = self.hovered(cols, NET);
        let (up, down) = match &hover {
            Some(h) => h.column.net.values(),
            None => samples.last().map(|s| (s.up, s.down)),
        }
        .unwrap_or((-1., -1.));
        let over = hit(self.hover.0, self.hover.1, self.page);
        if self.page == Page::Overview {
            p.icon(
                IconName::ChevronRight,
                Rect::new(76.5, 58., 16., 16.),
                if over == Action::Network {
                    c.blue
                } else {
                    c.dim
                },
            );
        }
        let interface_color = if over == Action::Interfaces {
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

    pub(super) fn session_traffic(&self, p: &mut Painter<'_>, c: &Palette) {
        card(p, 210., 312., c);
        heading(p, 210., IconName::History, "本次累计流量", c.blue, c);
        right(p, font(11.), RIGHT, 222., "退出应用后清零", c.dim);
        let (up, down) = self
            .totals
            .map_or((-1., -1.), |(a, b)| (a as f64, b as f64));
        for (x, label, value, color) in [(LEFT, "上传", up, c.purple), (194., "下载", down, c.blue)]
        {
            let (number, unit) = amount(value);
            dot(p, x + 4., 264., 3.6, color);
            p.text(font(12.), (x + 14., 255.5), label, c.sub);
            p.text(bold(22.), (x + 46., 248.), &number, c.ink);
            p.text(
                font(12.),
                (x + 51. + p.measure(bold(22.), &number), 258.),
                unit,
                c.dim,
            );
        }
        p.line((184., 253.), (184., 274.), 0.75, c.edge);
        split_bar(
            p,
            Rect::new(LEFT, 290., SPAN, 6.),
            up.max(0.),
            down.max(0.),
            c,
        );
    }

    pub(super) fn network_processes(&self, p: &mut Painter<'_>, c: &Palette) {
        card(p, 320., 570., c);
        heading(p, 320., IconName::List, "进程网速", c.blue, c);
        let scope = if self.app_traffic {
            "前 5 · 应用侧"
        } else {
            "前 5 名"
        };
        p.text(font(11.), (112., 332.), scope, c.dim);
        for (x, icon, label, color) in [
            (256., IconName::ArrowUp, "上传", c.purple),
            (RIGHT, IconName::ArrowDown, "下载", c.blue),
        ] {
            p.icon(icon, Rect::new(x - 41., 332., 15., 15.), color);
            right(p, font(11.5), x, 331.5, label, c.sub);
        }
        let Some(first) = self.processes.first() else {
            let label = match self.process_total {
                _ if self.paused => "监控已暂停",
                -2 => "系统暂未提供进程流量",
                -1 => "正在采集进程网速…",
                _ => "暂无活跃进程",
            };
            center(p, font(12.), 184., 454., label, c.dim);
            return;
        };
        let peak = first.value + first.upload;
        for (i, proc) in self.processes.iter().enumerate() {
            let y = 362. + 41. * i as f32;
            p.line((LEFT, y - 6.), (RIGHT, y - 6.), 0.5, c.rule);
            let pid = format!("#{}", proc.pid);
            let end = 172.;
            proc.draw_name(p, y, end - LEFT - p.measure(font(10.), &pid) - 5., c);
            right(p, font(10.), end, y + 1., &pid, c.dim);
            let width = (end - LEFT) * ((proc.upload + proc.value) / peak) as f32;
            p.rounded(Rect::new(LEFT, y + 23., end - LEFT, 4.), 2., c.rule);
            split_bar(
                p,
                Rect::new(LEFT, y + 23., width.round().max(2.), 4.),
                proc.upload,
                proc.value,
                c,
            );
            for (x, speed) in [(256., proc.upload), (RIGHT, proc.value)] {
                let (number, unit) = rate(speed);
                let offset = p.measure(font(10.5), unit) + 3.;
                right(p, bold(12.5), x - offset, y + 5., &number, c.ink);
                right(p, font(10.5), x, y + 7., unit, c.dim);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_uses_decimal_bytes_not_rates() {
        assert_eq!(amount(-1.), ("—".to_owned(), ""));
        assert_eq!(amount(0.), ("0".to_owned(), "B"));
        assert_eq!(amount(1_526_000_000.), ("1.53".to_owned(), "GB"));
        assert_eq!(amount(1e15), ("1.00".to_owned(), "PB"));
    }
}
