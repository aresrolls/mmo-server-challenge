namespace rules;
import std;
import math;
import os;

let WORLD_SIZE = 10000.0;
let STEP_PER_TICK = 5.0;
let DIRECTION_EPSILON = 0.000001;
let TICKS_PER_SECOND = 20;

let CELL_SIZE = 25.0;
let GRID = 400;
let GRID_LAST = 399;
let CELL_COUNT = 160000;
let LAYER_COUNT = 4;
let ALL_LAYERS = 0xF;
let SPAWN_LAYER = 0;

let HOTSPOT_PERIOD_TICKS = 1200;
let HOTSPOT_RADIUS = 200.0;
let HOTSPOT_MARGIN = 500.0;
let HOTSPOT_SPAN = 9000.0;
let HOTSPOT_JUMP = 3000.0;
let HOTSPOT_TRIES = 1000;
let FULL_TURN = 6.283185307179586;

let USE_COOLDOWN_TICKS = 20;
let USE_REPLY_TICKS = 2;
let OUTCOME_COUNT = 6;
let OUTCOME_WEIGHT_TOTAL = 1000;
let OUTCOME_WEIGHTS: u64[6] = [600, 250, 100, 40, 9, 1];
let OUTCOME_REWARDS: u64[6] = [1, 5, 25, 100, 1000, 10000];

let REJECT_NONE = 0;
let REJECT_USE_TOO_SOON = 15;
let REJECT_LAYER_NOT_ALLOWED = 16;
let REJECT_LAYER_LOCKED = 17;

let SPAWN_TRIES = 4096;
let SPAWN_CLEARANCE = 600.0;

let SPLITMIX_INCREMENT = 0x9E3779B97F4A7C15;
let SPLITMIX_FIRST_MULTIPLIER = 0xBF58476D1CE4E5B9;
let SPLITMIX_SECOND_MULTIPLIER = 0x94D049BB133111EB;
let UNIT_OF_53_BITS = 1.0 / 9007199254740992.0;
let UNIT_OF_24_BITS = 1.0 / 16777216.0;

struct SplitMix { state: u64 }

inline fn next_u64(generator: SplitMix&) -> u64 {
    generator.state = generator.state + SPLITMIX_INCREMENT;
    var z = generator.state;
    z = (z ^ (z >> 30)) * SPLITMIX_FIRST_MULTIPLIER;
    z = (z ^ (z >> 27)) * SPLITMIX_SECOND_MULTIPLIER;
    return z ^ (z >> 31);
}

fn draw(generator: SplitMix&) -> f64 {
    let mantissa: f64 = next_u64(generator) >> 11;
    return mantissa * UNIT_OF_53_BITS;
}

fn worker_generator(seed: u64, worker: u64) -> SplitMix {
    var mixer = SplitMix { seed ^ ((worker + 1) * SPLITMIX_SECOND_MULTIPLIER) };
    next_u64(mixer);
    return SplitMix { next_u64(mixer) };
}

enum TerrainFault { None, BadHeader, EmptyLineInside, WrongRowCount, WrongRowLength, BadDigit, Unreadable }

struct Terrain {
    cells: u8[CELL_COUNT],
    free: u8,
    hot: u8,
    open: bool,
}

fn make_open(terrain: Terrain&) {
    for &cell in terrain.cells { cell = 1; }
    terrain.free = ALL_LAYERS;
    terrain.hot = ALL_LAYERS;
    terrain.open = true;
}

fn hex_digit(byte: u8) -> i64 {
    match byte {
        '0'..':' => byte - '0',
        'a'..'g' => byte - 'a' + 10,
        'A'..'G' => byte - 'A' + 10,
        _ => -1,
    }
}

fn is_space(byte: u8) -> bool { byte == ' ' || (byte >= 0x09 && byte <= 0x0D) }

fn header_mask(word: const u8[:]) -> i64 {
    let digits = if word.len > 0 && word[0] == '+' { word[1..] } else { word };
    guard digits.len > 0 else { return -1; }
    var value = 0;
    for byte in digits {
        let digit = hex_digit(byte);
        guard digit >= 0 else { return -1; }
        value = value * 16 + digit;
        guard value <= 255 else { return -1; }
    }
    guard value >= 1 && value <= ALL_LAYERS else { return -1; }
    return value;
}

fn next_word(line: const u8[:], from: i64) -> i64, i64 {
    var start = from;
    while start < line.len && is_space(line[start]) { start += 1; }
    var end = start;
    while end < line.len && !is_space(line[end]) { end += 1; }
    return start, end;
}

let HEADER_ABSENT = 0;
let HEADER_FREE = 1;
let HEADER_HOTSPOT = 2;
let HEADER_BROKEN = 3;

fn header_line(line: const u8[:]) -> i64, u8 {
    let key_start, key_end = next_word(line, 0);
    let value_start, value_end = next_word(line, key_end);
    let extra_start, extra_end = next_word(line, value_end);
    guard key_end > key_start && value_end > value_start && extra_end == extra_start else { return HEADER_ABSENT, 0; }
    let key = line[key_start..key_end];
    let kind = if key == "free" { HEADER_FREE } else if key == "hotspot" { HEADER_HOTSPOT } else { HEADER_ABSENT };
    guard kind != HEADER_ABSENT else { return HEADER_ABSENT, 0; }
    let mask = header_mask(line[value_start..value_end]);
    guard mask > 0 else { return HEADER_BROKEN, 0; }
    return kind, mask as! u8;
}

fn parse_terrain(terrain: Terrain&, text: const u8[:]) -> TerrainFault {
    var free: u8 = ALL_LAYERS;
    var hot: u8 = 0;
    var in_header = true;
    var empty_lines_pending = false;
    var row = 0;
    var open = true;
    var at = 0;
    while at < text.len {
        var end = at;
        while end < text.len && text[end] != '\n' { end += 1; }
        var line_end = end;
        while line_end > at && text[line_end - 1] == '\r' { line_end -= 1; }
        let line = text[at..line_end];
        at = end + 1;
        if line.len == 0 {
            empty_lines_pending = true;
            continue;
        }
        guard !empty_lines_pending else { return TerrainFault.EmptyLineInside; }
        if in_header {
            let kind, mask = header_line(line);
            guard kind != HEADER_BROKEN else { return TerrainFault.BadHeader; }
            if kind == HEADER_FREE {
                free = mask;
                continue;
            }
            if kind == HEADER_HOTSPOT {
                hot = mask;
                continue;
            }
            in_header = false;
        }
        guard row < GRID else { return TerrainFault.WrongRowCount; }
        guard line.len == GRID else { return TerrainFault.WrongRowLength; }
        let base = row * GRID;
        for column in GRID {
            let digit = hex_digit(line[column]);
            guard digit >= 0 else { return TerrainFault.BadDigit; }
            terrain.cells[base + column] = digit as! u8;
            if digit != 1 { open = false; }
        }
        row += 1;
    }
    guard row == GRID else { return TerrainFault.WrongRowCount; }
    terrain.free = free;
    terrain.hot = if hot != 0 { hot } else { free };
    terrain.open = open;
    return TerrainFault.None;
}

fn load_terrain(terrain: Terrain&, path: const u8[:]) -> TerrainFault {
    if path.len == 0 || !file_exists(path) {
        make_open(terrain);
        return TerrainFault.None;
    }
    var text: u8[>..] = [];
    guard read_file(path, text) else { return TerrainFault.Unreadable; }
    return parse_terrain(terrain, text);
}

inline fn cell_axis(position: f32) -> i64 {
    let scaled = floor(position / CELL_SIZE);
    if scaled >= GRID_LAST { GRID_LAST } else if scaled > 0.0 { scaled as! i64 } else { 0 }
}

inline fn cell_of(x: f32, y: f32) -> i64 { cell_axis(y) * GRID + cell_axis(x) }

inline fn cell_mask(terrain: Terrain&, cell: i64) -> u8 { terrain.cells[cell] }

inline fn mask_allows(mask: u8, layer: u8) -> bool { layer < LAYER_COUNT && (mask >> layer) & 1 == 1 }

inline fn allowed(terrain: Terrain&, cell: i64, layer: u8) -> bool { mask_allows(terrain.cells[cell], layer) }

inline fn allowed_at(terrain: Terrain&, x: f32, y: f32, layer: u8) -> bool {
    mask_allows(terrain.cells[cell_of(x, y)], layer)
}

fn is_free(terrain: Terrain&, layer: u8) -> bool { mask_allows(terrain.free, layer) }

fn cell_centre(cell: i64) -> f32, f32 {
    let column: f32 = cell % GRID;
    let row: f32 = cell / GRID;
    return (column + 0.5) * CELL_SIZE, (row + 0.5) * CELL_SIZE;
}

fn layer_request(terrain: Terrain&, x: f32, y: f32, wanted: u8, unlocked: u8) -> u8 {
    guard allowed_at(terrain, x, y, wanted) else { return REJECT_LAYER_NOT_ALLOWED; }
    guard mask_allows(terrain.free | unlocked, wanted) else { return REJECT_LAYER_LOCKED; }
    return REJECT_NONE;
}

fn unit_direction(dx: f32, dy: f32) -> f32, f32 {
    let length = sqrt(dx * dx + dy * dy);
    if length > DIRECTION_EPSILON && is_finite(length) { return dx / length, dy / length; }
    return 0.0, 0.0;
}

inline fn clamp_to_world(position: f32) -> f32 {
    if position < 0.0 { 0.0 } else if position > WORLD_SIZE { WORLD_SIZE } else { position }
}

inline fn step_open(x: f32, y: f32, ux: f32, uy: f32) -> f32, f32 {
    return clamp_to_world(x + ux * STEP_PER_TICK), clamp_to_world(y + uy * STEP_PER_TICK);
}

fn step_terrain(terrain: Terrain&, x: f32, y: f32, ux: f32, uy: f32, layer: u8) -> f32, f32 {
    let target_x = clamp_to_world(x + ux * STEP_PER_TICK);
    let target_y = clamp_to_world(y + uy * STEP_PER_TICK);
    if allowed_at(terrain, target_x, target_y, layer) { return target_x, target_y; }
    if ux != 0.0 && allowed_at(terrain, target_x, y, layer) { return target_x, y; }
    if uy != 0.0 && allowed_at(terrain, x, target_y, layer) { return x, target_y; }
    return x, y;
}

inline fn step(terrain: Terrain&, x: f32, y: f32, ux: f32, uy: f32, layer: u8) -> f32, f32 {
    if terrain.open { return step_open(x, y, ux, uy); }
    return step_terrain(terrain, x, y, ux, uy, layer);
}

struct Hotspot {
    generator: SplitMix,
    period: u64,
    x: f64,
    y: f64,
}

fn hot_axis(position: f64) -> i64 {
    let scaled = floor(position / CELL_SIZE);
    if scaled >= GRID_LAST { GRID_LAST } else if scaled > 0.0 { scaled as! i64 } else { 0 }
}

fn is_hot(terrain: Terrain&, cell: i64) -> bool { terrain.cells[cell] & terrain.hot != 0 }

fn hot_at(terrain: Terrain&, x: f64, y: f64) -> bool { is_hot(terrain, hot_axis(y) * GRID + hot_axis(x)) }

fn snap_hotspot(terrain: Terrain&, x: f64, y: f64) -> f64, f64 {
    let column0 = hot_axis(x);
    let row0 = hot_axis(y);
    if is_hot(terrain, row0 * GRID + column0) { return x, y; }
    var best_distance = 0.0;
    var best_cell = -1;
    for ring in 1..GRID {
        if best_cell >= 0 && (ring - 0.5) * CELL_SIZE > best_distance { break; }
        for row in max(row0 - ring, 0)..min(row0 + ring, GRID_LAST) + 1 {
            for column in max(column0 - ring, 0)..min(column0 + ring, GRID_LAST) + 1 {
                if abs(row - row0) != ring && abs(column - column0) != ring { continue; }
                let cell = row * GRID + column;
                if !is_hot(terrain, cell) { continue; }
                let centre_x = (column + 0.5) * CELL_SIZE;
                let centre_y = (row + 0.5) * CELL_SIZE;
                let distance = sqrt((centre_x - x) * (centre_x - x) + (centre_y - y) * (centre_y - y));
                if best_cell < 0 || distance < best_distance || (distance == best_distance && cell < best_cell) {
                    best_distance = distance;
                    best_cell = cell;
                }
            }
        }
    }
    if best_cell < 0 { return x, y; }
    return (best_cell % GRID + 0.5) * CELL_SIZE, (best_cell / GRID + 0.5) * CELL_SIZE;
}

fn reflect(position: f64) -> f64 {
    var folded = (position - HOTSPOT_MARGIN) % (2.0 * HOTSPOT_SPAN);
    if folded < 0.0 { folded += 2.0 * HOTSPOT_SPAN; }
    if folded > HOTSPOT_SPAN { folded = 2.0 * HOTSPOT_SPAN - folded; }
    return HOTSPOT_MARGIN + folded;
}

fn hotspot_start(seed: u64, terrain: Terrain&) -> Hotspot {
    var spot = Hotspot { generator: SplitMix { seed }, period: 0, x: 0.0, y: 0.0 };
    for attempt in HOTSPOT_TRIES {
        let u = draw(spot.generator);
        let v = draw(spot.generator);
        spot.x = HOTSPOT_MARGIN + HOTSPOT_SPAN * u;
        spot.y = HOTSPOT_MARGIN + HOTSPOT_SPAN * v;
        if hot_at(terrain, spot.x, spot.y) { return spot; }
    }
    spot.x, spot.y = snap_hotspot(terrain, spot.x, spot.y);
    return spot;
}

fn hotspot_advance(spot: Hotspot&, terrain: Terrain&) {
    let from_x = spot.x;
    let from_y = spot.y;
    spot.period += 1;
    for attempt in HOTSPOT_TRIES {
        let angle = FULL_TURN * draw(spot.generator);
        spot.x = reflect(from_x + cos(angle) * HOTSPOT_JUMP);
        spot.y = reflect(from_y + sin(angle) * HOTSPOT_JUMP);
        if hot_at(terrain, spot.x, spot.y) { return; }
    }
    spot.x, spot.y = snap_hotspot(terrain, spot.x, spot.y);
}

fn hotspot_period_of_tick(tick: u32) -> u64 { tick / HOTSPOT_PERIOD_TICKS }

fn hotspot_period_first_tick(period: u64) -> u64 { period * HOTSPOT_PERIOD_TICKS }

fn hotspot_seek(spot: Hotspot&, terrain: Terrain&, period: u64) {
    while spot.period < period { hotspot_advance(spot, terrain); }
}

fn hotspot_follow(spot: Hotspot&, terrain: Terrain&, tick: u32) -> bool {
    let period = hotspot_period_of_tick(tick);
    guard spot.period < period else { return false; }
    hotspot_seek(spot, terrain, period);
    return true;
}

inline fn use_ready(tick: u32, ready_tick: u32) -> bool { tick >= ready_tick }

inline fn use_ready_after(tick: u32) -> u32 { tick + USE_COOLDOWN_TICKS }

inline fn outcome_of_roll(roll: u64) -> u16 {
    if roll < 600 { 0 } else if roll < 850 { 1 } else if roll < 950 { 2 } else if roll < 990 { 3 } else if roll < 999 { 4 } else { 5 }
}

inline fn roll_outcome(generator: SplitMix&) -> u16 {
    outcome_of_roll(mul_hi(next_u64(generator), OUTCOME_WEIGHT_TOTAL))
}

inline fn outcome_reward(outcome: u16) -> u64 { OUTCOME_REWARDS[outcome % OUTCOME_COUNT] }

fn use_action(generator: SplitMix&, tick: u32, ready_tick: u32&, balance: u64&) -> u16, bool {
    guard use_ready(tick, ready_tick) else { return 0, false; }
    ready_tick = use_ready_after(tick);
    let outcome = roll_outcome(generator);
    balance += outcome_reward(outcome);
    return outcome, true;
}

inline fn uniform_coordinate(generator: SplitMix&) -> f32 {
    let mantissa: f32 = next_u64(generator) >> 40;
    return mantissa * (WORLD_SIZE * UNIT_OF_24_BITS);
}

inline fn clear_of(x: f32, y: f32, avoid_x: f64, avoid_y: f64) -> bool {
    let dx = x - avoid_x;
    let dy = y - avoid_y;
    return dx * dx + dy * dy >= SPAWN_CLEARANCE * SPAWN_CLEARANCE;
}

fn spawn_point(terrain: Terrain&, generator: SplitMix&, avoid_x: f64, avoid_y: f64) -> f32, f32 {
    var near_x: f32 = 0.0;
    var near_y: f32 = 0.0;
    var near_found = false;
    for attempt in SPAWN_TRIES {
        let x = uniform_coordinate(generator);
        let y = uniform_coordinate(generator);
        guard terrain.open || allowed_at(terrain, x, y, SPAWN_LAYER) else { continue; }
        if clear_of(x, y, avoid_x, avoid_y) { return x, y; }
        if !near_found {
            near_x = x;
            near_y = y;
            near_found = true;
        }
    }
    if near_found { return near_x, near_y; }
    var spare = -1;
    for cell in CELL_COUNT {
        guard allowed(terrain, cell, SPAWN_LAYER) else { continue; }
        let x, y = cell_centre(cell);
        if clear_of(x, y, avoid_x, avoid_y) { return x, y; }
        if spare < 0 { spare = cell; }
    }
    if spare >= 0 { return cell_centre(spare); }
    return 0.0, 0.0;
}
