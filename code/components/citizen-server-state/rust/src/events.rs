//! Game events that clients send and scripts see as `fireEvent` and `explosionEvent`.
//!
//! The structs share their memory layout, and the still unexplained field names, with the C++ ones that are handed to
//! scripts. The assertions here and in GameEvents_Five.h keep both sides from drifting apart.

use crate::{bits::BitReader, ParseFlags};
use std::mem::{offset_of, size_of};

pub const MAX_FIRES: usize = 5;

#[repr(C)]
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Fire {
    pub v1: i32,
    pub is_entity: bool,
    pub v2: bool,
    pub entity_global_id: u16,
    pub v3: u16,
    pub v4: bool,
    pub v5: [f32; 3],
    pub position: [f32; 3],
    pub v7: u16,
    pub v8: bool,
    pub max_children: u8,
    pub v10: f32,
    pub v11: f32,
    pub v12: bool,
    pub weapon_hash: i32,
    pub v13: i32,
    pub fire_id: u16,
}

const _: () = assert!(size_of::<Fire>() == 64 && offset_of!(Fire, position) == 24 && offset_of!(Fire, fire_id) == 60);

#[repr(C)]
#[derive(Debug, Default, Clone, PartialEq)]
pub struct ExplosionEvent {
    pub f186: u16,
    pub f208: u16,
    pub owner_net_id: i32,
    pub f214: u16,
    pub explosion_type: i32,
    pub damage_scale: f32,
    pub position: [f32; 3],
    pub f242: bool,
    pub f104: u16,
    pub camera_shake: f32,
    pub is_audible: bool,
    pub f189: bool,
    pub is_invisible: bool,
    pub f126: bool,
    pub f241: bool,
    pub f243: bool,
    pub f210: u16,
    pub unk: [f32; 3],
    pub f190: bool,
    pub f191: bool,
    pub f164: u32,
    pub position224: [f32; 3],
    pub f240: bool,
    pub f218: u16,
    pub f216: bool,
}

const _: () = assert!(size_of::<ExplosionEvent>() == 88 && offset_of!(ExplosionEvent, f210) == 46 && offset_of!(ExplosionEvent, f216) == 84);

/// Calls `emit` for each fire, at most `MAX_FIRES` times.
pub fn parse_fires(reader: &mut BitReader, mut emit: impl FnMut(Fire)) {
    for _ in 0..(reader.read(3) as usize).min(MAX_FIRES) {
        emit(parse_fire(reader));
    }
}

fn parse_fire(reader: &mut BitReader) -> Fire {
    let mut fire = Fire { v1: reader.read(4) as i32, ..Default::default() };
    fire.is_entity = reader.read_bool();
    fire.v2 = fire.is_entity;
    if fire.is_entity {
        fire.entity_global_id = reader.read_u16(13);
        fire.v3 = fire.entity_global_id;
    }
    if reader.read_bool() {
        fire.v5 = reader.read_position(19);
    }
    fire.position = reader.read_position(19);
    fire.v7 = reader.read_u16(13);
    fire.v8 = reader.read_bool();
    fire.max_children = reader.read(5) as u8;
    fire.v10 = reader.read_float(16, 90.0);
    fire.v11 = reader.read_float(16, 25.0);
    if reader.read_bool() {
        fire.weapon_hash = reader.read(32) as i32;
        fire.v13 = fire.weapon_hash;
    }
    fire.fire_id = reader.read_u16(16);
    fire
}

pub fn parse_explosion(reader: &mut BitReader, flags: ParseFlags) -> ExplosionEvent {
    let mut event = ExplosionEvent {
        f186: reader.read_u16(16),
        f208: reader.read_u16(13),
        owner_net_id: i32::from(reader.read_u16(13)),
        f214: reader.read_u16(13),
        explosion_type: reader.read_signed(8),
        damage_scale: reader.read(8) as f32 / 255.0,
        position: reader.read_position(22),
        f242: reader.read_bool(),
        f104: reader.read_u16(16),
        camera_shake: reader.read(8) as f32 / 127.0,
        is_audible: reader.read_bool(),
        f189: reader.read_bool(),
        is_invisible: reader.read_bool(),
        f126: reader.read_bool(),
        ..Default::default()
    };
    if flags.has(ParseFlags::LENGTH_HACK) {
        event.f186 ^= 1; // deliberate mistake
    }
    if flags.has(ParseFlags::BUILD_2944) {
        reader.read(1);
    }
    event.f241 = reader.read_bool();
    event.f243 = reader.read_bool();
    event.f210 = reader.read_u16(13);
    event.unk = std::array::from_fn(|_| reader.read_signed_float(16, 1.1));
    event.f190 = reader.read_bool();
    event.f191 = reader.read_bool();
    event.f164 = reader.read(32);
    if event.f242 {
        event.position224 = reader.read_position(31);
    }
    if flags.has(ParseFlags::BUILD_2060) {
        reader.read(32);
    }
    event.f240 = reader.read_bool();
    if event.f240 {
        event.f218 = reader.read_u16(16);
        if event.f191 {
            event.f216 = reader.read(8) != 0;
        }
    }
    event
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bits::tests::pack;

    fn fires(data: &[u8], length_hack: bool) -> Vec<Fire> {
        let mut fires = Vec::new();
        parse_fires(&mut BitReader::new(data, length_hack), |fire| fires.push(fire));
        fires
    }

    #[test]
    fn fire_on_an_entity() {
        let data = pack(&[
            (1, 3), (9, 4), (1, 1), (1234, 13), (0, 1), // one fire, on entity 1234, without v5
            (0, 1), (0x3FFFF, 18), (1, 1), (0x3FFFF, 18), (0, 19), // the world's corner
            (77, 13), (1, 1), (25, 5), (0xFFFF, 16), (0, 16), (1, 1), (0xDEADBEEF, 32), (4321, 16),
        ]);
        assert_eq!(fires(&data, false), [Fire {
            v1: 9, is_entity: true, v2: true, entity_global_id: 1234, v3: 1234, position: [27648.0, -27648.0, -1700.0],
            v7: 77, v8: true, max_children: 25, v10: 90.0, weapon_hash: 0xDEADBEEFu32 as i32, v13: 0xDEADBEEFu32 as i32, fire_id: 4321,
            ..Default::default()
        }]);
    }

    #[test]
    fn at_most_five_fires_even_without_data() {
        assert_eq!(fires(&[0xFF], false).len(), MAX_FIRES);
        assert_eq!(fires(&[], false).len(), 0);
    }

    #[test]
    fn newer_builds_have_extra_explosion_fields() {
        let head = [(1, 16), (2, 13), (3, 13), (4, 13), (1, 1), (6, 7), (255, 8), (0, 22), (0, 22), (0, 22), (0, 1), (5, 16), (127, 8), (0b1010, 4)];
        let tail = [(0b01, 2), (7, 13), (0, 48), (0b01, 2), (8, 32)];
        let end = [(1, 1), (9, 16), (1, 8)];
        let split = |fields: &[(u32, usize)]| fields.iter().flat_map(|&(v, n)| if n > 32 { vec![(0, n - 32), (v, 32)] } else { vec![(v, n)] }).collect::<Vec<_>>();
        let old = pack(&split(&[&head[..], &tail, &end].concat()));
        let new = pack(&split(&[&head[..], &[(1, 1)], &tail, &[(0xFFFFFFFF, 32)], &end].concat()));

        let event = parse_explosion(&mut BitReader::new(&old, false), ParseFlags(0));
        assert_eq!((event.owner_net_id, event.explosion_type, event.damage_scale, event.camera_shake), (3, -6, 1.0, 1.0));
        assert_eq!((event.is_audible, event.f189, event.is_invisible, event.f126, event.f241, event.f243), (true, false, true, false, false, true));
        assert_eq!((event.f210, event.f190, event.f191, event.f164, event.f240, event.f218, event.f216), (7, false, true, 8, true, 9, true));
        assert_eq!(event, parse_explosion(&mut BitReader::new(&new, false), ParseFlags(ParseFlags::BUILD_2060 | ParseFlags::BUILD_2944)));
    }

    #[test]
    fn any_input_is_accepted() {
        let mut state = 0x2545F4914F6CDD1Du64;
        for length in (0..120).cycle().take(20_000) {
            let data: Vec<u8> = (0..length).map(|_| { state ^= state << 13; state ^= state >> 7; state ^= state << 17; state as u8 }).collect();
            for flags in 0..8 {
                let hack = flags & ParseFlags::LENGTH_HACK != 0;
                assert!(fires(&data, hack).len() <= MAX_FIRES);
                parse_explosion(&mut BitReader::new(&data, hack), ParseFlags(flags));
            }
        }
    }
}
