const std = @import("std");
const gui_app = @import("gui/app.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    try gui_app.run(allocator);
}
