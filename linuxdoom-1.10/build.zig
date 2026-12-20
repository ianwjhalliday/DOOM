const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const c_files = [_][]const u8{
        "tsf.c",
        "i_sound_device.c",
    };

    // Only third-party audio C remains: the miniaudio shim and TinySoundFont.
    // Zig passes clang only its default warnings, so ask for more. Debug builds
    // also run them under UBSan, Zig's default for C.
    const cflags = [_][]const u8{ "-Wall" };

    // pkg-config supplies GLFW's include path here and its link flags below.
    const c_glfw = b.addTranslateC(.{
        .root_source_file = b.path("cimport/glfw.h"),
        .target = target,
        .optimize = optimize,
    });

    // One module holds both the Zig code (rooted at i_main.zig, which reaches
    // the rest through @import) and the C files that haven't been converted yet.
    const mod = b.createModule(.{
        .root_source_file = b.path("i_main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "c_glfw", .module = c_glfw.createModule() },
        },
    });
    // tables.h tests LINUX for <math.h>.
    mod.addCMacro("LINUX", "");
    mod.addCSourceFiles(.{ .files = &c_files, .flags = &cflags });
    mod.addIncludePath(b.path("."));

    if (target.result.os.tag == .windows) {
        if (b.lazyDependency("glfw_win64", .{})) |glfw| {
            c_glfw.addIncludePath(glfw.path("include"));
            mod.addObjectFile(glfw.path("lib-mingw-w64/libglfw3.a"));
        }
        mod.linkSystemLibrary("opengl32", .{});
        mod.linkSystemLibrary("gdi32", .{});
        mod.linkSystemLibrary("user32", .{});
        mod.linkSystemLibrary("shell32", .{});
    } else {
        c_glfw.linkSystemLibrary("glfw3", .{});
        mod.linkSystemLibrary("glfw3", .{});
    }

    if (target.result.os.tag == .macos) {
        mod.linkFramework("Cocoa", .{});
        mod.linkFramework("IOKit", .{});
        mod.linkFramework("CoreFoundation", .{});
        mod.linkFramework("OpenGL", .{});
        // miniaudio's default runtime linking dlopens "CoreFoundation.framework/CoreFoundation"
        // by relative path, which newer macOS no longer resolves, so it silently falls back
        // to the Null backend (no sound). Link the audio frameworks directly instead.
        mod.addCMacro("MA_NO_RUNTIME_LINKING", "");
        mod.linkFramework("CoreAudio", .{});
        mod.linkFramework("AudioToolbox", .{});
    }

    const exe = b.addExecutable(.{
        .name = "doomzig",
        .root_module = mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run doomzig");
    run_step.dependOn(&run_cmd.step);

    // Compiles without installing. zls build-on-save runs this step to report
    // compile errors as diagnostics.
    const check = b.step("check", "Compile without installing, for zls build-on-save");
    check.dependOn(&exe.step);
}
