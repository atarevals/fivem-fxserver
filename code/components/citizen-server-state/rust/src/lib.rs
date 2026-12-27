//! Rust parts of OneSync, linked into citizen-server-state-fivesv.dll.
//!
//! The C++ side of the boundary is `include/state/GameEvents_Five.h` in citizen-server-impl.

mod bits;
mod events;

use bits::BitReader;
use events::{ExplosionEvent, Fire};

/// Mirrors `OneSyncParseFlags` in GameEvents_Five.h.
#[derive(Clone, Copy)]
pub struct ParseFlags(u32);

impl ParseFlags {
    const LENGTH_HACK: u32 = 1 << 0;
    const BUILD_2060: u32 = 1 << 1;
    const BUILD_2944: u32 = 1 << 2;

    fn has(self, flag: u32) -> bool {
        self.0 & flag != 0
    }
}

/// # Safety
/// `data` must be readable for `size` bytes unless `size` is 0.
unsafe fn reader<'a>(data: *const u8, size: usize, flags: ParseFlags) -> BitReader<'a> {
    let data = if data.is_null() || size == 0 { &[] } else { std::slice::from_raw_parts(data, size) };
    BitReader::new(data, flags.has(ParseFlags::LENGTH_HACK))
}

/// Parses a fire event and returns the number of fires written to `out`.
///
/// # Safety
/// `data` must be readable for `size` bytes, `out` writable for `events::MAX_FIRES` elements.
#[no_mangle]
pub unsafe extern "C" fn onesync_parse_fire_event(data: *const u8, size: usize, flags: u32, out: *mut Fire) -> usize {
    let flags = ParseFlags(flags);
    let mut count = 0;
    events::parse_fires(&mut reader(data, size, flags), |fire| {
        out.add(count).write(fire);
        count += 1;
    });
    count
}

/// # Safety
/// `data` must be readable for `size` bytes, `out` writable for one element.
#[no_mangle]
pub unsafe extern "C" fn onesync_parse_explosion_event(data: *const u8, size: usize, flags: u32, out: *mut ExplosionEvent) {
    let flags = ParseFlags(flags);
    out.write(events::parse_explosion(&mut reader(data, size, flags), flags));
}
