use anyhow::{Context, Result, bail, ensure};
use bevy_ecs::prelude::{Component, Entity, Query, Schedule, World};
use std::ffi::c_void;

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

fn replay(bytes: &[u8], mut write: impl FnMut(&[u8]) -> Result<()>) -> Result<()> {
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
            result.clear();
            result.extend(tick.to_le_bytes());
            result.extend((snapshot.len() as u32).to_le_bytes());
            for row in &snapshot {
                result.extend(row.iter().flat_map(|x| x.to_le_bytes()));
            }
            write(&result)?;
        }
    }
    ensure!(tape.next().is_none(), "unexpected trailing replay words");
    Ok(())
}

type WriteCheckpoint = extern "C" fn(*mut c_void, *const u8, usize) -> i32;

/// # Safety
///
/// The caller supplies an immutable tape of `length` bytes for this call and
/// a callback that consumes each checkpoint before it returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn replay_bevy(
    input: *const u8,
    length: usize,
    write: WriteCheckpoint,
    context: *mut c_void,
) -> i32 {
    let tape = unsafe { std::slice::from_raw_parts(input, length) };
    match replay(tape, |bytes| {
        ensure!(
            write(context, bytes.as_ptr(), bytes.len()) == 0,
            "checkpoint write failed"
        );
        Ok(())
    }) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("{error}");
            2
        }
    }
}
