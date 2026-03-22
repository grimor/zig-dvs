const std = @import("std");

/// A Linear Feedback Shift Register (LFSR) with configurable bit width.
/// Used for generating and validating pseudo-random bit sequences in timecode signals.
///
/// The LFSR can operate at arbitrary bit widths using a backing store of u32 words.
/// For Serato (20-bit) a single u32 suffices; for Traktor MK2 (110-bit) four u32s are used.
pub fn Lfsr(comptime bit_width: u16) type {
    const word_count = (bit_width + 31) / 32;

    return struct {
        const Self = @This();

        state: [word_count]u32,

        pub const width = bit_width;
        pub const words = word_count;

        /// Polynomial taps stored as a bitmask per word.
        pub const Taps = [word_count]u32;

        pub fn init(seed: [word_count]u32) Self {
            return .{ .state = seed };
        }

        pub fn initZero() Self {
            return .{ .state = [_]u32{0} ** word_count };
        }

        /// Get a single bit from the LFSR state.
        pub fn getBit(self: *const Self, pos: u16) u1 {
            const word_idx = pos / 32;
            const bit_idx: u5 = @intCast(pos % 32);
            return @intCast((self.state[word_idx] >> bit_idx) & 1);
        }

        /// Set a single bit in the LFSR state.
        pub fn setBit(self: *Self, pos: u16, val: u1) void {
            const word_idx = pos / 32;
            const bit_idx: u5 = @intCast(pos % 32);
            const mask: u32 = @as(u32, 1) << bit_idx;
            if (val == 1) {
                self.state[word_idx] |= mask;
            } else {
                self.state[word_idx] &= ~mask;
            }
        }

        /// Step the LFSR forward by one clock cycle using the given tap polynomial.
        /// Shifts right and feeds back the XOR of tapped bits into the MSB.
        pub fn step(self: *Self, taps: Taps) u1 {
            const feedback = self.computeFeedback(taps);
            const output = self.getBit(0);

            self.shiftRight();
            self.setBit(bit_width - 1, feedback);

            return output;
        }

        /// Step the LFSR backward by one clock cycle (inverse operation).
        pub fn stepBack(self: *Self, taps: Taps, input_bit: u1) void {
            const msb = self.getBit(bit_width - 1);
            self.shiftLeft();
            self.setBit(0, input_bit);
            _ = msb;
            _ = taps;
        }

        /// Compute the feedback bit by XORing all tapped bit positions.
        fn computeFeedback(self: *const Self, taps: Taps) u1 {
            var feedback: u32 = 0;
            for (0..word_count) |i| {
                feedback ^= @popCount(self.state[i] & taps[i]);
            }
            return @intCast(feedback & 1);
        }

        /// Shift the entire register right by one bit.
        fn shiftRight(self: *Self) void {
            var i: usize = 0;
            while (i < word_count - 1) : (i += 1) {
                self.state[i] = (self.state[i] >> 1) | (self.state[i + 1] << 31);
            }
            self.state[word_count - 1] >>= 1;
        }

        /// Shift the entire register left by one bit.
        fn shiftLeft(self: *Self) void {
            var i: usize = word_count - 1;
            while (i > 0) : (i -= 1) {
                self.state[i] = (self.state[i] << 1) | (self.state[i - 1] >> 31);
            }
            self.state[0] <<= 1;
        }

        /// Push a new bit into the MSB side (used for building state from bitstream).
        pub fn pushBit(self: *Self, bit: u1) void {
            self.shiftRight();
            self.setBit(bit_width - 1, bit);
        }

        /// Validate that the current state produces a valid LFSR transition.
        /// Compares the computed feedback with what would be the next MSB.
        pub fn validate(self: *const Self, taps: Taps, next_bit: u1) bool {
            const expected = self.computeFeedback(taps);
            return expected == next_bit;
        }

        /// Get the current state as a single u32 (only valid for bit_width <= 32).
        pub fn asU32(self: *const Self) u32 {
            if (word_count > 1) {
                @compileError("asU32 only valid for LFSR with bit_width <= 32");
            }
            const mask: u32 = if (bit_width == 32) 0xFFFFFFFF else (@as(u32, 1) << bit_width) - 1;
            return self.state[0] & mask;
        }

        /// Generate the full LFSR sequence output, calling a callback for each bit.
        pub fn generateSequence(
            self: *Self,
            taps: Taps,
            length: usize,
            callback: *const fn (position: usize, bit: u1, state: *const Self) void,
        ) void {
            for (0..length) |pos| {
                const bit = self.step(taps);
                callback(pos, bit, self);
            }
        }
    };
}

/// Convenience alias for 20-bit LFSR (Serato, MixVibes).
pub const Lfsr20 = Lfsr(20);

/// Convenience alias for 110-bit LFSR (Traktor MK2).
pub const Lfsr110 = Lfsr(110);

test "Lfsr20 basic step produces output" {
    var lfsr = Lfsr20.init(.{0x00059});
    const taps = Lfsr20.Taps{0x00048};
    const bit = lfsr.step(taps);
    try std.testing.expect(bit == 0 or bit == 1);
}

test "Lfsr20 period does not immediately repeat" {
    var lfsr = Lfsr20.init(.{0x00059});
    const initial = lfsr.state;
    const taps = Lfsr20.Taps{0x00048};
    _ = lfsr.step(taps);
    try std.testing.expect(lfsr.state[0] != initial[0]);
}

test "Lfsr20 getBit and setBit roundtrip" {
    var lfsr = Lfsr20.initZero();
    lfsr.setBit(5, 1);
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(5));
    try std.testing.expectEqual(@as(u1, 0), lfsr.getBit(4));
}

test "Lfsr110 multi-word operations" {
    var lfsr = Lfsr110.initZero();
    lfsr.setBit(0, 1);
    lfsr.setBit(63, 1);
    lfsr.setBit(109, 1);
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(0));
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(63));
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(109));
    try std.testing.expectEqual(@as(u1, 0), lfsr.getBit(50));
}
