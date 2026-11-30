use crate::aot::Guest;
use anyhow::{Context, Result, bail, ensure};
use bevy_ecs::prelude::{Component, Entity, Query, Schedule, World};
use std::fs;
use std::path::Path;
use std::time::Instant;

#[derive(Component)]
struct Id(u32);
#[derive(Component)]
struct Position(u32, u32);
#[derive(Component)]
struct Velocity(u32, u32);

fn movement(mut rows: Query<(&mut Position, &Velocity)>) {
    for (mut pos, vel) in &mut rows {
        pos.0 = pos.0.wrapping_add(vel.0);
        pos.1 = pos.1.wrapping_add(vel.1);
    }
}

fn spawn(world: &mut World, ids: &mut Vec<Option<Entity>>, id: u32, x: u32, z: u32) -> Result<()> {
    ensure!(id as usize == ids.len(), "spawn identity is out of order");
    ids.push(Some(
        world
            .spawn((Id(id), Position(x, z), Velocity(id % 7 + 1, id % 5 + 2)))
            .id(),
    ));
    Ok(())
}

fn words(bytes: &[u8]) -> impl Iterator<Item = u32> {
    bytes
        .as_chunks::<4>()
        .0
        .iter()
        .copied()
        .map(u32::from_le_bytes)
}

fn rust(bytes: &[u8]) -> Result<Vec<u8>> {
    let mut tape = words(bytes);
    let mut next = || tape.next().context("truncated replay tape");
    let (initial, ticks) = (next()?, next()?);
    let mut world = World::new();
    let mut ids = Vec::new();
    for id in 0..initial {
        spawn(&mut world, &mut ids, id, next()?, next()?)?;
    }
    let mut schedule = Schedule::default();
    schedule.set_executor(bevy_ecs::schedule::SingleThreadedExecutor::new());
    schedule.add_systems(movement);
    let mut query = world.query::<(&Id, &Position, &Velocity)>();
    let mut snapshot = Vec::new();
    let mut result = Vec::new();
    for tick in 1..=ticks {
        for _ in 0..next()? {
            let (tag, id, x, z) = (next()?, next()?, next()?, next()?);
            match tag {
                0 => spawn(&mut world, &mut ids, id, x, z)?,
                1 | 2 => {
                    let slot = ids.get_mut(id as usize).context("unknown entity")?;
                    let entity = slot.context("event targets a dead entity")?;
                    if tag == 1 {
                        *world
                            .get_mut::<Velocity>(entity)
                            .context("entity lacks velocity")? = Velocity(x, z);
                    } else {
                        ensure!(world.despawn(entity), "failed to despawn entity");
                        *slot = None;
                    }
                }
                _ => bail!("unknown replay event"),
            }
        }
        schedule.run(&mut world);
        if tick % 8 == 0 || tick == ticks {
            snapshot.clear();
            snapshot.extend(
                query
                    .iter(&world)
                    .map(|(id, pos, vel)| [id.0, pos.0, pos.1, vel.0, vel.1]),
            );
            snapshot.sort_unstable_by_key(|row| row[0]);
            result.extend(tick.to_le_bytes());
            result.extend((snapshot.len() as u32).to_le_bytes());
            for row in &snapshot {
                result.extend(row.iter().flat_map(|x| x.to_le_bytes()));
            }
        }
    }
    ensure!(tape.next().is_none(), "unexpected trailing replay words");
    Ok(result)
}

pub fn seeds(guest: &mut Guest, output: &Path, inputs: &[&Path]) -> Result<()> {
    let [save] = inputs else {
        bail!("provide one version-1 Gdev save")
    };
    let file = fs::read(save)?;
    ensure!(
        file.starts_with(b"GDEVSAVE") && file.get(8..16) == Some(&[1, 0, 0, 0, 26, 0, 0, 0]),
        "unexpected Gdev save version or schema"
    );
    let count = u32::from_le_bytes(file.get(16..20).context("short save")?.try_into()?) as usize;
    let payload = &file[20..];
    ensure!(payload.len() == count * 4, "save length mismatch");
    let output_words = guest.array("positions", 4, &[payload])?;
    ensure!(
        !output_words.is_empty() && output_words.len().is_multiple_of(8),
        "missing seed positions"
    );
    fs::write(output, &output_words)?;
    eprintln!("gdev_seed_positions={}", output_words.len() / 8);
    Ok(())
}

pub fn run(guest: Option<&mut Guest>, output: &Path, inputs: &[&Path]) -> Result<()> {
    let [input] = inputs else {
        bail!("replay study expects one event tape")
    };
    let tape = fs::read(input)?;
    ensure!(
        tape.len() >= 8 && tape.len().is_multiple_of(4),
        "invalid replay tape"
    );
    let start = Instant::now();
    let write = |bytes: &[u8]| -> Result<_> {
        let started = Instant::now();
        fs::write(output, bytes)?;
        Ok((bytes.len(), started.elapsed()))
    };
    let (checkpoint_bytes, write_time) = match guest {
        Some(guest) => guest.with_array("replay", 4, &[&tape], write)?,
        None => write(&rust(&tape)?)?,
    };
    let elapsed = (start.elapsed() - write_time).as_secs_f64() * 1000.0;
    let ticks = words(&tape).nth(1).unwrap();
    eprintln!(
        "ticks={ticks} replay_ms={elapsed:.3} ms_per_tick={:.4} checkpoint_bytes={checkpoint_bytes}",
        elapsed / f64::from(ticks),
    );
    Ok(())
}
