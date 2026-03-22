const std = @import("std");
const Lfsr = @import("lfsr.zig");
const lut_mod = @import("lut.zig");

/// Flags controlling channel interpretation for different timecode formats.
pub const FormatFlags = packed struct {
    switch_phase: bool = false,
    switch_primary: bool = false,
    switch_polarity: bool = false,
    _padding: u5 = 0,
};

/// Demodulation method used by the timecode format.
pub const DemodulationType = enum {
    /// Amplitude modulation (Serato, MixVibes): bit determined by peak amplitude.
    amplitude,
    /// Offset modulation (Traktor MK2): bit determined by DC offset / derivative slope.
    offset,
};

/// Definition of a timecode format.
/// Contains all parameters needed to decode a specific control vinyl/CD signal.
pub const TimecodeDef = struct {
    name: [:0]const u8,
    desc: [:0]const u8,
    bits: u16,
    resolution: f64,
    flags: FormatFlags,
    demod: DemodulationType,
    /// LFSR seed (initial state). Only first ceil(bits/32) words are used.
    seed: [4]u32,
    /// LFSR tap polynomial. Only first ceil(bits/32) words are used.
    taps: [4]u32,
    /// Total number of valid cycles in the timecode.
    length: usize,
    /// Last safe position (before label area on vinyl).
    safe: usize,

    pub fn wordCount(self: *const TimecodeDef) usize {
        return (@as(usize, self.bits) + 31) / 32;
    }
};

/// Serato Control CD timecode definition.
/// 1000 Hz carrier, 20-bit LFSR, amplitude modulation.
/// Berlekamp-Massey recovered polynomial and seed.
pub const serato_cd = TimecodeDef{
    .name = "serato_cd",
    .desc = "Serato CD",
    .bits = 20,
    .resolution = 1000.0,
    .flags = .{},
    .demod = .amplitude,
    .seed = .{ 0x00059, 0, 0, 0 },
    .taps = .{ 0x00048, 0, 0, 0 },
    .length = 930000,
    .safe = 909000,
};

/// Serato Control Vinyl (CV02) timecode definition.
pub const serato_vinyl = TimecodeDef{
    .name = "serato_vinyl",
    .desc = "Serato Vinyl",
    .bits = 20,
    .resolution = 1000.0,
    .flags = .{},
    .demod = .amplitude,
    .seed = .{ 0x00059, 0, 0, 0 },
    .taps = .{ 0x00048, 0, 0, 0 },
    .length = 922000,
    .safe = 900000,
};

/// Traktor Scratch MK2 timecode definition.
/// 2500 Hz carrier, 110-bit LFSR, offset demodulation with derivative pre-filter.
pub const traktor_mk2 = TimecodeDef{
    .name = "traktor_mk2",
    .desc = "Traktor Scratch MK2",
    .bits = 110,
    .resolution = 2500.0,
    .flags = .{ .switch_phase = true },
    .demod = .offset,
    .seed = .{ 0x00134B, 0, 0, 0 },
    .taps = .{ 0x5E08A4, 0x639C2, 0x3616, 0x0000C },
    .length = 1500000,
    .safe = 1470000,
};

/// MixVibes DVS timecode definition.
/// 950 Hz carrier, 20-bit LFSR, amplitude modulation.
pub const mixvibes = TimecodeDef{
    .name = "mixvibes",
    .desc = "MixVibes DVS",
    .bits = 20,
    .resolution = 950.0,
    .flags = .{},
    .demod = .amplitude,
    .seed = .{ 0x00080, 0, 0, 0 },
    .taps = .{ 0x00090, 0, 0, 0 },
    .length = 950000,
    .safe = 930000,
};

/// All built-in timecode format definitions.
pub const builtin_formats = [_]*const TimecodeDef{
    &serato_cd,
    &serato_vinyl,
    &traktor_mk2,
    &mixvibes,
};

/// Find a built-in format by name.
pub fn findFormat(name: []const u8) ?*const TimecodeDef {
    for (&builtin_formats) |fmt| {
        if (std.mem.eql(u8, fmt.name, name)) {
            return fmt;
        }
    }
    return null;
}

test "findFormat returns known formats" {
    const serato = findFormat("serato_cd");
    try std.testing.expect(serato != null);
    try std.testing.expectEqual(@as(u16, 20), serato.?.bits);

    const traktor = findFormat("traktor_mk2");
    try std.testing.expect(traktor != null);
    try std.testing.expectEqual(@as(u16, 110), traktor.?.bits);

    const unknown = findFormat("nonexistent");
    try std.testing.expect(unknown == null);
}
