use super::*;

fn sample(age: f64, load: f64) -> Point {
    Point {
        age,
        user: load,
        system: 0.,
        up: 0.,
        down: load * 1000.,
        ..Default::default()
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
        assert_eq!(h.center, RIGHT - SPAN / 152.);
        assert_eq!(h.range, "0.0–3.9 秒前");
        assert_eq!(pct(h.column.cpu.values().unwrap().0), "32.8%");
    }
    d.hover.0 = LEFT;
    let h = d.hovered(&cols, CPU).unwrap();
    assert!((h.center - LEFT - SPAN / 152.).abs() < 0.001);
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
    assert!(hit(285., 23., Page::Overview) == Action::Five);
    assert!(hit(233., 23., Page::Memory) == Action::Minute);
    assert!(hit(149., 23., Page::Overview) == Action::Pause);
    assert!(hit(341., 23., Page::Memory) == Action::Menu);
    assert!(hit(258., 65., Page::Overview) == Action::Interfaces);
    assert!(hit(258., 65., Page::Memory) == Action::None);
    assert!(hit(70., 300., Page::Overview) == Action::Memory);
    assert!(hit(70., 300., Page::Memory) == Action::Inspect);
    assert!(hit(54., 22., Page::Memory) == Action::Back);
    assert!(hit(259., 121., Page::Overview) == Action::Network);
    assert!(hit(259., 121., Page::Network) == Action::Inspect);
    assert!(hit(258., 65., Page::Network) == Action::Interfaces);
    assert!(hit(54., 22., Page::Network) == Action::Back);
    assert!(hit(54., 22., Page::Cpu) == Action::Back);
    for y in [100., 244., 312.] {
        assert!(hit(259., y, Page::Cpu) == Action::Inspect);
    }
    for y in [410., 451., 512., 550.] {
        assert!(hit(259., y, Page::Overview) == Action::Cpu);
    }
    for y in [90., 187.] {
        assert!(hit(259., y, Page::Overview) == Action::Network);
    }
    for y in [204., 388.] {
        assert!(hit(259., y, Page::Overview) == Action::None);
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
            ..Default::default()
        },
        Point {
            age: 1.,
            up: -1.,
            down: -1.,
            user: 0.5,
            system: 0.25,
            ..Default::default()
        },
        Point {
            age: 0.,
            up: 300.,
            down: 120.,
            user: 0.2,
            system: 0.4,
            ..Default::default()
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
#[test]
fn hover_repaints_only_when_the_displayed_column_changes() {
    for (page, y) in [
        (Page::Overview, NET.0),
        (Page::Overview, CPU.0),
        (Page::Network, NET.1),
        (Page::Cpu, cpu::HISTORY.0),
    ] {
        for (seconds, count) in [(60, 60), (300, 76)] {
            let mut d = Dashboard {
                page,
                seconds,
                hover: (-1., -1.),
                ..Default::default()
            };
            let mut draws = 0;
            for x in 24..=344 {
                let next = (x as f32, y);
                if d.hover_changed(next) {
                    d.hover = next;
                    draws += 1;
                }
            }
            assert_eq!(draws, count);
            assert!(d.hover_changed((RIGHT, y - 60.)));
        }
    }
}

#[test]
fn hover_keeps_controls_cores_and_memory_samples_distinct() {
    let mut d = Dashboard {
        seconds: 60,
        cores: vec![crate::Core::default(); 4],
        hover: (70., 65.),
        ..Default::default()
    };
    assert!(!d.hover_changed((79., 70.)));
    assert!(d.hover_changed((300., 65.)));
    assert!(d.hover_changed((70., NET.0)));
    d.hover = (LEFT, CORES.0);
    assert!(!d.hover_changed((100., CORES.1)));
    assert!(d.hover_changed((110., CORES.0)));
    assert!(d.hover_changed((110., CPU.0)));
    d.page = Page::Memory;
    d.hover = (RIGHT, MEMORY.0);
    d.points = vec![sample(3., 0.), sample(0., 0.)];
    assert!(!d.hover_changed((RIGHT - 5., MEMORY.1)));
    assert!(d.hover_changed((RIGHT - 11., MEMORY.0)));
    assert!(d.hover_changed((RIGHT, MEMORY.0 - 1.)));
}
