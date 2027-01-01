mod dashboard;
mod ffi;

use cpui::{App, Ui};

const WIDTH: u32 = 368;
const HEIGHT: u32 = 580;

#[derive(Clone, Copy, Default)]
#[repr(C)]
pub struct Point {
    age: f64,
    user: f64,
    system: f64,
    down: f64,
    up: f64,
    memory: f64,
    starts_segment: u32,
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Memory {
    total: u64,
    app: u64,
    wired: u64,
    compressed: u64,
    swap_used: i64,
    pressure: u32,
}

#[derive(Clone, Copy)]
#[repr(C)]
struct Process {
    value: f64,
    upload: f64,
    pid: i32,
    name: [u8; 128],
}

#[derive(Clone, Copy, Default)]
#[repr(C)]
struct Core {
    load: f64,
    ghz: f64,
    active_ticks: u64,
    kind: u32,
}

#[derive(Default, Clone, Copy, PartialEq, Eq)]
enum Page {
    #[default]
    Overview,
    Memory,
    Cpu,
    Network,
}

impl From<u32> for Page {
    fn from(raw: u32) -> Self {
        match raw {
            1 => Self::Memory,
            2 => Self::Cpu,
            3 => Self::Network,
            _ => Self::Overview,
        }
    }
}

#[derive(Default)]
struct Dashboard {
    points: Vec<Point>,
    cores: Vec<Core>,
    network: String,
    totals: Option<(u64, u64)>, // Upload and download bytes.
    memory: Memory,
    processes: Vec<Process>,
    readable: u32,
    process_total: i32,
    app_traffic: bool,
    page: Page,
    seconds: u32,
    paused: bool,
    light: bool,
    hover: (f32, f32),
}

impl App for Dashboard {
    fn ui(&mut self, ui: &mut Ui<'_>) {
        ui.canvas(WIDTH as f32, HEIGHT as f32)
            .aria_label("网络、内存和 CPU 监控")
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
    Memory,
    Cpu,
    Back,
    Network,
}

fn hit(x: f32, y: f32, page: Page) -> Action {
    if (7.0..41.0).contains(&y) {
        return match x {
            10.0..125.0 if page != Page::Overview => Action::Back,
            125.0..192.0 => Action::Pause,
            198.0..258.0 => Action::Minute,
            258.0..318.0 => Action::Five,
            325.0..362.0 => Action::Menu,
            _ => Action::None,
        };
    }
    if matches!(page, Page::Overview | Page::Network)
        && (185.0..358.0).contains(&x)
        && (48.0..82.0).contains(&y)
    {
        return Action::Interfaces;
    }
    if page == Page::Overview && (10.0..358.0).contains(&x) && (48.0..202.0).contains(&y) {
        return Action::Network;
    }
    if page == Page::Overview && (10.0..358.0).contains(&x) && (210.0..386.0).contains(&y) {
        return Action::Memory;
    }
    if page == Page::Overview && (10.0..358.0).contains(&x) && (394.0..570.0).contains(&y) {
        return Action::Cpu;
    }
    if dashboard::inspectable(x, y, page) {
        return Action::Inspect;
    }
    Action::None
}
