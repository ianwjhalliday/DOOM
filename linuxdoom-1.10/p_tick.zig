const p_mobj = @import("p_mobj.zig");
const MObj = p_mobj.MObj;
const p_spec = @import("p_spec.zig");
const p_user = @import("p_user.zig");

const g_game = @import("g_game.zig");
const m_menu = @import("m_menu.zig");
const z_zone = @import("z_zone.zig");

pub var leveltime: c_int = 0;

//
// THINKERS
// Thinkers are allocated with z_zone.create so their kind's destroy can free
// them. Each type embeds a thinker: Thinker field and declares a thinker_kind
// with kindOf.
//


pub const Kind = struct {
    think: *const fn (*Thinker) void,
    destroy: *const fn (*Thinker) void,
};

/// The kind for thinkers of type T: `f` runs each tic, and `destroy` frees
/// the T once its thinker is removed. Both recover the *T from the thinker
/// with @fieldParentPtr, so `thinker` can be any field of T. Each (T, f) is
/// one comptime instantiation with one address, so `th.kind ==
/// T.thinker_kind` identifies a thinker's type.
pub fn kindOf(comptime T: type, comptime f: fn (*T) void) *const Kind {
    return &struct {
        const kind: Kind = .{ .think = think, .destroy = destroy };

        fn think(th: *Thinker) void {
            f(@fieldParentPtr("thinker", th));
        }

        fn destroy(th: *Thinker) void {
            const self: *T = @fieldParentPtr("thinker", th);
            z_zone.destroy(self);
        }
    }.kind;
}

// Doubly linked list of actors.
pub const Thinker = struct {
    prev: *Thinker = undefined, // Set by P_AddThinker
    next: *Thinker = undefined,
    kind: *const Kind,
    state: enum { active, stasis, removed } = .active,
};

fn dummyFn(_: *Thinker) void {}
const dummy_kind: Kind = .{ .think = dummyFn, .destroy = dummyFn };

// Both the head and tail of the thinker list.
var thinkercap: Thinker = .{
    .next = &thinkercap,
    .prev = &thinkercap,
    .kind = &dummy_kind,
};

/// Iterates live and pending-removal thinkers. `next` is read before the
/// current thinker is returned, so the caller may free it. A thinker added
/// while on the last one is not visited, which differs from vanilla's
/// loops. P_RunThinkers depends on that difference, so it stays hand-written.
pub const ThinkerIterator = struct {
    cur: *Thinker,

    pub fn next(it: *ThinkerIterator) ?*Thinker {
        const th = it.cur;
        if (th == &thinkercap) return null;
        it.cur = th.next;
        return th;
    }
};

pub fn thinkers() ThinkerIterator {
    return .{ .cur = thinkercap.next };
}

pub const MObjThinkerIterator = struct {
    inner: ThinkerIterator,

    pub fn next(it: *MObjThinkerIterator) ?*MObj {
        while (it.inner.next()) |th| {
            if (th.kind == MObj.thinker_kind and th.state != .removed)
                return @fieldParentPtr("thinker", th);
        }
        return null;
    }
};

pub fn mobj_thinkers() MObjThinkerIterator {
    return .{ .inner = thinkers() };
}


//
// P_InitThinkers
//
pub fn P_InitThinkers() void {
    thinkercap.prev = &thinkercap;
    thinkercap.next = &thinkercap;
}


//
// P_AddThinker
// Adds a new thinker at the end of the list.
//
pub fn P_AddThinker(thinker: *Thinker) void {
    thinkercap.prev.next = thinker;
    thinker.next = &thinkercap;
    thinker.prev = thinkercap.prev;
    thinkercap.prev = thinker;
}


/// Deallocation is lazy -- it will not actually be freed
/// until its thinking turn comes up.
pub fn P_RemoveThinker(thinker: *Thinker) void {
    thinker.state = .removed;
}

fn unlink(th: *Thinker) void {
    th.next.prev = th.prev;
    th.prev.next = th.next;
}

//
// P_RunThinkers
//
fn P_RunThinkers() void {
    var th = thinkercap.next;
    while (th != &thinkercap) {
        switch (th.state) {
            .active => { th.kind.think(th); th = th.next; },
            .stasis => { th = th.next; },
            .removed => {
                const next = th.next;
                unlink(th);
                th.kind.destroy(th);
                th = next;
            },
        }
    }
}


//
// P_Ticker
//
// Called by C_Ticker,
// can call G_PlayerExited.
// Carries out all thinking of monsters and players.
//
pub fn P_Ticker() void {
    // run the tic
    if (g_game.paused) {
        return;
    }

    // pause if in menu and at least one tic has been run
    if (!g_game.netgame
        and m_menu.menuactive
        and !g_game.demoplayback
        and g_game.players[g_game.consoleplayer].viewz != 1) {
        return;
    }

    for (&g_game.players, 0..) |*player, i| {
        if (g_game.playeringame[i]) {
            p_user.P_PlayerThink(player);
        }
    }

    P_RunThinkers();
    p_spec.P_UpdateSpecials();
    p_mobj.P_RespawnSpecials();

    // for par times
    leveltime += 1;
}
