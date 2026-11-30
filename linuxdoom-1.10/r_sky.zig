const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FRACUNIT = m_fixed.FRACUNIT;

// SKY, store the number for name.
pub const SKYFLATNAME = "F_SKY1";

// The sky map is 256*128*4 maps.
pub const ANGLETOSKYSHIFT = 22;

//
// sky mapping
//
pub export var skyflatnum: c_int = undefined;
pub var skytexture: c_int = undefined;
pub var skytexturemid: fixed_t = undefined;



//
// R_InitSkyMap
// Called whenever the view size changes.
//
pub export fn R_InitSkyMap() void {
    skytexturemid = 100 * FRACUNIT;
}
