const std = @import("std");
const Lfsr = @import("lfsr.zig");

/// Hash table size: 2^16 = 65536 buckets.
const HASH_BITS: u5 = 16;
const HASH_SIZE: usize = 1 << HASH_BITS;

const EMPTY: i32 = -1;

/// A single slot in the lookup table, mapping a timecode value to a position.
const Slot = struct {
    timecode: u32,
    next: i32,
};

/// Hash-based lookup table that maps LFSR bitstream states to linear positions.
///
/// Uses a 16-bit hash with chained slots for collision resolution. Each timecode bitstream value maps to
/// a unique position in the control record.
pub const Lut = struct {
    slots: []Slot,
    table: []i32,
    avail: usize,
    allocator: std.mem.Allocator,

    /// Build a new lookup table with capacity for `nslots` positions.
    pub fn init(allocator: std.mem.Allocator, nslots: usize) !Lut {
        const slots = try allocator.alloc(Slot, nslots);
        const table = try allocator.alloc(i32, HASH_SIZE);

        @memset(table, EMPTY);

        return .{
            .slots = slots,
            .table = table,
            .avail = 0,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Lut) void {
        self.allocator.free(self.slots);
        self.allocator.free(self.table);
    }

    /// Push a new timecode value into the lookup table.
    /// The position is implicitly the order of insertion (0, 1, 2, ...).
    pub fn push(self: *Lut, timecode: u32) void {
        if (self.avail >= self.slots.len) return;

        const h = hash(timecode);
        self.slots[self.avail] = .{
            .timecode = timecode,
            .next = self.table[h],
        };
        self.table[h] = @intCast(self.avail);
        self.avail += 1;
    }

    /// Look up a timecode value and return its position, or -1 if not found.
    pub fn lookup(self: *const Lut, timecode: u32) i32 {
        const h = hash(timecode);
        var slot_idx = self.table[h];

        while (slot_idx != EMPTY) {
            const slot = &self.slots[@intCast(slot_idx)];
            if (slot.timecode == timecode) {
                return slot_idx;
            }
            slot_idx = slot.next;
        }

        return EMPTY;
    }

    /// Build the lookup table from an LFSR sequence.
    /// Steps the LFSR `length` times and records each state.
    pub fn buildFromLfsr(
        self: *Lut,
        comptime bit_width: u16,
        seed: [Lfsr.Lfsr(bit_width).words]u32,
        taps: [Lfsr.Lfsr(bit_width).words]u32,
        length: usize,
    ) void {
        var lfsr = Lfsr.Lfsr(bit_width).init(seed);
        for (0..length) |_| {
            if (bit_width <= 32) {
                self.push(lfsr.asU32());
            } else {
                self.push(lfsr.state[0]);
            }
            _ = lfsr.step(taps);
        }
    }

    /// 16-bit hash function for timecode lookup (matches xwax).
    fn hash(timecode: u32) usize {
        const mask: u32 = @intCast(HASH_SIZE - 1);
        const h: u32 = ((timecode >> HASH_BITS) ^ timecode) & mask;
        return @intCast(h);
    }
};

test "Lut basic push and lookup" {
    const allocator = std.testing.allocator;
    var lut = try Lut.init(allocator, 16);
    defer lut.deinit();

    lut.push(0xABCDE);
    lut.push(0x12345);
    lut.push(0xFFFFF);

    try std.testing.expectEqual(@as(i32, 0), lut.lookup(0xABCDE));
    try std.testing.expectEqual(@as(i32, 1), lut.lookup(0x12345));
    try std.testing.expectEqual(@as(i32, 2), lut.lookup(0xFFFFF));
    try std.testing.expectEqual(@as(i32, -1), lut.lookup(0x00000));
}

test "Lut handles hash collisions" {
    const allocator = std.testing.allocator;
    var lut = try Lut.init(allocator, 256);
    defer lut.deinit();

    for (0..256) |i| {
        lut.push(@intCast(i));
    }

    for (0..256) |i| {
        try std.testing.expectEqual(@as(i32, @intCast(i)), lut.lookup(@intCast(i)));
    }
}
