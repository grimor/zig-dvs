const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // --- raylib-zig dependency ---
    const raylib_dep = b.dependency("raylib-zig", .{
        .target = target,
        .optimize = optimize,
    });
    const raylib = raylib_dep.module("raylib");
    const raylib_artifact = raylib_dep.artifact("raylib");

    // --- miniaudio (vendored C header, compiled as static lib) ---
    const miniaudio_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    miniaudio_mod.addCSourceFile(.{
        .file = b.path("deps/miniaudio/miniaudio_impl.c"),
        .flags = &.{},
    });
    miniaudio_mod.addIncludePath(b.path("deps/miniaudio"));
    if (target.result.os.tag == .windows) {
        miniaudio_mod.linkSystemLibrary("ole32", .{});
    }

    const miniaudio_lib = b.addLibrary(.{
        .name = "miniaudio",
        .root_module = miniaudio_mod,
    });

    // --- DVS core module (used by both exe and tests) ---
    const dvs_mod = b.addModule("dvs", .{
        .root_source_file = b.path("src/dvs.zig"),
        .target = target,
        .optimize = optimize,
    });

    // --- Main executable ---
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe_mod.addImport("raylib", raylib);
    exe_mod.addImport("dvs", dvs_mod);
    exe_mod.addIncludePath(b.path("deps/miniaudio"));

    const exe = b.addExecutable(.{
        .name = "zig-dvs",
        .root_module = exe_mod,
    });
    exe.linkLibrary(miniaudio_lib);
    exe.linkLibrary(raylib_artifact);

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run the DVS application");
    run_step.dependOn(&run_cmd.step);

    // --- Tests ---
    const test_mod = b.createModule(.{
        .root_source_file = b.path("tests/main_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addImport("dvs", dvs_mod);

    const unit_tests = b.addTest(.{
        .root_module = test_mod,
    });

    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
