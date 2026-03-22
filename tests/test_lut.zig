const std = @import("std");
const dvs = @import("dvs");
const Lut = dvs.lut.Lut;

test "LUT init and deinit" {
    const allocator = std.testing.allocator;
    var lut = try Lut.init(allocator, 1024);
    defer lut.deinit();
    try std.testing.expectEqual(@as(usize, 0), lut.avail);
}

test "LUT sequential push maintains order" {
    const allocator = std.testing.allocator;
    var lut = try Lut.init(allocator, 1024);
    defer lut.deinit();

    for (0..100) |i| {
        lut.push(@intCast(i * 37 + 7));
    }

    try std.testing.expectEqual(@as(usize, 100), lut.avail);

    for (0..100) |i| {
        const pos = lut.lookup(@intCast(i * 37 + 7));
        try std.testing.expectEqual(@as(i32, @intCast(i)), pos);
    }
}

test "LUT lookup returns -1 for unknown timecodes" {
    const allocator = std.testing.allocator;
    var lut = try Lut.init(allocator, 16);
    defer lut.deinit();

    lut.push(42);
    try std.testing.expectEqual(@as(i32, -1), lut.lookup(43));
    try std.testing.expectEqual(@as(i32, -1), lut.lookup(0));
    try std.testing.expectEqual(@as(i32, 0), lut.lookup(42));
}

test "LUT buildFromLfsr populates entries" {
    const allocator = std.testing.allocator;
    const Lfsr = dvs.lfsr;
    var lut = try Lut.init(allocator, 1000);
    defer lut.deinit();

    lut.buildFromLfsr(
        20,
        Lfsr.Lfsr20.Taps{0x00059},
        Lfsr.Lfsr20.Taps{0x00048},
        1000,
    );

    try std.testing.expectEqual(@as(usize, 1000), lut.avail);
}
