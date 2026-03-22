const std = @import("std");
const formats = @import("formats.zig");

/// Runtime-extensible registry for timecode format definitions.
/// Allows users to register custom timecode formats beyond the built-in ones.
pub const FormatRegistry = struct {
    custom_formats: std.ArrayList(*const formats.TimecodeDef),
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) FormatRegistry {
        return .{
            .custom_formats = std.ArrayList(*const formats.TimecodeDef).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *FormatRegistry) void {
        self.custom_formats.deinit();
    }

    /// Register a custom timecode format definition.
    pub fn register(self: *FormatRegistry, def: *const formats.TimecodeDef) !void {
        try self.custom_formats.append(def);
    }

    /// Find a format by name, searching custom formats first, then built-ins.
    pub fn find(self: *const FormatRegistry, name: []const u8) ?*const formats.TimecodeDef {
        for (self.custom_formats.items) |fmt| {
            if (std.mem.eql(u8, fmt.name, name)) {
                return fmt;
            }
        }
        return formats.findFormat(name);
    }

    /// Return an iterator over all available formats (custom + built-in).
    pub fn list(self: *const FormatRegistry) FormatIterator {
        return .{
            .registry = self,
            .custom_idx = 0,
            .builtin_idx = 0,
        };
    }
};

pub const FormatIterator = struct {
    registry: *const FormatRegistry,
    custom_idx: usize,
    builtin_idx: usize,

    pub fn next(self: *FormatIterator) ?*const formats.TimecodeDef {
        if (self.custom_idx < self.registry.custom_formats.items.len) {
            const fmt = self.registry.custom_formats.items[self.custom_idx];
            self.custom_idx += 1;
            return fmt;
        }
        if (self.builtin_idx < formats.builtin_formats.len) {
            const fmt = formats.builtin_formats[self.builtin_idx];
            self.builtin_idx += 1;
            return fmt;
        }
        return null;
    }
};

test "FormatRegistry finds built-in formats" {
    const allocator = std.testing.allocator;
    var registry = FormatRegistry.init(allocator);
    defer registry.deinit();

    const serato = registry.find("serato_cd");
    try std.testing.expect(serato != null);
}

test "FormatRegistry custom format takes priority" {
    const allocator = std.testing.allocator;
    var registry = FormatRegistry.init(allocator);
    defer registry.deinit();

    const custom_def = formats.TimecodeDef{
        .name = "custom_tc",
        .desc = "Custom Timecode",
        .bits = 20,
        .resolution = 1200.0,
        .flags = .{},
        .demod = .amplitude,
        .seed = .{ 0x00001, 0, 0, 0 },
        .taps = .{ 0x00003, 0, 0, 0 },
        .length = 500000,
        .safe = 490000,
    };
    try registry.register(&custom_def);

    const found = registry.find("custom_tc");
    try std.testing.expect(found != null);
    try std.testing.expectApproxEqAbs(1200.0, found.?.resolution, 0.001);
}

test "FormatRegistry iterator lists all formats" {
    const allocator = std.testing.allocator;
    var registry = FormatRegistry.init(allocator);
    defer registry.deinit();

    var iter = registry.list();
    var count: usize = 0;
    while (iter.next()) |_| {
        count += 1;
    }
    try std.testing.expectEqual(formats.builtin_formats.len, count);
}
