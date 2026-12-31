//! CPUI host experiment. No winit loop, no polling, one short-lived view.
use cpui::{App, Color, Context, Font, Offscreen, Painter, Path, Rect, StrokeStyle, Theme, Ui};
use std::f32::consts::{FRAC_PI_2, TAU};

#[derive(Clone, Copy)]
#[repr(C)]
pub struct Reading {
    user: f64,
    system: f64,
    gpu: f64,
    wired_gib: f64,
    compressed_gib: f64,
    available_gb: f64,
    read_mbs: f64,
    write_mbs: f64,
}

const INK: Color = Color::hex(0xf5f7fd);
const SOFT: Color = Color::hex(0xabb4c5);
const BLUE: Color = Color::hex(0x629eff);
const MINT: Color = Color::hex(0x66dcbf);
const TRACK: Color = Color::hex(0x383e49);
const CARD: Color = Color::hex(0x242832);
const WIDTH: f32 = 360.0;
const HEIGHT: f32 = 354.0;

pub struct Panel {
    ctx: Context,
    target: Offscreen,
    scale: f32,
    system_only: bool,
}

struct Dashboard {
    history: [Reading; 32],
    system_only: bool,
}

fn right(p: &mut Painter<'_>, font: Font, edge: f32, top: f32, s: &str, color: Color) {
    p.text(font, (edge - p.measure(font, s), top), s, color);
}

fn rate(mb: f64) -> String {
    if mb < 0.0 {
        "—".into()
    } else if mb < 1.0 {
        format!("{:.0} KB/s", mb * 1e3)
    } else {
        format!("{mb:.1} MB/s")
    }
}

impl App for Dashboard {
    fn ui(&mut self, ui: &mut Ui<'_>) {
        let current = self.history.last().expect("nonempty history");
        let label = Font::ui(13.0);
        let heading = Font::ui(14.0).bold();
        let number = Font::ui(22.0).bold().tabular_nums();
        let system = self.system_only;
        let value = current.system + if system { 0.0 } else { current.user };
        let title = if system { "系统 CPU" } else { "CPU" };
        let hit = ui
            .canvas(WIDTH, 178)
            .aria_label(format_args!("{title} {value:.1}%"))
            .paint(|p| {
                p.rect(Rect::new(0.0, 0.0, WIDTH, 178.0), Color::hex(0x161922));
                p.rounded(Rect::new(12.0, 12.0, 336.0, 166.0), 16.0, CARD);
                p.text(heading, (28.0, 31.0), title, INK);
                let x = p.measure(heading, title) + 38.0;
                p.text(number, (x, 24.0), format_args!("{value:.1}%"), INK);
                right(p, label, 332.0, 31.0, "最近 8 秒", SOFT);
                for y in [63.0, 99.0, 135.0] {
                    p.line((28.0, y), (332.0, y), 0.65, TRACK);
                }
                let step = 304.0 / self.history.len() as f32;
                for (i, s) in self.history.iter().enumerate() {
                    let x = 28.0 + i as f32 * step + 1.0;
                    let h = s.system as f32 * 0.72;
                    let u = s.user as f32 * 0.72;
                    p.rect(Rect::new(x, 135.0 - h, step - 2.0, h), MINT);
                    if !system {
                        p.rect(Rect::new(x, 135.0 - h - u, step - 2.0, u), BLUE);
                    }
                }
                for (x, name, part, color) in [
                    (28.0, "用户", current.user, if system { SOFT } else { BLUE }),
                    (146.0, "系统", current.system, MINT),
                ] {
                    p.rounded(Rect::new(x, 153.0, 7.0, 7.0), 3.5, color);
                    p.text(
                        label,
                        (x + 13.0, 148.0),
                        format_args!("{name}  {part:.1}%"),
                        SOFT,
                    );
                }
            });
        if hit.clicked() {
            self.system_only = !system;
        }
        ui.canvas(WIDTH, HEIGHT - 178.0).paint(|p| {
            p.rect(
                Rect::new(0.0, 0.0, WIDTH, HEIGHT - 178.0),
                Color::hex(0x161922),
            );
            p.rounded(Rect::new(12.0, 10.0, 142.0, 74.0), 14.0, CARD);
            p.rounded(Rect::new(164.0, 10.0, 184.0, 74.0), 14.0, CARD);
            let center = (49.0, 47.0);
            p.circle(center, 21.0, 5.0, TRACK);
            let percent = if current.gpu >= 0.0 {
                let mut arc = Path::new();
                arc.arc(
                    center,
                    21.0,
                    -FRAC_PI_2,
                    -FRAC_PI_2 + TAU * current.gpu as f32 / 100.0,
                );
                p.stroke_path(&arc, StrokeStyle::new(5.0), Color::hex(0xb09af8));
                format!("{:.0}%", current.gpu)
            } else {
                "—".into()
            };
            p.text(label, (84.0, 24.0), "GPU", SOFT);
            p.text(Font::ui(19.0).bold(), (84.0, 43.0), percent, INK);
            for (y, key, size) in [
                (24.0, "联动内存", current.wired_gib),
                (49.0, "压缩内存", current.compressed_gib),
            ] {
                p.text(label, (179.0, y), key, SOFT);
                right(p, heading, 332.0, y - 1.0, &format!("{size:.2} GiB"), INK);
            }
            p.rounded(Rect::new(12.0, 94.0, 336.0, 70.0), 14.0, CARD);
            p.text(heading, (28.0, 106.0), "磁盘", INK);
            if current.available_gb >= 0.0 {
                right(
                    p,
                    label,
                    332.0,
                    106.0,
                    &format!("启动卷可用 {:.1} GB", current.available_gb),
                    SOFT,
                );
            }
            for (x, name, speed, color) in [
                (28.0, "读取", current.read_mbs, BLUE),
                (185.0, "写入", current.write_mbs, MINT),
            ] {
                p.text(label, (x, 134.0), name, color);
                p.text(Font::ui(16.0).bold(), (x + 36.0, 131.0), rate(speed), INK);
            }
        });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn panel_create(scale: f32) -> *mut Panel {
    if !matches!(scale, 1.0 | 2.0) {
        return std::ptr::null_mut();
    }
    let Ok(target) = Offscreen::new(WIDTH, HEIGHT, scale) else {
        return std::ptr::null_mut();
    };
    Box::into_raw(Box::new(Panel {
        ctx: Context::new(Theme::dark()),
        target,
        scale,
        system_only: false,
    }))
}

/// # Safety
/// The caller uniquely owns the handle on the main thread, passes count valid
/// readings and writable space for one i32, and copies pixels before the next call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_frame(
    panel: *mut Panel,
    data: *const Reading,
    count: usize,
    event: i32,
    x: f32,
    y: f32,
    mode: *mut i32,
) -> *const u32 {
    if panel.is_null() || data.is_null() || mode.is_null() || count != 32 {
        return std::ptr::null();
    }
    // SAFETY: caller upholds the ownership and length contract above.
    let panel = unsafe { &mut *panel };
    let mut app = Dashboard {
        history: unsafe { data.cast::<[Reading; 32]>().read() },
        system_only: panel.system_only,
    };
    let input = &mut panel.ctx.input;
    input.pointer = (event != 0).then_some((x, y));
    input.pressed = event == 1;
    input.down = event == 1;
    input.released = event == 2;
    panel.ctx.frame(&mut panel.target, &mut app);
    if app.system_only != panel.system_only {
        panel.system_only = app.system_only;
        panel.ctx.frame(&mut panel.target, &mut app);
    }
    unsafe { *mode = i32::from(panel.system_only) };
    let image = panel.target.snapshot();
    if image.pixels.len() != image.width as usize * image.height as usize
        || image.width as f32 != WIDTH * panel.scale
        || image.height as f32 != HEIGHT * panel.scale
    {
        return std::ptr::null();
    }
    image.pixels.as_ptr()
}

/// # Safety
/// Release each handle returned from panel_create once, after the last frame.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn panel_destroy(panel: *mut Panel) {
    if !panel.is_null() {
        drop(unsafe { Box::from_raw(panel) });
    }
}
