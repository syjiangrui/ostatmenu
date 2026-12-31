use super::*;

impl Dashboard {
    pub(super) fn process_list(&self, p: &mut Painter<'_>, c: &Palette) {
        let cpu = self.page == Page::Cpu;
        card(p, 359., 570., c);
        heading(p, 359., IconName::List, "进程占用", c.blue, c);
        if cpu {
            p.text(font(11.), (112., 372.), "单核 100%", c.dim);
        }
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
        let peak = self.processes[0].value.max(f64::EPSILON) as f32;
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
            let width = 48. * proc.value as f32 / peak;
            p.rounded(Rect::new(222., y + 7., 48., 5.), 2.5, c.rule);
            p.rounded(Rect::new(222., y + 7., width, 5.), 2.5, c.blue);
            let value = if cpu {
                format!("{:.1}%", proc.value)
            } else {
                memory::capacity(proc.value as u64)
            };
            right(p, bold(12.), RIGHT, y + 1., &value, c.ink);
        }
    }
}
