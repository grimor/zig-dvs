const std = @import("std");
const dvs = @import("dvs");
const Lfsr = dvs.lfsr;

test "Lfsr20 sequence is deterministic" {
    const taps = Lfsr.Lfsr20.Taps{0x00048};
    var a = Lfsr.Lfsr20.init(.{0x00059});
    var b = Lfsr.Lfsr20.init(.{0x00059});

    for (0..100) |_| {
        const bit_a = a.step(taps);
        const bit_b = b.step(taps);
        try std.testing.expectEqual(bit_a, bit_b);
    }
}

test "Lfsr20 never reaches zero state" {
    const taps = Lfsr.Lfsr20.Taps{0x00048};
    var lfsr = Lfsr.Lfsr20.init(.{0x00059});
    const mask: u32 = (1 << 20) - 1;

    for (0..1000) |_| {
        _ = lfsr.step(taps);
        try std.testing.expect((lfsr.state[0] & mask) != 0);
    }
}

test "Lfsr20 asU32 masks correctly" {
    var lfsr = Lfsr.Lfsr20.init(.{0xFFFFF});
    const val = lfsr.asU32();
    try std.testing.expectEqual(@as(u32, 0xFFFFF), val);
}

test "Lfsr110 getBit spans multiple words" {
    var lfsr = Lfsr.Lfsr110.initZero();
    lfsr.setBit(32, 1);
    try std.testing.expectEqual(@as(u1, 0), lfsr.getBit(31));
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(32));
    try std.testing.expectEqual(@as(u1, 0), lfsr.getBit(33));
}

test "Lfsr110 step produces output bits" {
    var lfsr = Lfsr.Lfsr110.init(.{ 0x00134B, 0, 0, 0 });
    const taps = Lfsr.Lfsr110.Taps{ 0x5E08A4, 0x639C2, 0x3616, 0x0000C };

    var ones: u32 = 0;
    var zeros: u32 = 0;
    for (0..1000) |_| {
        const bit = lfsr.step(taps);
        if (bit == 1) ones += 1 else zeros += 1;
    }
    try std.testing.expect(ones > 0);
    try std.testing.expect(zeros > 0);
}

test "Lfsr pushBit builds state correctly" {
    var lfsr = Lfsr.Lfsr20.initZero();
    lfsr.pushBit(1);
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(19));
    try std.testing.expectEqual(@as(u1, 0), lfsr.getBit(0));

    lfsr.pushBit(0);
    try std.testing.expectEqual(@as(u1, 0), lfsr.getBit(19));
    try std.testing.expectEqual(@as(u1, 1), lfsr.getBit(18));
}
