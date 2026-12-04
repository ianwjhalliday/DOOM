const c = @import("c");

const doomdef = @import("doomdef.zig");
const PowerType = doomdef.PowerType;
const WeaponType = doomdef.WeaponType;

const doomstat = @import("doomstat.zig");

const d_info = @import("d_info.zig");
const StateNum = d_info.StateNum;

const d_player = @import("d_player.zig");
const CF_NOCLIP = d_player.CF_NOCLIP;
const CF_NOMOMENTUM = d_player.CF_NOMOMENTUM;
const Player = d_player.Player;

const m_angle = @import("m_angle.zig");
const angle_t = m_angle.angle_t;
const ANG90 = m_angle.ANG90;
const ANG180 = m_angle.ANG180;
const ANGLETOFINESHIFT = m_angle.ANGLETOFINESHIFT;
const FINEANGLES = m_angle.FINEANGLES;
const FINEMASK = m_angle.FINEMASK;

const m_fixed = @import("m_fixed.zig");
const fixed_t = m_fixed.fixed_t;
const FixedMul = m_fixed.FixedMul;
const FRACUNIT = m_fixed.FRACUNIT;

const p_map = @import("p_map.zig");

const p_mobj = @import("p_mobj.zig");
const MF_JUSTATTACKED = p_mobj.MF_JUSTATTACKED;
const MF_NOCLIP = p_mobj.MF_NOCLIP;
const MF_SHADOW = p_mobj.MF_SHADOW;

const p_pspr = @import("p_pspr.zig");

const p_spec = @import("p_spec.zig");

const p_tick = @import("p_tick.zig");

const r_main = @import("r_main.zig");

// Index of the special effects (INVUL inverse) map.
const INVERSECOLORMAP = 32;

// 16 pixels of bob
const MAXBOB = 0x100000;

var onground = false;

//
// P_Thrust
// Moves the given origin along a given angle.
//
fn P_Thrust(player: *Player, angle: angle_t, move: fixed_t) void {
    const fineangle = angle >> ANGLETOFINESHIFT;

    player.mo.?.momx +%= FixedMul(move, m_angle.finecosine[fineangle]);
    player.mo.?.momy +%= FixedMul(move, m_angle.finesine[fineangle]);
}


//
// P_CalcHeight
// Calculate the walking / running height adjustment
//
fn P_CalcHeight(player: *Player) void {
    // Regular movement bobbing
    // (needs to be calculated for gun swing
    // even if not on ground)
    // OPTIMIZE: tablify angle
    // Note: a LUT allows for effects
    //  like a ramp with low health.
    player.bob = FixedMul(player.mo.?.momx, player.mo.?.momx) +% FixedMul(player.mo.?.momy, player.mo.?.momy);
    player.bob >>= 2;
    player.bob = @min(player.bob, MAXBOB);

    if (player.cheats & CF_NOMOMENTUM != 0 or !onground) {
        // BUG: This block is suspicious, setting viewz three different ways
        player.viewz = player.mo.?.z +% c.VIEWHEIGHT;
        player.viewz = @min(player.viewz, player.mo.?.ceilingz -% 4*FRACUNIT);
        player.viewz = player.mo.?.z +% player.viewheight;
        return;
    }

    const angle = (FINEANGLES / 20 *% p_tick.leveltime) & FINEMASK;
    const bob = FixedMul(@divTrunc(player.bob, 2), m_angle.finesine[@intCast(angle)]);


    // move viewheight
    if (player.playerstate == .Live) {
        player.viewheight +%= player.deltaviewheight;

        if (player.viewheight > c.VIEWHEIGHT) {
            player.viewheight = c.VIEWHEIGHT;
            player.deltaviewheight = 0;
        }

        if (player.viewheight < c.VIEWHEIGHT/2) {
            player.viewheight = c.VIEWHEIGHT/2;
            if (player.deltaviewheight <= 0) {
                player.deltaviewheight = 1;
            }
        }

        if (player.deltaviewheight != 0) {
            player.deltaviewheight +%= FRACUNIT/4;
            if (player.deltaviewheight == 0) {
                player.deltaviewheight = 1;
            }
        }
    }
    player.viewz = @min(player.mo.?.z +% player.viewheight +% bob, player.mo.?.ceilingz -% 4*FRACUNIT);
}


//
// P_MovePlayer
//
fn P_MovePlayer(player: *Player) void {
    const cmd = &player.cmd;

    player.mo.?.angle +%= @bitCast(@as(c_int, cmd.angleturn) << 16);

    // Do not let the player control movement
    // if not on ground.
    onground = player.mo.?.z <= player.mo.?.floorz;

    if (cmd.forwardmove != 0 and onground) {
        P_Thrust(player, player.mo.?.angle, @as(c_int, @as(i8, @bitCast(cmd.forwardmove))) * 2048);
    }

    if (cmd.sidemove != 0 and onground) {
        P_Thrust(player, player.mo.?.angle -% ANG90, @as(c_int, @as(i8, @bitCast(cmd.sidemove))) * 2048);
    }

    if ((cmd.forwardmove != 0 or cmd.sidemove != 0) and player.mo.?.state == StateNum.PLAY.state()) {
        _ = p_mobj.P_SetMobjState(player.mo.?, .PLAY_RUN1);
    }
}


//
// P_DeathThink
// Fall on your face when dying.
// Decrease POV height to floor height.
//
const ANG5 = ANG90/18;

fn P_DeathThink(player: *Player) void {
    p_pspr.P_MovePsprites(player);

    // fall to the ground
    if (player.viewheight > 6 * FRACUNIT) {
        player.viewheight -%= FRACUNIT;
    }

    if (player.viewheight < 6 * FRACUNIT) {
        player.viewheight = 6 * FRACUNIT;
    }

    player.deltaviewheight = 0;
    onground = player.mo.?.z <= player.mo.?.floorz;
    P_CalcHeight(player);

    if (player.attacker != null and player.attacker != player.mo) {
        const angle = r_main.R_PointToAngle2(player.mo.?.x, player.mo.?.y, player.attacker.?.x, player.attacker.?.y);
        const delta = angle -% player.mo.?.angle;

        if (delta < ANG5 or delta > -%ANG5) {
            // Looking at killer,
            //  so fade damage flash down.
            player.mo.?.angle = angle;

            if (player.damagecount != 0) {
                player.damagecount -= 1;
            }
        } else if (delta < ANG180) {
            player.mo.?.angle +%= ANG5;
        } else {
            player.mo.?.angle -%= ANG5;
        }
    } else if (player.damagecount != 0) {
        player.damagecount -= 1;
    }

    if (player.cmd.buttons & c.BT_USE != 0) {
        player.playerstate = .Reborn;
    }
}


//
// P_PlayerThink
//
pub fn P_PlayerThink(player: *Player) void {
    // fixme: do this in the cheat code
    if (player.cheats & CF_NOCLIP != 0) {
        player.mo.?.flags |= MF_NOCLIP;
    } else {
        player.mo.?.flags &= ~MF_NOCLIP;
    }

    // chain saw run forward
    const cmd = &player.cmd;
    if (player.mo.?.flags & MF_JUSTATTACKED != 0) {
        cmd.angleturn = 0;
        cmd.forwardmove = 0xc800/512;
        cmd.sidemove = 0;
        player.mo.?.flags &= ~MF_JUSTATTACKED;
    }

    if (player.playerstate == .Dead) {
        P_DeathThink(player);
        return;
    }

    // Move around.
    // Reactiontime is used to prevent movement
    //  for a bit after a teleport.
    if (player.mo.?.reactiontime != 0) {
        player.mo.?.reactiontime -= 1;
    } else {
        P_MovePlayer(player);
    }

    P_CalcHeight(player);

    if (player.mo.?.subsector.sector[0].special != 0) {
        p_spec.P_PlayerInSpecialSector(player);
    }

    // Check for weapon change.

    // A special event has no other buttons.
    if (cmd.buttons & c.BT_SPECIAL != 0) {
        cmd.buttons = 0;
    }

    if (cmd.buttons & c.BT_CHANGE != 0) {
        // The actual changing of the weapon is done
        //  when the weapon psprite can do it
        //  (read: not in the middle of an attack).
        var newweapon: WeaponType = @fromBackingInt(@intCast((cmd.buttons & c.BT_WEAPONMASK) >> c.BT_WEAPONSHIFT));

        if (newweapon == .Fist
            and player.weaponowned[@backingInt(WeaponType.Chainsaw)] != 0
            and !(player.readyweapon == .Chainsaw
                and player.power(PowerType.Strength).* != 0)) {
            newweapon = .Chainsaw;
        }

        if (doomstat.gamemode == .Commercial
            and newweapon == .Shotgun
            and player.weaponowned[@backingInt(WeaponType.SuperShotgun)] != 0
            and player.readyweapon != .SuperShotgun) {
            newweapon = .SuperShotgun;
        }

        if (player.weaponowned[@backingInt(newweapon)] != 0
            and newweapon != player.readyweapon) {
            // Do not go to plasma or BFG in shareware,
            //  even if cheated.
            if ((newweapon != .Plasma and newweapon != .Bfg) or doomstat.gamemode != .Shareware) {
                player.pendingweapon = newweapon;
            }
        }
    }

    // check for use
    if (cmd.buttons & c.BT_USE != 0) {
        if (player.usedown == c.false) {
            p_map.P_UseLines(player);
            player.usedown = c.true;
        }
    } else {
        player.usedown = c.false;
    }

    // cycle psprites
    p_pspr.P_MovePsprites(player);

    // Counters, time dependend power ups.

    // Strength counts up to diminish fade.
    if (player.power(PowerType.Strength).* != 0) {
        player.power(PowerType.Strength).* += 1;
    }

    if (player.power(PowerType.Invulnerability).* != 0) {
        player.power(PowerType.Invulnerability).* -= 1;
    }

    if (player.power(PowerType.Invisibility).* != 0) {
        player.power(PowerType.Invisibility).* -= 1;
        if (player.power(PowerType.Invisibility).* == 0) {
            player.mo.?.flags &= ~MF_SHADOW;
        }
    }

    if (player.power(PowerType.Infrared).* != 0) {
        player.power(PowerType.Infrared).* -= 1;
    }

    if (player.power(PowerType.IronFeet).* != 0) {
        player.power(PowerType.IronFeet).* -= 1;
    }

    if (player.damagecount != 0) {
        player.damagecount -= 1;
    }

    if (player.bonuscount != 0) {
        player.bonuscount -= 1;
    }

    // BUG: When the player has both Invulnerability and Infrared and
    // Invulnerability starts its warning flash the code here sets the
    // colormap to 0 instead of checking the Infrared state.
    //
    // Handling colormaps.
    if (player.power(PowerType.Invulnerability).* != 0) {
        player.fixedcolormap = if (player.powerShows(PowerType.Invulnerability)) INVERSECOLORMAP else 0;
    } else if (player.power(PowerType.Infrared).* != 0) {
        // almost full bright
        player.fixedcolormap = if (player.powerShows(PowerType.Infrared)) 1 else 0;
    } else {
        player.fixedcolormap = 0;
    }
}
