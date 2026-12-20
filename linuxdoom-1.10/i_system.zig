const std = @import("std");

const d_net = @import("d_net.zig");
const d_ticcmd = @import("d_ticcmd.zig");
const doomdef = @import("doomdef.zig");
const g_game = @import("g_game.zig");
const i_sound = @import("i_sound.zig");
const i_video = @import("i_video.zig");
const m_misc = @import("m_misc.zig");

const D_QuitNetGame = d_net.D_QuitNetGame;
const G_CheckDemoStatus = g_game.G_CheckDemoStatus;
const M_SaveDefaults = m_misc.M_SaveDefaults;
const TicCmd = d_ticcmd.TicCmd;
const TICRATE = doomdef.TICRATE;

// The std.Io implementation that all file and console I/O goes through.
// Set by main() before anything else runs.
pub var io: std.Io = undefined;

// The process environment variables. Set by main().
pub var environ_map: *const std.process.Environ.Map = undefined;

// Console output, unbuffered, so stdout and stderr stay in order when both
// are redirected to one file.
var stdout_writer: std.Io.File.Writer = undefined;
var stderr_writer: std.Io.File.Writer = undefined;

pub fn initConsole() void {
    stdout_writer = std.Io.File.stdout().writerStreaming(io, &.{});
    stderr_writer = std.Io.File.stderr().writerStreaming(io, &.{});
}

pub fn stdout() *std.Io.Writer {
    return &stdout_writer.interface;
}

pub fn stderr() *std.Io.Writer {
    return &stderr_writer.interface;
}

const mb_used: c_int = 6;

pub fn I_Tactile(on: c_int, off: c_int, total: c_int) void {
    // UNUSED
    // NOTE: It appears this is intended for player input feedback
    // like controller vibration. On and off referring to intensity
    // and total referring to duration prob in milliseconds.
    _ = total;
    _ = off;
    _ = on;
}

const emptycmd = TicCmd{
    .forwardmove = 0,
    .sidemove = 0,
    .angleturn = 0,
    .consistancy = 0,
    .chatchar = 0,
    .buttons = .{ .raw = 0 },
};
pub fn I_BaseTiccmd() *const TicCmd {
    return &emptycmd;
}

pub fn I_ZoneBase(size: *c_int) [*]u8 {
    size.* = mb_used*1024*1024;
    if (std.heap.c_allocator.alloc(u8, @intCast(size.*))) |p| {
        return p.ptr;
    } else |_| {
        I_Error("I_ZoneBase: Failed to allocate zone memory", .{});
    }
}

var basetime: ?std.Io.Timestamp = null;

pub fn I_GetTime() c_int {
    const now = std.Io.Timestamp.now(io, .awake);
    const start = basetime orelse blk: {
        basetime = now;
        break :blk now;
    };
    const ns = start.durationTo(now).nanoseconds;
    return @intCast(@divTrunc(ns * TICRATE, std.time.ns_per_s));
}

// These handlers ask the main thread to quit, as they interrupt it or run on
// another thread. A second Ctrl+C ends the process, in case the main thread
// is stuck.
fn sigint_handler(_: std.posix.SIG) callconv(.c) void {
    i_video.I_RequestQuit();
}

extern "kernel32" fn SetConsoleCtrlHandler(
    handler: ?*const fn (event: u32) callconv(.winapi) c_int,
    add: c_int,
) callconv(.winapi) c_int;

fn consoleCtrlHandler(event: u32) callconv(.winapi) c_int {
    const CTRL_C_EVENT = 0;
    const CTRL_BREAK_EVENT = 1;

    const S = struct { var asked = false; };
    if (S.asked) return 0;
    S.asked = true;

    i_video.I_RequestQuit();

    // When the terminal is closed, Windows ends the process as soon as this
    // function returns, so wait for the main thread to exit first.
    if (event != CTRL_C_EVENT and event != CTRL_BREAK_EVENT) {
        io.sleep(.fromSeconds(5), .awake) catch {};
    }
    return 1;
}

pub fn I_InstallSigint() void {
    if (@import("builtin").os.tag == .windows) {
        _ = SetConsoleCtrlHandler(consoleCtrlHandler, 1);
        return;
    }

    std.posix.sigaction(.INT, &.{
        .handler = .{ .handler = sigint_handler },
        .mask = std.posix.sigemptyset(),
        .flags = std.posix.SA.RESETHAND,
    }, null);
}

pub fn I_Init() void {
    i_sound.I_InitSound();
}

pub fn I_Quit() void {
    D_QuitNetGame();
    i_sound.I_ShutdownSound();
    i_sound.I_ShutdownMusic();
    M_SaveDefaults();
    i_video.I_ShutdownGraphics();
    std.process.exit(0);
}

/// Wait for vertical retrace or pause a bit.
pub fn I_WaitVBL(count: c_int) void {
    io.sleep(.fromMicroseconds(count * (1_000_000 / 70)), .awake) catch {};
}

pub fn I_Error(comptime fmt: []const u8, args: anytype) noreturn {
    stderr().print("Error: " ++ fmt ++ "\n", args) catch {};

    if (@import("builtin").optimize.runtimeSafety()) std.debug.dumpCurrentStackTrace(.{ .first_address = @returnAddress() });

    // Shutdown. Here might be other errors.
    if (g_game.demorecording) {
        _ = G_CheckDemoStatus();
    }

    D_QuitNetGame();
    i_video.I_ShutdownGraphics();

    std.process.exit(@bitCast(@as(i8, -1)));
}
