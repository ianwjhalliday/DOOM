const std = @import("std");

pub var myargs: []const [:0]const u8 = undefined;

/// Looks for the specified parameter in the program's command line arguments
/// and returns its offset if found, 0 if not.
pub fn M_CheckParm(check: [:0]const u8) usize {
    for (myargs[1..], 1..) |arg, i| {
        if (std.ascii.eqlIgnoreCase(check, arg)) return i;
    }
    return 0;
}

/// Response files split into words on any byte outside '!'..'z', as vanilla
/// did. There's no quoting.
const separators = blk: {
    var s: []const u8 = &.{};
    for (0..256) |b| {
        if (b <= ' ' or b > 'z') s = s ++ [_]u8{b};
    }
    break :blk s;
};

/// Replaces the first @file argument with the words in that file. Returns the
/// file's name, or null if there's no @file argument.
pub fn M_ExpandResponseFile(gpa: std.mem.Allocator, io: std.Io) !?[]const u8 {
    const at = for (myargs[1..], 1..) |arg, i| {
        if (arg.len > 0 and arg[0] == '@') break i;
    } else return null;
    const name = myargs[at][1..];

    const contents = try std.Io.Dir.cwd().readFileAlloc(io, name, gpa, .unlimited);
    defer gpa.free(contents);

    var args: std.ArrayList([:0]const u8) = .empty;
    try args.appendSlice(gpa, myargs[0..at]);

    var words = std.mem.tokenizeAny(u8, contents, separators);
    while (words.next()) |word| try args.append(gpa, try gpa.dupeSentinel(u8, word, 0));

    try args.appendSlice(gpa, myargs[at + 1 ..]);

    myargs = try args.toOwnedSlice(gpa);
    return name;
}
