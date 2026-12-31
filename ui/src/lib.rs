mod dashboard;
mod ffi;

use cpui::{App, Ui};

const WIDTH: u32 = 344;
const HEIGHT: u32 = 396;

#[derive(Clone, Copy, Default)]
#[repr(C)]
pub struct Point {
    age: f64,
    user: f64,
    system: f64,
    down: f64,
    up: f64,
}

#[derive(Default)]
struct Dashboard {
    points: Vec<Point>,
    cores: Vec<f64>,
    network: String,
    seconds: u32,
    interval: u32,
    paused: bool,
    light: bool,
    hover: (f32, f32),
}

impl App for Dashboard {
    fn ui(&mut self, ui: &mut Ui<'_>) {
        ui.canvas(WIDTH as f32, HEIGHT as f32)
            .aria_label("CPU 和网络监控")
            .paint(|p| self.draw(p));
    }
}

#[repr(i32)]
#[derive(Clone, Copy, PartialEq, Eq)]
enum Action {
    None,
    Minute,
    Five,
    Menu,
    Interfaces,
    Pause,
    Inspect,
}

fn hit(x: f32, y: f32) -> Action {
    if (5.0..38.0).contains(&y) {
        if (175.0..234.0).contains(&x) {
            return Action::Minute;
        }
        if (234.0..293.0).contains(&x) {
            return Action::Five;
        }
        if (299.0..339.0).contains(&x) {
            return Action::Menu;
        }
        if (101.0..166.0).contains(&x) {
            return Action::Pause;
        }
    }
    if (175.0..332.0).contains(&x) && (45.0..71.0).contains(&y) {
        return Action::Interfaces;
    }
    if dashboard::inspectable(x, y) {
        return Action::Inspect;
    }
    Action::None
}
