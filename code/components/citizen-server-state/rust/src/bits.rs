/// Reads the game's bit stream, the counterpart of `rl::MessageBufferView`.
///
/// Fields are packed most significant bit first without alignment. The data comes from clients, so running past its
/// end is normal: such a read yields 0 and still advances, which makes every later read yield 0 as well.
pub struct BitReader<'a> {
    data: &'a [u8],
    bit: usize,
    length_hack: bool,
}

impl<'a> BitReader<'a> {
    pub fn new(data: &'a [u8], length_hack: bool) -> Self {
        Self { data, bit: 0, length_hack }
    }

    /// Reads up to 32 bits.
    pub fn read(&mut self, length: usize) -> u32 {
        debug_assert!((1..=32).contains(&length));
        // object ids take 13 bits, or 16 if the server allows more objects
        let length = if length == 13 && self.length_hack { 16 } else { length };

        let start = self.bit;
        let end = start + length;
        self.bit = end;

        let last = end.div_ceil(8);
        let Some(bytes) = self.data.get(start / 8..last) else { return 0 };
        let value = bytes.iter().fold(0u64, |value, &byte| value << 8 | u64::from(byte));
        ((value >> (last * 8 - end)) & ((1 << length) - 1)) as u32
    }

    pub fn read_bool(&mut self) -> bool {
        self.read(1) != 0
    }

    pub fn read_u16(&mut self, length: usize) -> u16 {
        self.read(length) as u16
    }

    /// A sign bit followed by `length - 1` bits of magnitude.
    pub fn read_signed(&mut self, length: usize) -> i32 {
        let negative = self.read_bool();
        let magnitude = self.read(length - 1) as i32;
        if negative { magnitude.wrapping_neg() } else { magnitude }
    }

    /// A value between 0 and `range`.
    pub fn read_float(&mut self, length: usize, range: f32) -> f32 {
        self.read(length) as i32 as f32 / max_value(length) * range
    }

    /// A value between `-range` and `range`.
    pub fn read_signed_float(&mut self, length: usize, range: f32) -> f32 {
        self.read_signed(length) as f32 / max_value(length - 1) * range
    }

    /// World coordinates, with `length` bits for each axis.
    pub fn read_position(&mut self, length: usize) -> [f32; 3] {
        [
            self.read_signed_float(length, 27648.0),
            self.read_signed_float(length, 27648.0),
            self.read_float(length, 4416.0) - 1700.0,
        ]
    }
}

fn max_value(length: usize) -> f32 {
    ((1u64 << length) - 1) as f32
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// Packs `(value, bits)` fields the way the game does.
    pub fn pack(fields: &[(u32, usize)]) -> Vec<u8> {
        let bits: Vec<bool> = fields.iter().flat_map(|&(value, length)| (0..length).rev().map(move |i| value >> i & 1 != 0)).collect();
        bits.chunks(8).map(|chunk| chunk.iter().enumerate().fold(0, |byte, (i, &bit)| byte | u8::from(bit) << (7 - i))).collect()
    }

    #[test]
    fn reads_unaligned_fields() {
        let data = pack(&[(5, 3), (0x1ABC, 13), (1, 1), (0xDEADBEEF, 32), (0x155, 9)]);
        let mut reader = BitReader::new(&data, false);
        assert_eq!([reader.read(3), reader.read(13), reader.read(1), reader.read(32), reader.read(9)], [5, 0x1ABC, 1, 0xDEADBEEF, 0x155]);
    }

    #[test]
    fn length_hack_widens_only_object_ids() {
        let data = pack(&[(0xBEEF, 16), (0x7FF, 12)]);
        let mut reader = BitReader::new(&data, true);
        assert_eq!([reader.read(13), reader.read(12)], [0xBEEF, 0x7FF]);
    }

    #[test]
    fn signed_values() {
        let data = pack(&[(1, 1), (5, 7), (0, 1), (5, 7), (1, 1), (0, 7)]);
        let mut reader = BitReader::new(&data, false);
        assert_eq!([reader.read_signed(8), reader.read_signed(8), reader.read_signed(8)], [-5, 5, 0]);
    }

    #[test]
    fn reading_past_the_end_yields_zero_from_then_on() {
        let mut reader = BitReader::new(&[0xFF, 0xFF], false);
        assert_eq!([reader.read(15), reader.read(2), reader.read(1)], [0x7FFF, 0, 0]);
        assert_eq!(BitReader::new(&[], true).read(32), 0);
    }

    #[test]
    fn floats_cover_their_range() {
        let data = pack(&[(0x7FFFFFFF, 31), (0, 1), (0x3FFFFFFF, 30), (1, 1), (0x3FFFFFFF, 30)]);
        let mut reader = BitReader::new(&data, false);
        assert_eq!([reader.read_float(31, 4416.0), reader.read_signed_float(31, 27648.0), reader.read_signed_float(31, 27648.0)], [4416.0, 27648.0, -27648.0]);
    }
}
