const std = @import("std");
const dvs = @import("dvs");
const Timecoder = dvs.timecoder.Timecoder;
const formats = dvs.formats;

test "Timecoder initializes with Serato CD format" {
    const allocator = std.testing.allocator;
    var tc = try Timecoder.init(allocator, &formats.serato_cd, 44100, 1.0);
    defer tc.deinit();

    try std.testing.expect(tc.getPosition() == null);
    try std.testing.expectEqual(@as(f64, 0.0), tc.getPitch());
    try std.testing.expect(tc.isForwards());
}

test "Timecoder reports zero signal quality without input" {
    const allocator = std.testing.allocator;
    var tc = try Timecoder.init(allocator, &formats.serato_cd, 44100, 1.0);
    defer tc.deinit();

    try std.testing.expectEqual(@as(f64, 0.0), tc.getSignalQuality());
}

test "Timecoder processes silence without crashing" {
    const allocator = std.testing.allocator;
    var tc = try Timecoder.init(allocator, &formats.serato_cd, 44100, 1.0);
    defer tc.deinit();

    var silence = [_]f32{0.0} ** 512;
    tc.submitF32(&silence, 256);

    try std.testing.expect(tc.getPosition() == null);
}

test "Timecoder monitor output reflects input" {
    const allocator = std.testing.allocator;
    var tc = try Timecoder.init(allocator, &formats.serato_cd, 44100, 1.0);
    defer tc.deinit();

    var samples = [_]f32{ 0.5, -0.3 };
    tc.submitF32(&samples, 1);

    const mon = tc.getMonitor();
    try std.testing.expect(mon[0] != 0.0 or mon[1] != 0.0);
}
