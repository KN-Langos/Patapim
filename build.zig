const std = @import("std");

pub fn build(b: *std.Build) void {
    // Setup target and optimization options.
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Create modules.
    const lib_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Setup dependencies.
    const reportz_dep = b.dependency("reportz", .{
        .target = target,
        .optimize = optimize,
    });
    const reportz_lib = reportz_dep.module("reportz");
    lib_mod.addImport("reportz", reportz_lib);

    const zli_dep = b.dependency("zli", .{
        .target = target,
        // .optimize = optimize,
    });
    const zli_lib = zli_dep.module("zli");
    exe_mod.addImport("zli", zli_lib);
    exe_mod.addImport("reportz", reportz_lib);

    // Link and configure everything.
    exe_mod.addImport("patapim", lib_mod);

    const lib = b.addLibrary(.{
        .linkage = .static,
        .name = "Patapim",
        .root_module = lib_mod,
    });

    b.installArtifact(lib);

    const exe = b.addExecutable(.{
        .name = "Patapim",
        .root_module = exe_mod,
    });
    // Every Patapim call nests several interpreter calls on the native stack.
    // The interpreter's call depth limit (`max_call_depth`) must fit in this.
    exe.stack_size = 256 * 1024 * 1024;

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);

    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    const lib_unit_tests = b.addTest(.{
        .root_module = lib_mod,
    });

    const run_lib_unit_tests = b.addRunArtifact(lib_unit_tests);

    const exe_unit_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_lib_unit_tests.step);
    test_step.dependOn(&run_exe_unit_tests.step);
}
