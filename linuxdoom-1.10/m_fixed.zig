const std = @import("std");

const i_system = @import("i_system.zig");
const I_Error = i_system.I_Error;

pub const FRACBITS = 16;
pub const FRACUNIT = 1 << FRACBITS;

pub const fixed_t = c_int;

/// abs() with C's result for minInt: returns minInt instead of overflowing.
pub fn FixedAbs(x: fixed_t) fixed_t {
    return @bitCast(@abs(x));
}

pub fn FixedMul(a: fixed_t, b: fixed_t) fixed_t {
    // TODO: Is truncation expected here?
    return @truncate((@as(c_longlong, a) * @as(c_longlong, b)) >> FRACBITS);
}

pub fn FixedDiv(a : fixed_t, b: fixed_t) fixed_t {
    const abs_a = @min(@abs(a), std.math.maxInt(fixed_t));
    const abs_b = @min(@abs(b), std.math.maxInt(fixed_t));

    if (abs_a >> 14 >= abs_b) {
        return if (a^b < 0) std.math.minInt(fixed_t) else std.math.maxInt(fixed_t);
    }
    return FixedDiv2(a, b);
}

fn FixedDiv2(a : fixed_t, b: fixed_t) fixed_t {
    const c = @as(f64, @floatFromInt(a)) / @as(f64, @floatFromInt(b)) * FRACUNIT;

    if (c >= 2147483648.0 or c < -2147483648.0) {
        I_Error("FixedDiv: divide by zero", .{});
    }

    return @trunc(c);
}
