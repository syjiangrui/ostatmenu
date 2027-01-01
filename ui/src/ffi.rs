use crate::{Core, Dashboard, HEIGHT, Memory, Point, Process, WIDTH, hit};
use cpui::{Context, Offscreen, Theme};
use std::panic::{AssertUnwindSafe, catch_unwind};

const ABI: u32 = 6;

pub struct Panel {
    ctx: Context,
    target: Offscreen,
    dashboard: Dashboard,
    scale: u32,
    first: bool,
}

#[repr(C)]
pub struct Input {
    points: *const Point,
    cores: *const Core,
    name: *const u8,
    processes: *const Process,
    memory: Memory,
    total_down: u64,
    total_up: u64,
    has_totals: u32,
    process_count: u32,
    readable: u32,
    process_total: i32,
    app_traffic: u32,
    count: u32,
    core_count: u32,
    name_len: u32,
    seconds: u32,
    paused: u32,
    page: u32,
    light: u32,
    hover_x: f32,
    hover_y: f32,
}

#[repr(C)]
pub struct Frame {
    pixels: *const u32,
    width: u32,
    height: u32,
    changed: u32,
}

#[unsafe(no_mangle)]
pub extern "C" fn om_create(
    abi: u32,
    input_size: usize,
    point_size: usize,
    frame_size: usize,
    scale: u32,
) -> *mut Panel {
    if abi != ABI
        || input_size != size_of::<Input>()
        || point_size != size_of::<Point>()
        || frame_size != size_of::<Frame>()
        || !matches!(scale, 1 | 2)
    {
        return std::ptr::null_mut();
    }
    catch_unwind(|| {
        let target = Offscreen::new(WIDTH as f32, HEIGHT as f32, scale as f32).ok()?;
        Some(Box::into_raw(Box::new(Panel {
            ctx: Context::new(Theme::dark()),
            target,
            dashboard: Dashboard::default(),
            scale,
            first: true,
        })))
    })
    .ok()
    .flatten()
    .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// Any nonempty array must live for this call and be aligned and initialized.
unsafe fn copy_buffer<T: Copy>(dest: &mut Vec<T>, data: *const T, len: u32) {
    dest.clear();
    if len != 0 {
        dest.extend_from_slice(unsafe { std::slice::from_raw_parts(data, len as usize) });
    }
}

/// # Safety
/// The main-thread caller owns the live handle exclusively. The input's arrays and
/// output pointer are valid for this call. The frame pixels expire at the next call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn om_render(
    panel: *mut Panel,
    input: *const Input,
    output: *mut Frame,
) -> i32 {
    if panel.is_null() || input.is_null() || output.is_null() {
        return -1;
    }
    let input = unsafe { &*input };
    if input.count > 301
        || input.core_count > 256
        || input.name_len > 100
        || input.process_count > 5
        || (input.process_count != 0 && input.processes.is_null())
        || (input.count != 0 && input.points.is_null())
        || (input.core_count != 0 && input.cores.is_null())
        || input.name.is_null()
        || !matches!(input.seconds, 60 | 300)
    {
        return -1;
    }

    catch_unwind(AssertUnwindSafe(|| {
        let panel = unsafe { &mut *panel };
        let d = &mut panel.dashboard;
        unsafe {
            copy_buffer(&mut d.points, input.points, input.count);
            copy_buffer(&mut d.cores, input.cores, input.core_count);
            copy_buffer(&mut d.processes, input.processes, input.process_count);
        }
        let bytes = unsafe { std::slice::from_raw_parts(input.name, input.name_len as usize) };
        let Ok(name) = std::str::from_utf8(bytes) else {
            return -1;
        };
        d.network.clear();
        d.network.push_str(name);
        d.memory = input.memory;
        d.totals = (input.has_totals != 0).then_some((input.total_up, input.total_down));
        d.page = input.page.into();
        d.readable = input.readable;
        d.process_total = input.process_total;
        d.app_traffic = input.app_traffic != 0;
        d.seconds = input.seconds;
        d.paused = input.paused != 0;
        d.light = input.light != 0;
        d.hover = (input.hover_x, input.hover_y);
        let result = panel.ctx.frame(&mut panel.target, d);
        let image = panel.target.snapshot();
        let (w, h) = (WIDTH * panel.scale, HEIGHT * panel.scale);
        if image.width != w || image.height != h || image.pixels.len() != (w * h) as usize {
            return -2;
        }
        let changed = panel.first || result.damaged > 0.0;
        panel.first = false;
        unsafe {
            *output = Frame {
                pixels: image.pixels.as_ptr(),
                width: w,
                height: h,
                changed: changed as u32,
            }
        };
        0
    }))
    .unwrap_or(-3)
}

#[unsafe(no_mangle)]
pub extern "C" fn om_action(x: f32, y: f32, page: u32) -> i32 {
    hit(x, y, page.into()) as i32
}

/// # Safety
/// The main thread owns a live panel for the duration of this read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn om_hover_changed(panel: *const Panel, x: f32, y: f32) -> i32 {
    let Some(panel) = (unsafe { panel.as_ref() }) else {
        return 0;
    };
    panel.dashboard.hover_changed((x, y)) as i32
}

/// # Safety
/// A handle is released only once, on its original thread, with no outstanding borrows.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn om_destroy(panel: *mut Panel) {
    if !panel.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { Box::from_raw(panel) })));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_outdated_bindings() {
        assert!(om_create(0, 0, 0, 0, 2).is_null());
        assert!(
            om_create(
                ABI,
                size_of::<Input>(),
                size_of::<Point>(),
                size_of::<Frame>(),
                3
            )
            .is_null()
        );
    }
}
