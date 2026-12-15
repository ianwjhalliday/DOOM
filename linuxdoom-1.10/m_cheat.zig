pub const CheatSeq = struct {
    code: []const u8,
    param_count: usize = 0,
    params: [2]u8 = undefined,
    pos: usize = 0,

    /// Feeds one keypress. True when the code and all its parameters are complete.
    pub fn check(cht: *CheatSeq, key: u8) bool {
        if (cht.pos >= cht.code.len) {
            cht.params[cht.pos - cht.code.len] = key;
        } else if (cht.code[cht.pos] != key) {
            cht.pos = 0;
            if (cht.code[cht.pos] == key) cht.pos += 1;
            return false;
        }
        cht.pos += 1;

        if (cht.pos == cht.code.len + cht.param_count) {
            cht.pos = 0;
            return true;
        }
        return false;
    }
};
