// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Regular expressions, to find signals by their names.
//!
//!   text       anywhere in the name; large and small letters are the same, as in VHDL
//!   .          any character          [abc] [^a-f]   one of these, none of these
//!   ^  $       begin and end          \d \w \s \b    digit, letter, space, edge of a word
//!   *  +  ?    how often              {2} {2,} {2,5}
//!   (a|b)      one or the other       \.             the character itself
//!
//! All ways to read a name are followed at once, one character after the other.  So the
//! time grows with the length of the name, and no expression can take forever.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Regex = @This();

const Set = std.StaticBitSet(256);
/// Jumps are counted from where they stand, so that a part can be moved and copied.
const Step = union(enum) {
    set: Set,
    split: [2]i32,
    jump: i32,
    begin,
    end,
    /// Between a letter and something else, or, if false, not there.
    edge: bool,
    found,
};

steps: []const Step,
/// The places in `steps` that are reached now, and after this character.
now: Places,
next: Places,

const longest = 1000;
const most_steps = 5000;
pub const Error = error{ BadRegex, OutOfMemory };

const Places = struct {
    list: []u32,
    count: usize = 0,
    /// The round in which each step was reached last.
    seen: []u32,
    round: u32 = 0,

    fn init(arena: Allocator, n: usize) !Places {
        const p: Places = .{ .list = try arena.alloc(u32, n), .seen = try arena.alloc(u32, n) };
        @memset(p.seen, 0);
        return p;
    }
    fn clear(p: *Places) void {
        p.count = 0;
        p.round +%= 1;
        if (p.round != 0) return;
        @memset(p.seen, 0);
        p.round = 1;
    }
};

/// Everything lives in `arena`.  After error.BadRegex, `why` says what is wrong.
pub fn init(arena: Allocator, pattern: []const u8, why: *[]const u8) Error!Regex {
    var r: Reader = .{ .arena = arena, .text = pattern, .why = why };
    if (pattern.len > longest) return r.fail("this is too long");
    try r.either();
    if (r.at < pattern.len) return r.fail("a ) without its (");
    try r.add(.found);
    const n = r.steps.items.len;
    return .{ .steps = r.steps.items, .now = try .init(arena, n), .next = try .init(arena, n) };
}

/// Whether it is somewhere in `text`.
pub fn matches(r: *Regex, text: []const u8) bool {
    r.now.clear();
    for (0..text.len + 1) |i| {
        // It may begin at every character.
        if (r.reach(&r.now, 0, text, i)) return true;
        if (i == text.len) return false;
        r.next.clear();
        for (r.now.list[0..r.now.count]) |k| {
            if (r.steps[k].set.isSet(text[i]) and r.reach(&r.next, k + 1, text, i + 1)) return true;
        }
        std.mem.swap(Places, &r.now, &r.next);
    }
    unreachable;
}

/// Goes on from step `k` until a character is needed.  True if all of it was found.
fn reach(r: *const Regex, to: *Places, k: u32, text: []const u8, i: usize) bool {
    if (to.seen[k] == to.round) return false;
    to.seen[k] = to.round;
    return switch (r.steps[k]) {
        .set => {
            to.list[to.count] = k;
            to.count += 1;
            return false;
        },
        .split => |by| r.reach(to, from(k, by[0]), text, i) or r.reach(to, from(k, by[1]), text, i),
        .jump => |by| r.reach(to, from(k, by), text, i),
        .begin => i == 0 and r.reach(to, k + 1, text, i),
        .end => i == text.len and r.reach(to, k + 1, text, i),
        .edge => |wanted| ((i > 0 and isWord(text[i - 1])) != (i < text.len and isWord(text[i]))) == wanted and r.reach(to, k + 1, text, i),
        .found => true,
    };
}

fn from(k: u32, by: i32) u32 {
    return @intCast(@as(i64, k) + by);
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

const Reader = struct {
    arena: Allocator,
    text: []const u8,
    at: usize = 0,
    steps: std.ArrayList(Step) = .empty,
    why: *[]const u8,

    fn fail(r: *Reader, why: []const u8) Error {
        r.why.* = why;
        return error.BadRegex;
    }
    fn add(r: *Reader, s: Step) Error!void {
        return r.insert(r.steps.items.len, s);
    }
    fn insert(r: *Reader, i: usize, s: Step) Error!void {
        if (r.steps.items.len >= most_steps) return r.fail("this repeats too much");
        try r.steps.insert(r.arena, i, s);
    }
    fn peek(r: *const Reader) ?u8 {
        return if (r.at < r.text.len) r.text[r.at] else null;
    }
    fn take(r: *Reader, c: u8) bool {
        if (r.peek() != c) return false;
        r.at += 1;
        return true;
    }

    fn either(r: *Reader) Error!void {
        const begin = r.steps.items.len;
        while (r.peek()) |c| {
            if (c == '|' or c == ')') break;
            try r.repeated();
        }
        if (!r.take('|')) return;
        // split ─► first, jump ─┐
        //    └───► other ◄──────┘ goes on after it
        try r.insert(begin, .{ .split = .{ 1, @intCast(r.steps.items.len - begin + 2) } });
        const jump = r.steps.items.len;
        try r.add(.{ .jump = 0 });
        try r.either();
        r.steps.items[jump].jump = @intCast(r.steps.items.len - jump);
    }

    fn repeated(r: *Reader) Error!void {
        const begin = r.steps.items.len;
        try r.one();
        while (r.peek()) |c| {
            var least: usize = 0;
            var most: ?usize = null;
            switch (c) {
                '*' => {},
                '+' => least = 1,
                '?' => most = 1,
                '{' => {
                    r.at += 1;
                    least = try r.number() orelse return r.fail("a number is missing after {");
                    most = least;
                    if (r.take(',')) most = try r.number();
                    if (r.peek() != '}') return r.fail("a } is missing");
                    if (most) |m| if (m < least) return r.fail("the second number in { } is smaller");
                },
                else => return,
            }
            r.at += 1;
            // Whether it takes much or little makes no difference here.
            _ = r.take('?');
            const part = try r.arena.dupe(Step, r.steps.items[begin..]);
            r.steps.shrinkRetainingCapacity(begin);
            const n: i32 = @intCast(part.len);
            for (0..least) |_| for (part) |s| try r.add(s);
            if (most) |m| {
                for (least..m) |_| {
                    try r.add(.{ .split = .{ 1, n + 1 } });
                    for (part) |s| try r.add(s);
                }
            } else {
                try r.add(.{ .split = .{ 1, n + 2 } });
                for (part) |s| try r.add(s);
                try r.add(.{ .jump = -(n + 1) });
            }
        }
    }

    fn number(r: *Reader) Error!?usize {
        const begin = r.at;
        while (r.peek()) |c| : (r.at += 1) if (!std.ascii.isDigit(c)) break;
        if (r.at == begin) return null;
        const n = std.fmt.parseInt(usize, r.text[begin..r.at], 10) catch most_steps;
        return if (n >= most_steps) r.fail("this repeats too much") else n;
    }

    fn one(r: *Reader) Error!void {
        const c = r.peek().?;
        r.at += 1;
        switch (c) {
            '(' => {
                // Nothing is kept from a group, so all kinds are the same.
                if (r.take('?') and !r.take(':')) return r.fail("(? is not known here");
                try r.either();
                if (!r.take(')')) return r.fail("a ) is missing");
            },
            '[' => try r.add(.{ .set = try r.choice() }),
            '.' => try r.add(.{ .set = .initFull() }),
            '^' => try r.add(.begin),
            '$' => try r.add(.end),
            '*', '+', '?', '{' => return r.fail("nothing stands before the * + ? or {"),
            '\\' => {
                const e = r.peek() orelse return r.fail("something is missing after \\");
                r.at += 1;
                try r.add(switch (e) {
                    'b', 'B' => .{ .edge = e == 'b' },
                    else => .{ .set = try r.escaped(e) },
                });
            },
            else => try r.add(.{ .set = both(c) }),
        }
    }

    fn escaped(r: *Reader, e: u8) Error!Set {
        var s: Set = .initEmpty();
        switch (std.ascii.toLower(e)) {
            'd' => s.setRangeValue(.{ .start = '0', .end = '9' + 1 }, true),
            'w' => for (0..256) |c| s.setValue(c, isWord(@intCast(c))),
            's' => for (std.ascii.whitespace) |c| s.set(c),
            else => return if (std.ascii.isAlphanumeric(e)) r.fail("this letter is not known after \\") else both(e),
        }
        return if (std.ascii.isUpper(e)) s.complement() else s;
    }

    /// What stands in [ ].
    fn choice(r: *Reader) Error!Set {
        const none = r.take('^');
        var s: Set = .initEmpty();
        var first = true;
        while (true) : (first = false) {
            const c = r.peek() orelse return r.fail("a ] is missing");
            r.at += 1;
            if (c == ']' and !first) break;
            if (c == '\\') {
                const e = r.peek() orelse return r.fail("something is missing after \\");
                r.at += 1;
                s.setUnion(try r.escaped(e));
                continue;
            }
            const rest = r.text[r.at..];
            if (rest.len >= 2 and rest[0] == '-' and rest[1] != ']') {
                if (rest[1] < c) return r.fail("the letters in [ ] are in the wrong order");
                r.at += 2;
                for (c..@as(usize, rest[1]) + 1) |x| s.setUnion(both(@intCast(x)));
            } else s.setUnion(both(c));
        }
        return if (none) s.complement() else s;
    }
};

/// The large and the small letter.
fn both(c: u8) Set {
    var s: Set = .initEmpty();
    s.set(std.ascii.toLower(c));
    s.set(std.ascii.toUpper(c));
    return s;
}

fn testOne(pattern: []const u8, text: []const u8) !bool {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    var why: []const u8 = "";
    var r = try init(state.allocator(), pattern, &why);
    const first = r.matches(text);
    // It can be used again.
    try std.testing.expectEqual(first, r.matches(text));
    return first;
}

test "finds names" {
    const name = "u_ball_shift.next_state";
    for ([_][]const u8{
        "",           "state",      "STATE",     "^u_ball.*state$", "shift\\.next",  "u_(ram|ball)", "^(u_ram|u_ball)",
        "l{2}",       "[k-m]{2,}_", "\\bnext",   "[^a-z_.]?next",   "(l+)*_shift",   "x*",           "^\\w+\\.\\w+$",
        "(?:next)_",  "t{0,1}ate$", "ram|state", "ram||x",          "[]n]ext",       "[\\w.]+$",     "^.{23}$",
        "(a|b|l){3}", "s+?hift",    "sh?i?f?t",  "(((next)))",      "u_ball_shift.", "\\Bext",       "n[E]xt",
    }) |p| if (!try testOne(p, name)) {
        std.debug.print("{s} was not found\n", .{p});
        return error.NotFound;
    };
    for ([_][]const u8{
        "^state", "ball$", "l{3}", "\\d", "u_(ram|rom)", "\\bstate", "^.{22}$", "[^\\w.]", "next\\.", "^$", "a^", "$u", "(y|z)+", "^\\w+$",
    }) |p| if (try testOne(p, name)) {
        std.debug.print("{s} was found\n", .{p});
        return error.Found;
    };
    try std.testing.expect(try testOne("^$", ""));
}

test "wrong expressions say why" {
    for ([_][2][]const u8{
        .{ "u_(ram", "a ) is missing" },            .{ "ram)", "a ) without" },   .{ "[a-", "a ] is missing" },
        .{ "*state", "nothing stands" },            .{ "a{2", "a } is missing" }, .{ "a{x}", "a number" },
        .{ "a{3,2}", "is smaller" },                .{ "[z-a]", "wrong order" },  .{ "end\\", "missing after" },
        .{ "\\q", "not known" },                    .{ "a|*", "nothing stands" }, .{ "((a{99}){99}){99}", "too much" },
        .{ "a{99999999999999999999}", "too much" }, .{ "(?=a)", "not known" },
    }) |c| {
        var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer state.deinit();
        var why: []const u8 = "";
        try std.testing.expectError(error.BadRegex, init(state.allocator(), c[0], &why));
        if (std.mem.indexOf(u8, why, c[1]) == null) {
            std.debug.print("{s}: {s}\n", .{ c[0], why });
            return error.WrongReason;
        }
    }
}

test "no expression takes forever" {
    // Others need longer than the age of the universe for this.
    try std.testing.expect(!try testOne("^(a+)+$", "a" ** 5000 ++ "!"));
    try std.testing.expect(!try testOne("(a*)*(a*)*b", "a" ** 5000));
}
