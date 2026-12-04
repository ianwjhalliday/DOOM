const c = @import("c");

const doomdef = @import("doomdef.zig");
const GameMode = doomdef.GameMode;
const Language = doomdef.Language;

// Game Mode - identify IWAD as shareware, retail etc.
pub var gamemode: GameMode = .Indetermined;

// Language.
pub var language: Language = .English;

// Set if homebrew PWAD stuff has been added.
pub var modifiedgame: c.boolean = c.false;

