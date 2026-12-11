// The data sampled per tick (single player)
// and transmitted to other peers (multiplayer).
// Mainly movements/button commands per game tick,
// plus a checksum for internal state consistency.
pub const TicCmd = extern struct {
    forwardmove: i8,        // *2048 for move
    sidemove: i8,           // *2048 for move
    angleturn: c_short,     // <<16 for angle delta
    consistancy: c_short,   // checks for net game
    chatchar: u8,
    buttons: Buttons,
};

const Buttons = packed union(u8) {
    normal: Normal,
    special: Special,
    raw: u8,

    const Normal = packed struct(u8) {
        attack: bool = false, //  bit 0, formerly BT_ATTACK = 1
        use: bool = false, //     bit 1, formerly BT_USE = 2
        change: bool = false, //  bit 2, formerly BT_CHANGE = 4
        weapon: u3 = 0, //        bit 3-5, formerly BT_WEAPONMASK and BT_WEAPONSHIFT
        _unused: u1 = 0, //       bit 6, unused for normal
        special: bool = false, // bit 7, formerly BT_SPECIAL = 128
    };

    const Special = packed struct(u8) {
        kind: Kind, //            bit 0-1, formerly BT_SPECIALMASK, BTS_PAUSE = 1, BTS_SAVEGAME = 2
        slot: u3 = 0, //          bit 2-4, BTS_SAVEMASK >> BTS_SAVESHIFT
        _unused: u2 = 0, //       bit 5-6, unused for special
        special: bool = true, //  bit 7, formerly BT_SPECIAL = 128

        // Non-exhaustive: a net packet or demo can carry 0 or 3.
        const Kind = enum(u2) { pause = 1, savegame = 2, _ };
    };
};
