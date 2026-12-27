const std = @import("std");
const xml = @import("xml");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;

const Parse = @import("Parse.zig");
const Render = @import("Render.zig");

pub const max_colors = 32;

pub const ParseError = error{InvalidPbn} || Allocator.Error;

pub const Diagnostics = struct {
    errors: std.ArrayList(Error),
    gpa: Allocator,

    pub const Error = struct {
        type: Type,
        location: xml.Location,

        pub const Type = union(enum) {
            xml: xml.Reader.ErrorCode,
            illegal_content,
            unrecognized_element,
            unrecognized_attribute,
            puzzle_type_unsupported,
            puzzle_too_many_colors,
            puzzle_color_undefined,
            puzzle_missing_clues,
            puzzle_missing_goal,
            color_missing_name,
            color_invalid_char,
            color_invalid_rgb,
            color_duplicate_name,
            color_duplicate_char,
            clues_invalid_type,
            clues_missing_type,
            clues_duplicate,
            clue_invalid_count,
            solution_invalid_type,
            solution_missing_image,
            solution_duplicate_image,
            solution_indeterminate_image,
            image_invalid,
            image_mismatched_dimensions,
        };
    };

    pub fn init(gpa: Allocator) Diagnostics {
        return .{
            .errors = .empty,
            .gpa = gpa,
        };
    }

    pub fn deinit(diag: *Diagnostics) void {
        diag.errors.deinit(diag.gpa);
        diag.* = undefined;
    }

    pub fn addError(diag: *Diagnostics, err: Error.Type, location: xml.Location) Allocator.Error!void {
        try diag.errors.append(diag.gpa, .{ .type = err, .location = location });
    }

    pub fn fatal(diag: *Diagnostics, err: Error.Type, location: xml.Location) ParseError {
        try diag.addError(err, location);
        return error.InvalidPbn;
    }
};

pub const PuzzleSet = struct {
    puzzles: Puzzle.List,
    colors: Color.List,
    clue_lines: ClueLine.List,
    clues: Clue.List,
    solutions: Solution.List,
    images: Cell.List,
    notes: Note.List,
    strings: std.ArrayList(u8),
    gpa: Allocator,

    pub fn deinit(ps: *PuzzleSet) void {
        ps.puzzles.deinit(ps.gpa);
        ps.colors.deinit(ps.gpa);
        ps.clue_lines.deinit(ps.gpa);
        ps.clues.deinit(ps.gpa);
        ps.solutions.deinit(ps.gpa);
        ps.images.deinit(ps.gpa);
        ps.notes.deinit(ps.gpa);
        ps.strings.deinit(ps.gpa);
        ps.* = undefined;
    }

    pub fn source(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].source) orelse
            ps.optionalString(ps.puzzles.items[0].source);
    }

    pub fn id(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].id);
    }

    pub fn title(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].title);
    }

    pub fn author(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].author) orelse
            ps.optionalString(ps.puzzles.items[0].author);
    }

    pub fn authorId(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].author_id) orelse
            ps.optionalString(ps.puzzles.items[0].author_id);
    }

    pub fn copyright(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].copyright) orelse
            ps.optionalString(ps.puzzles.items[0].copyright);
    }

    pub fn description(ps: PuzzleSet, puzzle: Puzzle.Index) ?[:0]const u8 {
        return ps.optionalString(ps.puzzles.items[@backingInt(puzzle)].description);
    }

    pub fn colorCount(ps: PuzzleSet, puzzle: Puzzle.Index) usize {
        return ps.puzzles.items[@backingInt(puzzle)].colors.len;
    }

    pub fn colorMask(ps: PuzzleSet, puzzle: Puzzle.Index) Cell {
        return @fromBackingInt(@intCast((@as(u32, 1) << @intCast(ps.colorCount(puzzle))) - 1));
    }

    pub fn color(ps: PuzzleSet, puzzle: Puzzle.Index, index: Color.Index) Color {
        return ps.data(ps.puzzles.items[@backingInt(puzzle)].colors, index);
    }

    pub fn rowCount(ps: PuzzleSet, puzzle: Puzzle.Index) usize {
        return ps.puzzles.items[@backingInt(puzzle)].row_clues.len;
    }

    pub fn rowClueCount(ps: PuzzleSet, puzzle: Puzzle.Index, row: ClueLine.Index) usize {
        const line = ps.data(ps.puzzles.items[@backingInt(puzzle)].row_clues, row);
        return line.clues.len;
    }

    pub fn rowClue(ps: PuzzleSet, puzzle: Puzzle.Index, row: ClueLine.Index, n: Clue.Index) Clue {
        const line = ps.data(ps.puzzles.items[@backingInt(puzzle)].row_clues, row);
        return ps.data(line.clues, n);
    }

    pub fn columnCount(ps: PuzzleSet, puzzle: Puzzle.Index) usize {
        return ps.puzzles.items[@backingInt(puzzle)].column_clues.len;
    }

    pub fn columnClueCount(ps: PuzzleSet, puzzle: Puzzle.Index, column: ClueLine.Index) usize {
        const line = ps.data(ps.puzzles.items[@backingInt(puzzle)].column_clues, column);
        return line.clues.len;
    }

    pub fn columnClue(ps: PuzzleSet, puzzle: Puzzle.Index, column: ClueLine.Index, n: Clue.Index) Clue {
        const line = ps.data(ps.puzzles.items[@backingInt(puzzle)].column_clues, column);
        return ps.data(line.clues, n);
    }

    pub fn getOrAddSavedSolution(ps: *PuzzleSet, puzzle: Puzzle.Index) Allocator.Error!Solution.Index {
        const p = &ps.puzzles.items[@backingInt(puzzle)];
        if (p.saved_solutions.len == 0) {
            const n_rows = p.row_clues.len;
            const n_columns = p.column_clues.len;
            const image_index: Cell.Index = @fromBackingInt(@intCast(ps.images.items.len));
            @memset(try ps.images.addManyAsSlice(ps.gpa, n_rows * n_columns), ps.colorMask(puzzle));

            const new_solutions_base: u32 = @intCast(ps.solutions.items.len);
            try ps.solutions.append(ps.gpa, .{
                .id = .empty,
                .image = image_index,
                .notes = .empty,
            });
            p.saved_solutions = .{ .base = new_solutions_base, .len = 1 };
        }
        return @fromBackingInt(@intCast(0));
    }

    pub fn savedSolutionImage(ps: PuzzleSet, puzzle: Puzzle.Index, solution: Solution.Index) Image {
        const p = &ps.puzzles.items[@backingInt(puzzle)];
        return .{
            .puzzle = puzzle,
            .index = ps.data(p.saved_solutions, solution).image,
            .rows = p.row_clues.len,
            .columns = p.column_clues.len,
        };
    }

    pub fn imageGet(ps: PuzzleSet, image: Image, row: usize, column: usize) Cell {
        return ps.images.items[@backingInt(image.cellIndex(row, column))];
    }

    pub fn imageSet(ps: *PuzzleSet, image: Image, row: usize, column: usize, cell: Cell) void {
        ps.images.items[@backingInt(image.cellIndex(row, column))] = @fromBackingInt(@intCast(@backingInt(cell) & @backingInt(ps.colorMask(image.puzzle))));
    }

    pub fn imageClear(ps: *PuzzleSet, image: Image) void {
        @memset(ps.images.items[@backingInt(image.index)..][0 .. image.rows * image.columns], ps.colorMask(image.puzzle));
    }

    pub fn imageSolved(ps: PuzzleSet, image: Image) bool {
        for (0..image.rows) |row| {
            if (!ps.imageLineSolved(image, .row, @fromBackingInt(@intCast(row)))) return false;
        }
        for (0..image.columns) |column| {
            if (!ps.imageLineSolved(image, .column, @fromBackingInt(@intCast(column)))) return false;
        }
        return true;
    }

    const LineDirection = enum { row, column };

    fn imageLineSolved(ps: PuzzleSet, image: Image, dir: LineDirection, line: ClueLine.Index) bool {
        const p = ps.puzzles.items[@backingInt(image.puzzle)];
        const clues, const cross_len = switch (dir) {
            .row => .{ ps.data(p.row_clues, line).clues, image.columns },
            .column => .{ ps.data(p.column_clues, line).clues, image.rows },
        };

        var run_color: Color.Index = .background;
        var run_len: usize = 0;
        var current_clue: usize = 0;
        for (0..cross_len) |n| {
            const cell_index = imageLineIndex(image, dir, line, @fromBackingInt(@intCast(n)));
            const cell = ps.images.items[@backingInt(cell_index)];
            const cell_color: Color.Index = if (cell.colorCount() == 1) cell.onlyColor() else .background;
            if (cell_color != run_color) {
                if (run_color != .background) {
                    if (current_clue == clues.len) return false;
                    const clue = ps.data(clues, @fromBackingInt(@intCast(current_clue)));
                    if (!clue.matches(run_color, run_len)) return false;
                    current_clue += 1;
                }
                run_color = cell_color;
                run_len = 0;
            }
            run_len += 1;
        }
        if (run_len > 0 and run_color != .background) {
            if (current_clue == clues.len) return false;
            const clue = ps.data(clues, @fromBackingInt(@intCast(current_clue)));
            if (!clue.matches(run_color, run_len)) return false;
            current_clue += 1;
        }
        return current_clue == clues.len;
    }

    fn imageLineIndex(image: Image, dir: LineDirection, line: ClueLine.Index, n: Clue.Index) Cell.Index {
        return switch (dir) {
            .row => image.cellIndex(@backingInt(line), @backingInt(n)),
            .column => image.cellIndex(@backingInt(n), @backingInt(line)),
        };
    }

    pub fn parse(gpa: Allocator, pbn_xml: []const u8, diag: *Diagnostics) ParseError!PuzzleSet {
        var static_reader: xml.Reader.Static = .init(gpa, pbn_xml, .{
            // The PBN format does not use namespaces.
            .namespace_aware = false,
        });
        defer static_reader.deinit();
        const reader = &static_reader.interface;
        var puzzle_set = parseXml(gpa, reader, diag) catch |err| switch (err) {
            error.MalformedXml => return diag.fatal(.{ .xml = reader.errorCode() }, reader.errorLocation()),
            error.ReadFailed => unreachable,
            else => |other| return other,
        };
        errdefer puzzle_set.deinit();
        if (diag.errors.items.len > 0) return error.InvalidPbn;
        return puzzle_set;
    }

    pub fn parseReader(gpa: Allocator, pbn_xml: *Io.Reader, diag: *Diagnostics) (ParseError || Io.Reader.Error)!PuzzleSet {
        var streaming_reader: xml.Reader.Streaming = .init(gpa, pbn_xml, .{
            // The PBN format does not use namespaces.
            .namespace_aware = false,
        });
        defer streaming_reader.deinit();
        const reader = &streaming_reader.interface;
        var puzzle_set = parseXml(gpa, reader, diag) catch |err| switch (err) {
            error.MalformedXml => return diag.fatal(.{ .xml = reader.errorCode() }, reader.errorLocation()),
            else => |other| return other,
        };
        errdefer puzzle_set.deinit();
        if (diag.errors.items.len > 0) return error.InvalidPbn;
        return puzzle_set;
    }

    fn parseXml(gpa: Allocator, reader: *xml.Reader, diag: *Diagnostics) (ParseError || xml.Reader.ReadError)!PuzzleSet {
        var ps: PuzzleSet = .{
            .puzzles = .empty,
            .colors = .empty,
            .clue_lines = .empty,
            .clues = .empty,
            .solutions = .empty,
            .images = .empty,
            .notes = .empty,
            .strings = .empty,
            .gpa = gpa,
        };
        errdefer ps.deinit();
        const p: Parse = try .init(&ps, reader, diag);
        try p.parse();
        return ps;
    }

    pub fn render(ps: PuzzleSet, gpa: Allocator, writer: *Io.Writer) (Allocator.Error || Io.Writer.Error)!void {
        var xml_writer: xml.Writer = .init(gpa, writer, .{
            .indent = "  ",
            .namespace_aware = false,
        });
        defer xml_writer.deinit();
        try ps.renderXml(&xml_writer);
    }

    fn renderXml(ps: PuzzleSet, writer: *xml.Writer) xml.Writer.WriteError!void {
        const r: Render = .init(ps, writer);
        try r.render();
    }

    pub fn data(ps: PuzzleSet, slice: anytype, index: @TypeOf(slice).Index) @TypeOf(slice).Data {
        return ps.dataSlice(slice)[@backingInt(index)];
    }

    pub fn dataSlice(ps: PuzzleSet, slice: anytype) []@TypeOf(slice).Data {
        const list = switch (@TypeOf(slice).Data) {
            Color => ps.colors,
            ClueLine => ps.clue_lines,
            Clue => ps.clues,
            Solution => ps.solutions,
            Cell => ps.images,
            Note => ps.notes,
            else => comptime unreachable, // invalid data slice type
        };
        return list.items[slice.base..][0..slice.len];
    }

    pub fn addDataSlice(ps: *PuzzleSet, comptime T: type, items: []const T) Allocator.Error!DataSlice(T) {
        const list = switch (T) {
            Color => &ps.colors,
            ClueLine => &ps.clue_lines,
            Clue => &ps.clues,
            Solution => &ps.solutions,
            Cell => &ps.images,
            Note => &ps.notes,
            else => comptime unreachable, // invalid data slice type
        };
        const base: u32 = @intCast(list.items.len);
        try list.appendSlice(ps.gpa, items);
        return .{ .base = base, .len = @intCast(items.len) };
    }

    pub fn string(ps: PuzzleSet, s: StringIndex) [:0]const u8 {
        const ptr: [*:0]const u8 = @ptrCast(ps.strings.items[@backingInt(s)..].ptr);
        return std.mem.span(ptr);
    }

    pub fn optionalString(ps: PuzzleSet, s: StringIndex) ?[:0]const u8 {
        const value = ps.string(s);
        return if (value.len != 0) value else null;
    }

    pub fn addString(ps: *PuzzleSet, s: []const u8) !StringIndex {
        const index: StringIndex = @fromBackingInt(@intCast(ps.strings.items.len));
        try ps.strings.ensureUnusedCapacity(ps.gpa, s.len + 1);
        ps.strings.appendSliceAssumeCapacity(s);
        ps.strings.appendAssumeCapacity(0);
        return index;
    }
};

pub const Puzzle = struct {
    source: StringIndex,
    id: StringIndex,
    title: StringIndex,
    author: StringIndex,
    author_id: StringIndex,
    copyright: StringIndex,
    description: StringIndex,
    colors: DataSlice(Color),
    row_clues: DataSlice(ClueLine),
    column_clues: DataSlice(ClueLine),
    goals: DataSlice(Solution),
    solved_solutions: DataSlice(Solution),
    saved_solutions: DataSlice(Solution),
    notes: DataSlice(Note),

    pub const Index = enum(u32) {
        root = 0,
        _,
    };

    pub const List = std.ArrayList(Puzzle);
};

pub const Color = struct {
    name: StringIndex,
    desc: packed struct(u32) {
        char: u8,
        r: u8,
        g: u8,
        b: u8,
    },

    pub const Index = enum(u5) {
        background = 0,
        default = 1,
        _,
    };

    pub const List = std.ArrayList(Color);

    pub fn rgb(color: Color) struct { u8, u8, u8 } {
        return .{ color.desc.r, color.desc.g, color.desc.b };
    }

    pub fn rgbFloat(color: Color) struct { f32, f32, f32 } {
        return .{
            @as(f32, @floatFromInt(color.desc.r)) / 255.0,
            @as(f32, @floatFromInt(color.desc.g)) / 255.0,
            @as(f32, @floatFromInt(color.desc.b)) / 255.0,
        };
    }
};

pub const ClueLine = struct {
    clues: DataSlice(Clue),

    pub const Index = enum(u32) { _ };

    pub const List = std.ArrayList(ClueLine);
};

pub const Clue = packed struct(u32) {
    color: Color.Index,
    count: Count,

    pub const Type = enum {
        rows,
        columns,
    };

    pub const Count = enum(u27) {
        unknown = 0,
        _,
    };

    pub const Index = enum(u32) { _ };

    pub const List = std.ArrayList(Clue);

    fn matches(clue: Clue, color: Color.Index, count: usize) bool {
        return color == clue.color and (clue.count == .unknown or @backingInt(clue.count) == count);
    }
};

pub const Solution = struct {
    id: StringIndex,
    image: Cell.Index,
    notes: DataSlice(Note),

    pub const Type = enum {
        goal,
        solution,
        saved,
    };

    pub const Index = enum(u32) { _ };

    pub const List = std.ArrayList(Solution);
};

pub const Image = struct {
    puzzle: Puzzle.Index,
    index: Cell.Index,
    rows: usize,
    columns: usize,

    pub fn cellIndex(image: Image, row: usize, column: usize) Cell.Index {
        assert(row < image.rows and column < image.columns);
        return @fromBackingInt(@intCast(@backingInt(image.index) + image.columns * row + column));
    }
};

pub const Cell = enum(u32) {
    _,

    pub const Index = enum(u32) { _ };

    pub const List = std.ArrayList(Cell);

    pub fn only(color: Color.Index) Cell {
        return @fromBackingInt(@intCast(@as(u32, 1) << @backingInt(color)));
    }

    pub fn colorCount(cell: Cell) u6 {
        return @popCount(@backingInt(cell));
    }

    pub fn iterator(cell: Cell) Iterator {
        return .{ .remaining = @backingInt(cell) };
    }

    pub fn onlyColor(cell: Cell) Color.Index {
        var iter = cell.iterator();
        const color = iter.next().?;
        assert(iter.next() == null);
        return color;
    }

    pub const Iterator = struct {
        remaining: u32,

        pub fn next(iter: *Iterator) ?Color.Index {
            const trailing_zeros = @ctz(iter.remaining);
            if (trailing_zeros == 32) return null;
            // iter.remaining >>= @intCast(trailing_zeros + 1) would be illegal
            // if trailing_zeros == 31. It is simplest just to first shift out
            // the trailing zeros (which we know to be possible) and then shift
            // out the trailing 1 which we're considering in this iteration.
            iter.remaining >>= @intCast(trailing_zeros);
            iter.remaining >>= 1;
            return @fromBackingInt(@intCast(trailing_zeros));
        }
    };
};

pub const Note = struct {
    text: StringIndex,

    pub const Index = enum(u32) { _ };

    pub const List = std.ArrayList(Note);
};

pub fn DataSlice(comptime T: type) type {
    return struct {
        base: u32,
        len: u32,

        pub const Index = T.Index;
        pub const Data = T;

        pub const empty: @This() = .{ .base = undefined, .len = 0 };
    };
}

pub const StringIndex = enum(u32) {
    empty = 0,
    _,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) return error.InvalidArgs; // usage: libpbn puzzle.pbn

    const raw = try Io.Dir.cwd().readFileAlloc(io, args[1], gpa, .limited(4 * 1024 * 1024));
    defer gpa.free(raw);
    var diag: Diagnostics = .init(gpa);
    defer diag.deinit();
    var ps = try PuzzleSet.parse(gpa, raw, &diag);
    defer ps.deinit();

    var stdout_buf: [1024]u8 = undefined;
    var stdout_writer = Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_writer.interface;
    try ps.render(gpa, stdout);
    try stdout.flush();
}

test "parse and render - simple puzzle" {
    try testParseAndRender(
        \\<puzzleset>
        \\  <title>Test puzzle set</title>
        \\  <author>Ian Johnson</author>
        \\  <copyright>Public domain</copyright>
        \\  <puzzle>
        \\    <title>Test puzzle</title>
        \\    <clues type="rows">
        \\      <line><count>1</count></line>
        \\      <line><count color="black">2</count></line>
        \\    </clues>
        \\    <clues type="columns">
        \\      <line><count>2</count></line>
        \\      <line><count>1</count></line>
        \\    </clues>
        \\    <solution type="goal">
        \\      <image>| X . | | [X] X |</image>
        \\    </solution>
        \\    <solution type="saved">
        \\      <image>| [X.]? | | XX |</image>
        \\    </solution>
        \\  </puzzle>
        \\</puzzleset>
    ,
        \\<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        \\<puzzleset>
        \\  <title>Test puzzle set</title>
        \\  <author>Ian Johnson</author>
        \\  <copyright>Public domain</copyright>
        \\  <puzzle>
        \\    <title>Test puzzle</title>
        \\    <color name="white" char=".">FFFFFF</color>
        \\    <color name="black" char="X">000000</color>
        \\    <clues type="rows">
        \\      <line>
        \\        <count>1</count>
        \\      </line>
        \\      <line>
        \\        <count>2</count>
        \\      </line>
        \\    </clues>
        \\    <clues type="columns">
        \\      <line>
        \\        <count>2</count>
        \\      </line>
        \\      <line>
        \\        <count>1</count>
        \\      </line>
        \\    </clues>
        \\    <solution>
        \\      <image>
        \\|X.|
        \\|XX|
        \\</image>
        \\    </solution>
        \\    <solution type="saved">
        \\      <image>
        \\|??|
        \\|XX|
        \\</image>
        \\    </solution>
        \\  </puzzle>
        \\</puzzleset>
        \\
    );
}

test "parse and render - simple puzzle with no explicit clues" {
    try testParseAndRender(
        \\<puzzleset>
        \\  <title>Test puzzle set</title>
        \\  <author>Ian Johnson</author>
        \\  <copyright>Public domain</copyright>
        \\  <puzzle>
        \\    <title>Test puzzle</title>
        \\    <solution type="goal">
        \\      <image>| X . | | [X] X |</image>
        \\    </solution>
        \\    <solution type="saved">
        \\      <image>| [X.]? | | XX |</image>
        \\    </solution>
        \\  </puzzle>
        \\</puzzleset>
    ,
        \\<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        \\<puzzleset>
        \\  <title>Test puzzle set</title>
        \\  <author>Ian Johnson</author>
        \\  <copyright>Public domain</copyright>
        \\  <puzzle>
        \\    <title>Test puzzle</title>
        \\    <color name="white" char=".">FFFFFF</color>
        \\    <color name="black" char="X">000000</color>
        \\    <clues type="rows">
        \\      <line>
        \\        <count>1</count>
        \\      </line>
        \\      <line>
        \\        <count>2</count>
        \\      </line>
        \\    </clues>
        \\    <clues type="columns">
        \\      <line>
        \\        <count>2</count>
        \\      </line>
        \\      <line>
        \\        <count>1</count>
        \\      </line>
        \\    </clues>
        \\    <solution>
        \\      <image>
        \\|X.|
        \\|XX|
        \\</image>
        \\    </solution>
        \\    <solution type="saved">
        \\      <image>
        \\|??|
        \\|XX|
        \\</image>
        \\    </solution>
        \\  </puzzle>
        \\</puzzleset>
        \\
    );
}

test "PuzzleSet.imageSolved" {
    const gpa = std.testing.allocator;

    var diag: Diagnostics = .init(gpa);
    defer diag.deinit();
    var ps = PuzzleSet.parse(
        gpa,
        \\<puzzleset>
        \\  <title>Test puzzle set</title>
        \\  <author>Ian Johnson</author>
        \\  <copyright>Public domain</copyright>
        \\  <puzzle>
        \\    <title>imageSolved test puzzle</title>
        \\    <color name="red" char="R">FF0000</color>
        \\    <clues type="rows">
        \\      <line>
        \\        <count>1</count>
        \\        <count color="red">1</count>
        \\      </line>
        \\      <line>
        \\        <count>1</count>
        \\      </line>
        \\      <line>
        \\        <count color="red">2</count>
        \\      </line>
        \\      <line></line>
        \\    </clues>
        \\    <clues type="columns">
        \\      <line>
        \\        <count>1</count>
        \\        <count color="red">1</count>
        \\      </line>
        \\      <line>
        \\        <count>1</count>
        \\        <count color="red">1</count>
        \\      </line>
        \\      <line>
        \\        <count color="red">1</count>
        \\      </line>
        \\    </clues>
        \\  </puzzle>
        \\</puzzleset>
    ,
        &diag,
    ) catch |err| switch (err) {
        error.InvalidPbn => {
            for (diag.errors.items) |e| {
                std.debug.print("unexpected error: {}\n", .{e});
            }
            return error.InvalidPbn;
        },
        else => |other| return other,
    };
    defer ps.deinit();
    try std.testing.expectEqual(0, diag.errors.items.len);

    const puzzle: Puzzle.Index = @fromBackingInt(1);
    const solution = try ps.getOrAddSavedSolution(puzzle);
    const image = ps.savedSolutionImage(puzzle, solution);

    var red: ?Color.Index = null;
    for (0..ps.colorCount(puzzle)) |i| {
        const color = ps.color(puzzle, @fromBackingInt(@intCast(i)));
        if (std.mem.eql(u8, ps.string(color.name), "red")) {
            red = @fromBackingInt(@intCast(i));
        }
    }
    const red_index = red orelse return error.TestUnexpectedResult;

    const background: Cell = Cell.only(.background);
    const black: Cell = Cell.only(.default);
    const red_cell: Cell = Cell.only(red_index);
    const ambiguous: Cell = @fromBackingInt((@as(u32, 1) << @backingInt(Color.Index.default)) | (@as(u32, 1) << @backingInt(red_index)));

    const Case = struct {
        name: []const u8,
        cells: []const Cell,
        expected: bool,
    };
    const cases = [_]Case{
        .{
            .name = "solved",
            .cells = &.{ black, background, red_cell, background, black, background, red_cell, red_cell, background, background, background, background },
            .expected = true,
        },
        .{
            .name = "missing black in row 0",
            .cells = &.{ background, background, red_cell, background, black, background, red_cell, red_cell, background, background, background, background },
            .expected = false,
        },
        .{
            .name = "extra black in row 0",
            .cells = &.{ black, black, red_cell, background, black, background, red_cell, red_cell, background, background, background, background },
            .expected = false,
        },
        .{
            .name = "black moved to another column in row 1",
            .cells = &.{ black, background, red_cell, black, background, background, red_cell, red_cell, background, background, background, background },
            .expected = false,
        },
        .{
            .name = "wrong color in row 2",
            .cells = &.{ black, background, red_cell, background, black, background, black, red_cell, background, background, background, background },
            .expected = false,
        },
        .{
            .name = "split red run in row 2",
            .cells = &.{ black, background, red_cell, background, black, background, red_cell, background, red_cell, background, background, background },
            .expected = false,
        },
        .{
            .name = "ambiguous cell in row 1",
            .cells = &.{ black, background, red_cell, background, ambiguous, background, red_cell, red_cell, background, background, background, background },
            .expected = false,
        },
        .{
            .name = "all background",
            .cells = &.{ background, background, background, background, background, background, background, background, background, background, background, background },
            .expected = false,
        },
        .{
            .name = "filled cell in clue-less row 3",
            .cells = &.{ black, background, red_cell, background, black, background, red_cell, red_cell, background, black, background, background },
            .expected = false,
        },
    };
    for (cases) |case| {
        setImage(&ps, image, case.cells);
        const solved = ps.imageSolved(image);
        if (solved != case.expected) {
            std.debug.print("imageSolved({s}) = {}, expected {}\n", .{ case.name, solved, case.expected });
            return error.TestUnexpectedResult;
        }
    }
}

fn setImage(ps: *PuzzleSet, image: Image, cells: []const Cell) void {
    assert(cells.len == image.rows * image.columns);
    for (cells, 0..) |cell, i| {
        ps.imageSet(image, i / image.columns, i % image.columns, cell);
    }
}

fn testParseAndRender(input: []const u8, expected_output: []const u8) !void {
    const gpa = std.testing.allocator;

    var diag: Diagnostics = .init(gpa);
    defer diag.deinit();
    var ps = PuzzleSet.parse(gpa, input, &diag) catch |err| switch (err) {
        error.InvalidPbn => {
            for (diag.errors.items) |e| {
                std.debug.print("unexpected error: {}\n", .{e});
            }
            return error.InvalidPbn;
        },
        else => |other| return other,
    };
    defer ps.deinit();
    try std.testing.expectEqual(0, diag.errors.items.len);

    var output: Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try ps.render(gpa, &output.writer);
    try std.testing.expectEqualStrings(expected_output, output.written());
}
