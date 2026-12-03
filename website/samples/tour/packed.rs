enum Event {
    Hit(u32),
    Miss,
}

fn damage(raw: &[u32]) -> u32 {
    let events: Vec<Event> = raw
        .iter()
        .map(|&x| if x > 0 { Event::Hit(x) } else { Event::Miss })
        .collect();
    let mut total = 0;
    for ev in &events {
        match ev {
            Event::Hit(d) => total += d,
            Event::Miss => {}
        }
    }
    total
}
