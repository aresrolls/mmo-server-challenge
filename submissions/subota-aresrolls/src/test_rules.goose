import std;
import math;
import os;
import binary;
import rules;
import wire;

var failures = 0;
var checks = 0;

fn check(passed: bool, label: const u8[:]) {
    checks += 1;
    if passed {
        print("ok   ", label);
    } else {
        failures += 1;
        print("FAIL ", label);
    }
}

let FNV_START = 0xcbf29ce484222325;
let FNV_PRIME = 0x100000001B3;

fn fnv(hash: u64&, word: u64) { hash = (hash ^ word) * FNV_PRIME; }

fn mix(value: u64) -> u64 {
    var generator = rules::SplitMix { value };
    return rules::next_u64(generator);
}

var terrain: rules::Terrain;
var scratch_terrain: rules::Terrain;
var text: u8[>..];

fn digit_a(row: u64, column: u64) -> u8 {
    let hashed = mix((row / 8) * 1000003 + (column / 8) * 7919 + 17);
    match hashed % 16 {
        0, 1 => 0,
        2, 3 => 3,
        4 => 2,
        5 => 7,
        6 => 15,
        _ => 1,
    }
}

fn digit_b(row: u64, column: u64) -> u8 {
    if row % 97 == 13 && column % 89 == 7 { 3 } else { 1 }
}

fn digit_of(kind: i64, row: u64, column: u64) -> u8 {
    match kind {
        0 => digit_a(row, column),
        1 => digit_b(row, column),
        _ => 1,
    }
}

fn append_rows(out: u8[>..]&, kind: i64, lower: bool, line_end: const u8[:], row_change: i64) {
    let upper_digits = "0123456789ABCDEF";
    let lower_digits = "0123456789abcdef";
    let count = match row_change {
        1 => 399,
        2 => 401,
        _ => 400,
    };
    for row in count {
        let source_row = (row % 400) as u64;
        for column in 400 {
            if row_change == 3 && row == 0 && column == 399 { continue; }
            let digit = digit_of(kind, source_row, column as u64);
            if row_change == 5 && row == 7 && column == 3 {
                out.push('g');
            } else if lower {
                out.push(lower_digits[digit]);
            } else {
                out.push(upper_digits[digit]);
            }
        }
        if row_change == 4 && row == 5 { out.push('1'); }
        if !(row_change == 7 && row == count - 1) { out.append(line_end); }
        if row_change == 6 && row == 10 { out.append(line_end); }
    }
}

fn compose(out: u8[>..]&, header: const u8[:], kind: i64, lower: bool, line_end: const u8[:], row_change: i64, tail: const u8[:]) {
    out.append(header);
    append_rows(out, kind, lower, line_end, row_change);
    out.append(tail);
}

let VARIANT_COUNT = 32;

fn build_variant(out: u8[>..]&, index: i64) {
    match index {
        0 => compose(out, "free 3\nhotspot 2\n", 0, false, "\n", 0, ""),
        1 => compose(out, "free 3\nhotspot 2\n", 1, false, "\n", 0, ""),
        2 => compose(out, "hotspot 2\n", 2, false, "\n", 0, ""),
        3 => compose(out, "hotspot   2\r\nfree +03\r\n", 0, true, "\r\n", 0, "\r\n\r\n"),
        4 => compose(out, "", 2, false, "\n", 0, ""),
        5 => compose(out, "", 0, false, "\n", 0, ""),
        6 => compose(out, "free 0003\n", 0, false, "\n", 0, ""),
        7 => compose(out, " free 3 \n", 0, false, "\n", 0, ""),
        8 => compose(out, "free\t3\nhotspot 1\n", 0, false, "\n", 0, ""),
        9 => compose(out, "free 3\nfree 7\nhotspot 4\nhotspot 1\n", 0, false, "\n", 0, ""),
        10 => compose(out, "free 0\n", 0, false, "\n", 0, ""),
        11 => compose(out, "free 10\n", 0, false, "\n", 0, ""),
        12 => compose(out, "free\n", 0, false, "\n", 0, ""),
        13 => compose(out, "free 3 4\n", 0, false, "\n", 0, ""),
        14 => compose(out, "hotspot G\n", 0, false, "\n", 0, ""),
        15 => compose(out, "FREE 3\n", 0, false, "\n", 0, ""),
        16 => compose(out, "free -3\n", 0, false, "\n", 0, ""),
        17 => compose(out, "free 1F\n", 0, false, "\n", 0, ""),
        18 => compose(out, "\nfree 3\n", 0, false, "\n", 0, ""),
        19 => compose(out, "free +\n", 0, false, "\n", 0, ""),
        20 => compose(out, "free 3\n\n", 0, false, "\n", 0, ""),
        21 => compose(out, "free f\n", 0, false, "\n", 0, ""),
        22 => compose(out, "", 0, false, "\n", 1, ""),
        23 => compose(out, "", 0, false, "\n", 2, ""),
        24 => compose(out, "", 0, false, "\n", 3, ""),
        25 => compose(out, "", 0, false, "\n", 4, ""),
        26 => compose(out, "", 0, false, "\n", 5, ""),
        27 => compose(out, "", 0, false, "\n", 6, ""),
        28 => compose(out, "", 0, false, "\r\r\n", 0, "\r"),
        29 => compose(out, "free 3\r\r\n", 0, false, "\n", 0, "\n\n\n"),
        30 => compose(out, "", 0, false, "\n", 7, ""),
        _ => compose(out, "free 2\n", 1, true, "\r\n", 7, ""),
    }
}

fn cells_hash(map: rules::Terrain&) -> u64 {
    var hash: u64 = FNV_START;
    for cell in map.cells { fnv(hash, cell); }
    return hash;
}

fn start_coordinate(generator: rules::SplitMix&) -> f32 {
    let drawn = rules::next_u64(generator);
    let near_units: f32 = (drawn >> 8) % 20481;
    let near = near_units / 1024.0;
    let wide_units: f32 = (drawn >> 8) % 10240001;
    match drawn % 4 {
        0 => near,
        1 => 10000.0 - near,
        _ => wide_units / 1024.0,
    }
}

fn direction_component(drawn: u64) -> f32 {
    let units: f32 = drawn % 2001;
    if (drawn >> 32) % 7 == 0 { 0.0 } else { (units - 1000.0) / 16.0 }
}

let WALK_OPEN = 0;
let WALK_TERRAIN = 1;
let WALK_DISPATCH = 2;

fn walker_hash(seed: u64, walkers: i64, steps: i64, map: rules::Terrain&, mode: i64) -> u64 {
    var generator = rules::SplitMix { seed };
    var hash: u64 = FNV_START;
    for walker in walkers {
        var x = start_coordinate(generator);
        var y = start_coordinate(generator);
        let layer = (rules::next_u64(generator) % 4) as! u8;
        var ux: f32 = 0.0;
        var uy: f32 = 0.0;
        for moment in steps {
            if moment % 10 == 0 {
                let first = rules::next_u64(generator);
                let second = rules::next_u64(generator);
                ux, uy = rules::unit_direction(direction_component(first), direction_component(second));
                fnv(hash, binary::bits_of_f32(ux));
                fnv(hash, binary::bits_of_f32(uy));
            }
            if mode == WALK_OPEN {
                x, y = rules::step_open(x, y, ux, uy);
            } else if mode == WALK_TERRAIN {
                x, y = rules::step_terrain(map, x, y, ux, uy, layer);
            } else {
                x, y = rules::step(map, x, y, ux, uy, layer);
            }
            fnv(hash, binary::bits_of_f32(x));
            fnv(hash, binary::bits_of_f32(y));
        }
    }
    return hash;
}

let HOTSPOT_PERIODS = 64;

fn hotspot_hash(seed: u64, map: rules::Terrain&, periods: i64) -> u64 {
    var spot = rules::hotspot_start(seed, map);
    var hash: u64 = FNV_START;
    for period in periods {
        if period > 0 { rules::hotspot_advance(spot, map); }
        fnv(hash, binary::bits_of_f64(spot.x));
        fnv(hash, binary::bits_of_f64(spot.y));
    }
    return hash;
}

fn hotspot_explicit(map: rules::Terrain&, expected: const u64[:], seed_count: i64, label: const u8[:]) {
    var mismatches = 0;
    var worst = 0.0;
    for seed_index in seed_count {
        var spot = rules::hotspot_start(HOTSPOT_SEEDS[seed_index], map);
        for period in HOTSPOT_PERIODS {
            if period > 0 { rules::hotspot_advance(spot, map); }
            let base = (seed_index * HOTSPOT_PERIODS + period) * 2;
            let want_x = binary::f64_of_bits(expected[base]);
            let want_y = binary::f64_of_bits(expected[base + 1]);
            if binary::bits_of_f64(spot.x) != expected[base] || binary::bits_of_f64(spot.y) != expected[base + 1] {
                mismatches += 1;
            }
            worst = max(worst, max(abs(spot.x - want_x), abs(spot.y - want_y)));
        }
    }
    print("     ", label, ": ", seed_count * HOTSPOT_PERIODS, " positions, ", mismatches, " differ in bits, largest difference ", worst);
    check(mismatches == 0, label);
}

fn snap_hash(seed: u64, count: i64, map: rules::Terrain&) -> u64 {
    var generator = rules::SplitMix { seed };
    var hash: u64 = FNV_START;
    for sample in count {
        let x_units: f64 = rules::next_u64(generator) % 10240001;
        let y_units: f64 = rules::next_u64(generator) % 10240001;
        let x, y = rules::snap_hotspot(map, x_units / 1024.0, y_units / 1024.0);
        fnv(hash, binary::bits_of_f64(x));
        fnv(hash, binary::bits_of_f64(y));
    }
    return hash;
}

fn map_report(map: rules::Terrain&, hashes: const u64[:], summary: const u64[:], seed_count: i64, periods: i64, snaps: i64, label: const u8[:]) {
    var hotspot_good = true;
    for seed_index in seed_count {
        if hotspot_hash(HOTSPOT_SEEDS[seed_index], map, periods) != hashes[seed_index] { hotspot_good = false; }
    }
    check(hotspot_good, str(label, " hotspot path, ", seed_count, " seeds x ", periods, " periods, f64 bit patterns"));
    check(cells_hash(map) == summary[0] && map.free == summary[1] && map.hot == summary[2] && map.open == (summary[3] == 1),
          str(label, " cells, free mask, hotspot mask, open flag"));
    check(walker_hash(99, 4000, 50, map, WALK_TERRAIN) == summary[4], str(label, " step_terrain, 200000 steps on layers 0-3, f32 bit patterns"));
    check(snap_hash(5, snaps, map) == summary[5], str(label, " snap_hotspot, ", snaps, " points, f64 bit patterns"));
}

fn test_core_numbers() {
    var good = CORE_NUMBERS[0] == rules::USE_COOLDOWN_TICKS && CORE_NUMBERS[1] == rules::USE_REPLY_TICKS &&
               CORE_NUMBERS[2] == rules::HOTSPOT_PERIOD_TICKS;
    for outcome in rules::OUTCOME_COUNT {
        if CORE_NUMBERS[3 + outcome * 2] != rules::OUTCOME_WEIGHTS[outcome] { good = false; }
        if CORE_NUMBERS[4 + outcome * 2] != rules::OUTCOME_REWARDS[outcome] { good = false; }
        if rules::outcome_reward(outcome as! u16) != rules::OUTCOME_REWARDS[outcome] { good = false; }
    }
    check(good, "core.json numbers: cooldown, reply ticks, hotspot period, weights, rewards");
    check(rules::REJECT_USE_TOO_SOON == wire::REJECT_USE_TOO_SOON && rules::REJECT_LAYER_NOT_ALLOWED == wire::REJECT_LAYER_NOT_ALLOWED &&
          rules::REJECT_LAYER_LOCKED == wire::REJECT_LAYER_LOCKED, "reject reasons agree between rules and wire");
    var table: u64 = FNV_START;
    for roll in 1000 { fnv(table, rules::outcome_of_roll(roll as u64)); }
    check(table == ROLL_TABLE_HASH[0], "outcome of every roll 0..999 equals the reference roll()");
}

fn test_splitmix() {
    var good = true;
    for seed_index in SPLITMIX_SEEDS.len {
        var generator = rules::SplitMix { SPLITMIX_SEEDS[seed_index] };
        for output in 4 {
            if rules::next_u64(generator) != SPLITMIX_OUTPUTS[seed_index * 4 + output] { good = false; }
        }
        var drawer = rules::SplitMix { SPLITMIX_SEEDS[seed_index] };
        for output in 2 {
            if binary::bits_of_f64(rules::draw(drawer)) != SPLITMIX_DRAW_BITS[seed_index * 2 + output] { good = false; }
        }
    }
    check(good, "splitmix64 next and draw, 5 seeds, explicit values");
    var generator = rules::SplitMix { 7 };
    var hash: u64 = FNV_START;
    for round in 100000 {
        fnv(hash, rules::next_u64(generator));
        fnv(hash, binary::bits_of_f64(rules::draw(generator)));
    }
    check(hash == SPLITMIX_STREAM_HASH[0], "splitmix64 stream of 200000 values");
}

fn test_movement_cases() {
    var unit_good = 0;
    let unit_count = UNIT_CASES.len / 4;
    for index in unit_count {
        let ux, uy = rules::unit_direction(binary::f32_of_bits(UNIT_CASES[index * 4]), binary::f32_of_bits(UNIT_CASES[index * 4 + 1]));
        if binary::bits_of_f32(ux) == UNIT_CASES[index * 4 + 2] && binary::bits_of_f32(uy) == UNIT_CASES[index * 4 + 3] {
            unit_good += 1;
        } else if unit_good == index {
            print("     first unit_direction difference at case ", index);
        }
    }
    check(unit_good == unit_count, str("unit_direction edge cases (zero, tiny, epsilon neighbours, huge, inf, NaN): ", unit_good, "/", unit_count));
    var step_good = 0;
    let step_count = STEP_CASES.len / 6;
    for index in step_count {
        let base = index * 6;
        let x, y = rules::step_open(binary::f32_of_bits(STEP_CASES[base]), binary::f32_of_bits(STEP_CASES[base + 1]),
                                    binary::f32_of_bits(STEP_CASES[base + 2]), binary::f32_of_bits(STEP_CASES[base + 3]));
        if binary::bits_of_f32(x) == STEP_CASES[base + 4] && binary::bits_of_f32(y) == STEP_CASES[base + 5] {
            step_good += 1;
        } else if step_good == index {
            print("     first step_open difference at case ", index);
        }
    }
    check(step_good == step_count, str("step_open border and clamp cases: ", step_good, "/", step_count));
    var axis_good = 0;
    for index in AXIS_CASES.len {
        let value = binary::f32_of_bits(AXIS_CASES[index]);
        if rules::cell_of(value, 0.0) == AXIS_CELLS[index * 2] && rules::cell_of(0.0, value) == AXIS_CELLS[index * 2 + 1] { axis_good += 1; }
    }
    check(axis_good == AXIS_CASES.len, str("cell_of edge cases (NaN, negative, 10000, huge, inf): ", axis_good, "/", AXIS_CASES.len));
}

fn test_open_map() {
    rules::make_open(terrain);
    check(walker_hash(1234, 20000, 50, terrain, WALK_OPEN) == OPEN_WALKER_HASH[0], "step_open, 1000000 chained steps, f32 bit patterns");
    check(walker_hash(1234, 20000, 50, terrain, WALK_DISPATCH) == OPEN_WALKER_HASH[0], "step dispatch on the open map equals step_open");
    hotspot_explicit(terrain, OPEN_HOTSPOT_BITS, 3, "open map hotspot, explicit f64 bit patterns");
    map_report(terrain, OPEN_HOTSPOT_HASHES, OPEN_SUMMARY, 6, HOTSPOT_PERIODS, 2000, "open map");
    check(rules::load_terrain(terrain, "") == rules::TerrainFault.None && terrain.open, "load_terrain without a path gives the open map");
    check(rules::load_terrain(terrain, "no-such-terrain-file.txt") == rules::TerrainFault.None && cells_hash(terrain) == OPEN_SUMMARY[0],
          "load_terrain with a missing file gives the open map");
}

fn test_variants() {
    var accept_good = 0;
    var content_good = 0;
    for index in VARIANT_COUNT {
        text.clear();
        build_variant(text, index);
        let fault = rules::parse_terrain(scratch_terrain, text);
        let accepted = fault == rules::TerrainFault.None;
        if accepted == (VARIANT_ACCEPTED[index] == 1) {
            accept_good += 1;
        } else {
            print("     variant ", index, " accepted=", accepted, " fault=", fault);
        }
        let base = index * 4;
        if !accepted || (cells_hash(scratch_terrain) == VARIANT_SUMMARIES[base] && scratch_terrain.free == VARIANT_SUMMARIES[base + 1] &&
                         scratch_terrain.hot == VARIANT_SUMMARIES[base + 2] && scratch_terrain.open == (VARIANT_SUMMARIES[base + 3] == 1)) {
            content_good += 1;
        } else {
            print("     variant ", index, " parsed to different content");
        }
    }
    check(accept_good == VARIANT_COUNT, str("terrain text variants accepted or refused like the reference: ", accept_good, "/", VARIANT_COUNT));
    check(content_good == VARIANT_COUNT, str("terrain text variants parse to the reference cells and masks: ", content_good, "/", VARIANT_COUNT));
}

fn load_variant(index: i64) {
    text.clear();
    build_variant(text, index);
    assert(rules::parse_terrain(terrain, text) == rules::TerrainFault.None);
}

fn test_maps() {
    load_variant(0);
    hotspot_explicit(terrain, MAP_A_HOTSPOT_BITS, 2, "map A hotspot with redraws, explicit f64 bit patterns");
    map_report(terrain, MAP_A_HOTSPOT_HASHES, MAP_A_SUMMARY, 6, HOTSPOT_PERIODS, 2000, "map A (blocked blocks, 4 layers)");
    check(walker_hash(99, 4000, 50, terrain, WALK_DISPATCH) == MAP_A_SUMMARY[4], "step dispatch on map A equals step_terrain");
    load_variant(1);
    map_report(terrain, MAP_B_HOTSPOT_HASHES, MAP_B_SUMMARY, 6, HOTSPOT_PERIODS, 2000, "map B (16 hotspot cells: 1000 misses then nearest cell)");
    load_variant(2);
    map_report(terrain, MAP_C_HOTSPOT_HASHES, MAP_C_SUMMARY, 2, 6, 10, "map C (no hotspot cell at all)");
}

fn test_tidepool() {
    let arguments = args();
    if arguments.len < 2 {
        print("skip Tidepool terrain file (pass its path as the first argument)");
        return;
    }
    let fault = rules::load_terrain(terrain, arguments[1]);
    check(fault == rules::TerrainFault.None && !terrain.open, "Tidepool terrain file loads");
    if fault != rules::TerrainFault.None { return; }
    map_report(terrain, TIDEPOOL_HOTSPOT_HASHES, TIDEPOOL_SUMMARY, 6, HOTSPOT_PERIODS, 2000, "Tidepool map");
    var generator = rules::worker_generator(11, 0);
    var on_foot = 0;
    for spawn in 100000 {
        let x, y = rules::spawn_point(terrain, generator, NOWHERE, NOWHERE);
        if rules::allowed_at(terrain, x, y, 0) { on_foot += 1; }
    }
    check(on_foot == 100000, "Tidepool map: 100000 spawn points all allow layer 0");
}

fn set_cell(map: rules::Terrain&, column: i64, row: i64, mask: u8) {
    map.cells[row * rules::GRID + column] = mask;
    if mask != 1 { map.open = false; }
}

fn moves_to(map: rules::Terrain&, x: f32, y: f32, ux: f32, uy: f32, layer: u8, want_x: f32, want_y: f32) -> bool {
    let got_x, got_y = rules::step_terrain(map, x, y, ux, uy, layer);
    return got_x == want_x && got_y == want_y;
}

fn test_reference_slides() {
    rules::make_open(terrain);
    var good = moves_to(terrain, 9998.0, 0.0, 1.0, 0.0, 0, 10000.0, 0.0) && rules::cell_of(10000.0, 10000.0) == 399 * 400 + 399 &&
               moves_to(terrain, 9998.0, 9999.0, 1.0, 0.0, 0, 10000.0, 9999.0) && moves_to(terrain, 100.0, 100.0, 1.0, 0.0, 1, 100.0, 100.0);
    check(good, "reference test step_terrain_open_map_is_step_pos");
    set_cell(terrain, 4, 4, 2);
    let ux, uy = rules::unit_direction(1.0, 1.0);
    good = moves_to(terrain, 97.0, 110.0, 1.0, 0.0, 0, 97.0, 110.0) && moves_to(terrain, 110.0, 110.0, 1.0, 0.0, 1, 115.0, 110.0) &&
           moves_to(terrain, 122.0, 110.0, 1.0, 0.0, 1, 122.0, 110.0) && moves_to(terrain, 110.0, 110.0, 0.6, 0.8, 1, 113.0, 114.0) &&
           moves_to(terrain, 98.0, 98.0, ux, uy, 0, 98.0 + ux * 5.0, 98.0);
    set_cell(terrain, 4, 3, 2);
    good = good && moves_to(terrain, 98.0, 98.0, ux, uy, 0, 98.0, 98.0 + uy * 5.0);
    set_cell(terrain, 3, 4, 2);
    good = good && moves_to(terrain, 98.0, 98.0, ux, uy, 0, 98.0, 98.0);
    rules::make_open(terrain);
    set_cell(terrain, 4, 4, 3);
    good = good && moves_to(terrain, 97.0, 110.0, 1.0, 0.0, 0, 102.0, 110.0) && rules::allowed_at(terrain, 102.0, 110.0, 1) &&
           !rules::allowed_at(terrain, 97.0, 110.0, 1);
    rules::make_open(terrain);
    set_cell(terrain, 399, 0, 0);
    good = good && moves_to(terrain, 9973.0, 10.0, 1.0, 0.0, 0, 9973.0, 10.0) && moves_to(terrain, 9960.0, 10.0, 1.0, 0.0, 0, 9965.0, 10.0);
    check(good, "reference test step_terrain_blocked_and_slides");
}

fn test_snap_ties() {
    rules::make_open(terrain);
    terrain.free = 3;
    terrain.hot = 2;
    set_cell(terrain, 12, 10, 3);
    set_cell(terrain, 10, 12, 3);
    set_cell(terrain, 8, 10, 3);
    set_cell(terrain, 10, 8, 3);
    var good = 0;
    let count = SNAP_TIE_CASES.len / 4;
    for index in count {
        let x, y = rules::snap_hotspot(terrain, binary::f64_of_bits(SNAP_TIE_CASES[index * 4]), binary::f64_of_bits(SNAP_TIE_CASES[index * 4 + 1]));
        if binary::bits_of_f64(x) == SNAP_TIE_CASES[index * 4 + 2] && binary::bits_of_f64(y) == SNAP_TIE_CASES[index * 4 + 3] { good += 1; }
    }
    check(good == count, str("snap_hotspot with equidistant cells picks the lower cell index: ", good, "/", count));
}

fn test_layer_requests() {
    rules::make_open(terrain);
    var good = rules::layer_request(terrain, 50.0, 50.0, 0, 0) == rules::REJECT_NONE;
    for layer in 1..256 {
        if rules::layer_request(terrain, 50.0, 50.0, layer as! u8, 0xFF) != rules::REJECT_LAYER_NOT_ALLOWED { good = false; }
    }
    check(good, "open map: LAYER 0 accepted, every other layer 1..255 rejected with 16");
    terrain.free = 3;
    terrain.hot = 2;
    set_cell(terrain, 0, 0, 0xF);
    set_cell(terrain, 1, 0, 0x3);
    set_cell(terrain, 2, 0, 0x8);
    set_cell(terrain, 3, 0, 0x0);
    good = rules::layer_request(terrain, 10.0, 10.0, 0, 0) == 0 && rules::layer_request(terrain, 10.0, 10.0, 1, 0) == 0 &&
           rules::layer_request(terrain, 10.0, 10.0, 2, 0) == 17 && rules::layer_request(terrain, 10.0, 10.0, 3, 0) == 17 &&
           rules::layer_request(terrain, 10.0, 10.0, 2, 4) == 0 && rules::layer_request(terrain, 10.0, 10.0, 3, 4) == 17 &&
           rules::layer_request(terrain, 10.0, 10.0, 4, 0xFF) == 16 && rules::layer_request(terrain, 10.0, 10.0, 255, 0xFF) == 16 &&
           rules::layer_request(terrain, 30.0, 10.0, 2, 0) == 16 && rules::layer_request(terrain, 30.0, 10.0, 2, 4) == 16 &&
           rules::layer_request(terrain, 30.0, 10.0, 1, 0) == 0 && rules::layer_request(terrain, 60.0, 10.0, 3, 0) == 17 &&
           rules::layer_request(terrain, 60.0, 10.0, 3, 8) == 0 && rules::layer_request(terrain, 60.0, 10.0, 0, 0) == 16 &&
           rules::layer_request(terrain, 80.0, 10.0, 0, 0xFF) == 16 && rules::layer_request(terrain, 80.0, 10.0, 3, 0xFF) == 16;
    check(good, "LAYER rule: map first (16), then lock (17), both gives 16, unlock mask honoured, layer >= 4 gives 16");
    check(rules::is_free(terrain, 0) && rules::is_free(terrain, 1) && !rules::is_free(terrain, 2) && !rules::is_free(terrain, 4), "is_free follows the free mask");
}

fn test_use_cooldown() {
    var generator = rules::worker_generator(3, 0);
    var ready: u32 = 0;
    var balance: u64 = 0;
    var good = true;
    let first, first_accepted = rules::use_action(generator, 0, ready, balance);
    good = good && first_accepted && balance == rules::outcome_reward(first);
    for tick in 1..20 {
        let before = balance;
        let outcome, accepted = rules::use_action(generator, tick as! u32, ready, balance);
        if accepted || balance != before { good = false; }
    }
    let twentieth, twentieth_accepted = rules::use_action(generator, 20, ready, balance);
    good = good && twentieth_accepted && balance == rules::outcome_reward(first) + rules::outcome_reward(twentieth);
    check(good, "USE at tick 0 accepted, ticks 1..19 rejected without touching the balance, tick 20 accepted");
    var walker = rules::SplitMix { 77 };
    var last_use: u32 = 0;
    var has_used = false;
    var tick: u32 = 5000;
    ready = 0;
    balance = 0;
    var expected_balance: u64 = 0;
    var agree = true;
    var accepted_count = 0;
    for attempt in 200000 {
        tick += (rules::next_u64(walker) % 41) as! u32;
        let reference_rejects = has_used && tick - last_use < 20;
        let outcome, accepted = rules::use_action(generator, tick, ready, balance);
        if accepted == reference_rejects { agree = false; }
        if accepted {
            last_use = tick;
            has_used = true;
            accepted_count += 1;
            expected_balance += rules::OUTCOME_REWARDS[outcome];
        }
        if balance != expected_balance { agree = false; }
    }
    check(agree, str("use_action against the reference rule tick - last_use < 20 over 200000 attempts (", accepted_count, " accepted), balance exact"));
}

fn test_odds() {
    let workers = 8;
    let rolls_each = 1250000;
    var counts: i64[6] = [0; 6];
    var first_outputs: u64[8] = [0; 8];
    for worker in workers {
        var generator = rules::worker_generator(20261218, worker as u64);
        var probe = generator;
        first_outputs[worker] = rules::next_u64(probe);
        for roll in rolls_each { counts[rules::roll_outcome(generator)] += 1; }
    }
    var distinct = true;
    for a in workers {
        for b in a + 1..workers {
            if first_outputs[a] == first_outputs[b] { distinct = false; }
        }
    }
    check(distinct, "8 worker generators from one seed start on distinct streams");
    let total = workers * rolls_each;
    var worst = 0.0;
    for outcome in 6 {
        let probability = rules::OUTCOME_WEIGHTS[outcome] / 1000.0;
        let expected = total * probability;
        let sigma = max(sqrt(expected * (1.0 - probability)), 1.0);
        let deviation = (counts[outcome] - expected) / sigma;
        worst = max(worst, abs(deviation));
        print("     tier ", outcome, " weight ", rules::OUTCOME_WEIGHTS[outcome], ": seen ", counts[outcome], " expected ", expected, " deviation ", deviation, " sigma");
    }
    check(worst < 5.0, str("USE odds over ", total, " rolls from 8 worker streams, worst deviation ", worst, " sigma (bots allow 5)"));
    var small_worst = 0.0;
    var small: i64[6] = [0; 6];
    var generator = rules::worker_generator(1, 3);
    for roll in 2000 { small[rules::roll_outcome(generator)] += 1; }
    for outcome in 6 {
        let probability = rules::OUTCOME_WEIGHTS[outcome] / 1000.0;
        let expected = 2000 * probability;
        small_worst = max(small_worst, abs((small[outcome] - expected) / max(sqrt(expected * (1.0 - probability)), 1.0)));
    }
    check(small_worst < 5.0, str("USE odds over a short run of 2000 rolls, worst deviation ", small_worst, " sigma"));
}

let NOWHERE = -1.0e9;

fn away(x: f32, y: f32, from_x: f64, from_y: f64) -> f64 {
    sqrt((x - from_x) * (x - from_x) + (y - from_y) * (y - from_y))
}

fn test_spawn_clearance() {
    rules::make_open(terrain);
    var generator = rules::worker_generator(17, 2);
    var nearest = 1.0e9;
    var ring = 0;
    var corner = 0;
    for spawn in 400000 {
        let x, y = rules::spawn_point(terrain, generator, 3500.0, 6500.0);
        let distance = away(x, y, 3500.0, 6500.0);
        nearest = min(nearest, distance);
        if distance < 2.0 * rules::SPAWN_CLEARANCE { ring += 1; }
        if x >= 7500.0 && y < 2500.0 { corner += 1; }
    }
    let open_share = 1.0 - 3.141592653589793 * rules::SPAWN_CLEARANCE * rules::SPAWN_CLEARANCE / 1.0e8;
    let ring_wanted = 400000 * 3.0 * (1.0 - open_share) / open_share;
    let corner_wanted = 400000 * 0.0625 / open_share;
    check(nearest >= rules::SPAWN_CLEARANCE, str("open map: 400000 spawn points keep ", rules::SPAWN_CLEARANCE, " units from the mutant (nearest ", nearest, ")"));
    check(abs(ring - ring_wanted) < 5.0 * sqrt(ring_wanted) && abs(corner - corner_wanted) < 5.0 * sqrt(corner_wanted),
        str("open map: outside the clearance the spawn density is uniform (", ring, " just outside it for ", ring_wanted, ", ", corner, " in a far corner for ", corner_wanted, ")"));
    var edge_nearest = 1.0e9;
    var edge_inside = 0;
    for spawn in 100000 {
        let x, y = rules::spawn_point(terrain, generator, 500.0, 9500.0);
        edge_nearest = min(edge_nearest, away(x, y, 500.0, 9500.0));
        if x >= 0.0 && x <= 10000.0 && y >= 0.0 && y <= 10000.0 { edge_inside += 1; }
    }
    check(edge_nearest >= rules::SPAWN_CLEARANCE && edge_inside == 100000, "open map: a mutant near a corner keeps its clearance and spawns stay inside the world");
    load_variant(0);
    var on_foot = 0;
    var kept = 0;
    for spawn in 100000 {
        let x, y = rules::spawn_point(terrain, generator, 6500.0, 3500.0);
        if rules::allowed_at(terrain, x, y, 0) { on_foot += 1; }
        if away(x, y, 6500.0, 3500.0) >= rules::SPAWN_CLEARANCE { kept += 1; }
    }
    check(on_foot == 100000 && kept == 100000, "map A: 100000 spawn points allow layer 0 and keep clear of the mutant");
    rules::make_open(terrain);
    for &cell in terrain.cells { cell = 2; }
    terrain.open = false;
    set_cell(terrain, 123, 321, 3);
    let near_x, near_y = rules::cell_centre(321 * 400 + 123);
    let x, y = rules::spawn_point(terrain, generator, near_x, near_y);
    check(rules::cell_of(x, y) == 321 * 400 + 123, "a map whose only layer-0 cell is beside the mutant still spawns in that cell");
    set_cell(terrain, 300, 20, 3);
    let far_x, far_y = rules::spawn_point(terrain, generator, near_x, near_y);
    check(rules::cell_of(far_x, far_y) == 20 * 400 + 300, "with a second layer-0 cell far from the mutant, the spawn is the far cell");
    var first = rules::worker_generator(99, 3);
    var second = rules::worker_generator(99, 3);
    rules::make_open(terrain);
    var repeated = true;
    for spawn in 1000 {
        let ax, ay = rules::spawn_point(terrain, first, 6500.0, 6500.0);
        let bx, by = rules::spawn_point(terrain, second, 6500.0, 6500.0);
        if ax != bx || ay != by { repeated = false; }
    }
    check(repeated, "the same generator state and mutant give the same spawn points");
}

fn test_spawn() {
    rules::make_open(terrain);
    var generator = rules::worker_generator(5, 1);
    var inside = 0;
    var sum_x = 0.0;
    var sum_y = 0.0;
    var quadrants: i64[4] = [0; 4];
    for spawn in 400000 {
        let x, y = rules::spawn_point(terrain, generator, NOWHERE, NOWHERE);
        if x >= 0.0 && x <= 10000.0 && y >= 0.0 && y <= 10000.0 { inside += 1; }
        sum_x += x;
        sum_y += y;
        quadrants[(if x < 5000.0 { 0 } else { 1 }) + (if y < 5000.0 { 0 } else { 2 })] += 1;
    }
    let spread = abs(sum_x / 400000 - 5000.0) < 25.0 && abs(sum_y / 400000 - 5000.0) < 25.0 && min(quadrants) > 99000 && max(quadrants) < 101000;
    check(inside == 400000 && spread, str("open map: 400000 spawn points inside the world and uniform (quadrants ", quadrants, ")"));
    load_variant(0);
    var on_foot = 0;
    for spawn in 100000 {
        let x, y = rules::spawn_point(terrain, generator, NOWHERE, NOWHERE);
        if rules::allowed_at(terrain, x, y, 0) { on_foot += 1; }
    }
    check(on_foot == 100000, "map A: 100000 spawn points all on cells allowing layer 0");
    rules::make_open(terrain);
    for &cell in terrain.cells { cell = 2; }
    terrain.open = false;
    set_cell(terrain, 123, 321, 3);
    let x, y = rules::spawn_point(terrain, generator, NOWHERE, NOWHERE);
    check(rules::cell_of(x, y) == 321 * 400 + 123, "a map with one layer-0 cell spawns in that cell");
}

fn test_hotspot_ticks() {
    rules::make_open(terrain);
    var spot = rules::hotspot_start(42, terrain);
    var good = rules::hotspot_period_of_tick(0) == 0 && rules::hotspot_period_of_tick(1199) == 0 && rules::hotspot_period_of_tick(1200) == 1 &&
               rules::hotspot_period_of_tick(2399) == 1 && rules::hotspot_period_first_tick(3) == 3600;
    var moves = 0;
    for tick in 6001 {
        if rules::hotspot_follow(spot, terrain, tick as! u32) {
            moves += 1;
            if tick % 1200 != 0 { good = false; }
        }
    }
    var direct = rules::hotspot_start(42, terrain);
    rules::hotspot_seek(direct, terrain, 5);
    check(good && moves == 5 && spot.period == 5 && spot.x == direct.x && spot.y == direct.y,
          "hotspot period k starts at tick 1200k; hotspot_follow moves exactly on those ticks");
    var jumps_exact = true;
    var late = rules::hotspot_start(9, terrain);
    rules::hotspot_follow(late, terrain, 1200 * 40 + 7);
    var stepwise = rules::hotspot_start(9, terrain);
    for period in 40 { rules::hotspot_advance(stepwise, terrain); }
    if late.x != stepwise.x || late.y != stepwise.y || late.period != 40 { jumps_exact = false; }
    check(jumps_exact, "hotspot_follow after a long gap lands on the same period as stepping");
}

fn main() {
    test_core_numbers();
    test_splitmix();
    test_movement_cases();
    test_open_map();
    test_variants();
    test_maps();
    test_tidepool();
    test_reference_slides();
    test_snap_ties();
    test_layer_requests();
    test_use_cooldown();
    test_odds();
    test_spawn();
    test_spawn_clearance();
    test_hotspot_ticks();
    print(checks - failures, " of ", checks, " checks passed");
    if failures > 0 { exit(1); }
}

let SPLITMIX_SEEDS: u64[5] = [
    0x0000000000000000, 0x0000000000000001, 0x000000000000002A, 0xDEADBEEFCAFEF00D, 
    0xFFFFFFFFFFFFFFFF, 
];
let SPLITMIX_OUTPUTS: u64[20] = [
    0xE220A8397B1DCDAF, 0x6E789E6AA1B965F4, 0x06C45D188009454F, 0xF88BB8A8724C81EC, 
    0x910A2DEC89025CC1, 0xBEEB8DA1658EEC67, 0xF893A2EEFB32555E, 0x71C18690EE42C90B, 
    0xBDD732262FEB6E95, 0x28EFE333B266F103, 0x47526757130F9F52, 0x581CE1FF0E4AE394, 
    0x901D4F652FB472CB, 0xA7CE246440F74527, 0x19B40BBBB9380D34, 0xE7A86DC5BE618392, 
    0xE4D971771B652C20, 0xE99FF867DBF682C9, 0x382FF84CB27281E9, 0x6D1DB36CCBA982D2, 
];
let SPLITMIX_DRAW_BITS: u64[10] = [
    0x3FEC4415072F63B9, 0x3FDB9E279AA86E58, 0x3FE22145BD91204B, 0x3FE7DD71B42CB1DD, 
    0x3FE7BAE644C5FD6D, 0x3FC477F199D93378, 0x3FE203A9ECA5F68E, 0x3FE4F9C48C881EE8, 
    0x3FEC9B2E2EE36CA5, 0x3FED33FF0CFB7ED0, 
];
let SPLITMIX_STREAM_HASH: u64[1] = [
    0xEEC2F10F585666CB, 
];
let UNIT_CASES: u32[2500] = [
    0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x80000000, 0x00000000, 0x00000000, 
    0x00000000, 0x3F800000, 0x00000000, 0x3F800000, 0x00000000, 0xBF800000, 0x00000000, 0xBF800000, 
    0x00000000, 0x40400000, 0x00000000, 0x3F800000, 0x00000000, 0xC0800000, 0x00000000, 0xBF800000, 
    0x00000000, 0x358637BD, 0x00000000, 0x00000000, 0x00000000, 0x358637BE, 0x00000000, 0x3F800000, 
    0x00000000, 0x358637BC, 0x00000000, 0x00000000, 0x00000000, 0x358637BF, 0x00000000, 0x3F800000, 
    0x00000000, 0xB58637BD, 0x00000000, 0x00000000, 0x00000000, 0x33D6BF95, 0x00000000, 0x00000000, 
    0x00000000, 0x353BE7A2, 0x00000000, 0x00000000, 0x00000000, 0x353DD002, 0x00000000, 0x00000000, 
    0x00000000, 0x00000001, 0x00000000, 0x00000000, 0x00000000, 0x0DA24260, 0x00000000, 0x00000000, 
    0x00000000, 0x5F0AC723, 0x00000000, 0x3F800000, 0x00000000, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x00000000, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x00000000, 0x7F800000, 0x00000000, 0x00000000, 
    0x00000000, 0xFF800000, 0x00000000, 0x00000000, 0x00000000, 0x7FC00000, 0x00000000, 0x00000000, 
    0x00000000, 0xFFC12345, 0x00000000, 0x00000000, 0x00000000, 0x3DCCCCCD, 0x00000000, 0x3F800000, 
    0x00000000, 0x449A522B, 0x00000000, 0x3F800000, 0x80000000, 0x00000000, 0x00000000, 0x00000000, 
    0x80000000, 0x80000000, 0x00000000, 0x00000000, 0x80000000, 0x3F800000, 0x80000000, 0x3F800000, 
    0x80000000, 0xBF800000, 0x80000000, 0xBF800000, 0x80000000, 0x40400000, 0x80000000, 0x3F800000, 
    0x80000000, 0xC0800000, 0x80000000, 0xBF800000, 0x80000000, 0x358637BD, 0x00000000, 0x00000000, 
    0x80000000, 0x358637BE, 0x80000000, 0x3F800000, 0x80000000, 0x358637BC, 0x00000000, 0x00000000, 
    0x80000000, 0x358637BF, 0x80000000, 0x3F800000, 0x80000000, 0xB58637BD, 0x00000000, 0x00000000, 
    0x80000000, 0x33D6BF95, 0x00000000, 0x00000000, 0x80000000, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x80000000, 0x353DD002, 0x00000000, 0x00000000, 0x80000000, 0x00000001, 0x00000000, 0x00000000, 
    0x80000000, 0x0DA24260, 0x00000000, 0x00000000, 0x80000000, 0x5F0AC723, 0x80000000, 0x3F800000, 
    0x80000000, 0x60AD78EC, 0x00000000, 0x00000000, 0x80000000, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x80000000, 0x7F800000, 0x00000000, 0x00000000, 0x80000000, 0xFF800000, 0x00000000, 0x00000000, 
    0x80000000, 0x7FC00000, 0x00000000, 0x00000000, 0x80000000, 0xFFC12345, 0x00000000, 0x00000000, 
    0x80000000, 0x3DCCCCCD, 0x80000000, 0x3F800000, 0x80000000, 0x449A522B, 0x80000000, 0x3F800000, 
    0x3F800000, 0x00000000, 0x3F800000, 0x00000000, 0x3F800000, 0x80000000, 0x3F800000, 0x80000000, 
    0x3F800000, 0x3F800000, 0x3F3504F3, 0x3F3504F3, 0x3F800000, 0xBF800000, 0x3F3504F3, 0xBF3504F3, 
    0x3F800000, 0x40400000, 0x3EA1E89B, 0x3F72DCE8, 0x3F800000, 0xC0800000, 0x3E785B43, 0xBF785B43, 
    0x3F800000, 0x358637BD, 0x3F800000, 0x358637BD, 0x3F800000, 0x358637BE, 0x3F800000, 0x358637BE, 
    0x3F800000, 0x358637BC, 0x3F800000, 0x358637BC, 0x3F800000, 0x358637BF, 0x3F800000, 0x358637BF, 
    0x3F800000, 0xB58637BD, 0x3F800000, 0xB58637BD, 0x3F800000, 0x33D6BF95, 0x3F800000, 0x33D6BF95, 
    0x3F800000, 0x353BE7A2, 0x3F800000, 0x353BE7A2, 0x3F800000, 0x353DD002, 0x3F800000, 0x353DD002, 
    0x3F800000, 0x00000001, 0x3F800000, 0x00000001, 0x3F800000, 0x0DA24260, 0x3F800000, 0x0DA24260, 
    0x3F800000, 0x5F0AC723, 0x1FEC1E4B, 0x3F800000, 0x3F800000, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x3F800000, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x3F800000, 0x7F800000, 0x00000000, 0x00000000, 
    0x3F800000, 0xFF800000, 0x00000000, 0x00000000, 0x3F800000, 0x7FC00000, 0x00000000, 0x00000000, 
    0x3F800000, 0xFFC12345, 0x00000000, 0x00000000, 0x3F800000, 0x3DCCCCCD, 0x3F7EBAC1, 0x3DCBC89B, 
    0x3F800000, 0x449A522B, 0x3A54562C, 0x3F7FFFFB, 0xBF800000, 0x00000000, 0xBF800000, 0x00000000, 
    0xBF800000, 0x80000000, 0xBF800000, 0x80000000, 0xBF800000, 0x3F800000, 0xBF3504F3, 0x3F3504F3, 
    0xBF800000, 0xBF800000, 0xBF3504F3, 0xBF3504F3, 0xBF800000, 0x40400000, 0xBEA1E89B, 0x3F72DCE8, 
    0xBF800000, 0xC0800000, 0xBE785B43, 0xBF785B43, 0xBF800000, 0x358637BD, 0xBF800000, 0x358637BD, 
    0xBF800000, 0x358637BE, 0xBF800000, 0x358637BE, 0xBF800000, 0x358637BC, 0xBF800000, 0x358637BC, 
    0xBF800000, 0x358637BF, 0xBF800000, 0x358637BF, 0xBF800000, 0xB58637BD, 0xBF800000, 0xB58637BD, 
    0xBF800000, 0x33D6BF95, 0xBF800000, 0x33D6BF95, 0xBF800000, 0x353BE7A2, 0xBF800000, 0x353BE7A2, 
    0xBF800000, 0x353DD002, 0xBF800000, 0x353DD002, 0xBF800000, 0x00000001, 0xBF800000, 0x00000001, 
    0xBF800000, 0x0DA24260, 0xBF800000, 0x0DA24260, 0xBF800000, 0x5F0AC723, 0x9FEC1E4B, 0x3F800000, 
    0xBF800000, 0x60AD78EC, 0x00000000, 0x00000000, 0xBF800000, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0xBF800000, 0x7F800000, 0x00000000, 0x00000000, 0xBF800000, 0xFF800000, 0x00000000, 0x00000000, 
    0xBF800000, 0x7FC00000, 0x00000000, 0x00000000, 0xBF800000, 0xFFC12345, 0x00000000, 0x00000000, 
    0xBF800000, 0x3DCCCCCD, 0xBF7EBAC1, 0x3DCBC89B, 0xBF800000, 0x449A522B, 0xBA54562C, 0x3F7FFFFB, 
    0x40400000, 0x00000000, 0x3F800000, 0x00000000, 0x40400000, 0x80000000, 0x3F800000, 0x80000000, 
    0x40400000, 0x3F800000, 0x3F72DCE8, 0x3EA1E89B, 0x40400000, 0xBF800000, 0x3F72DCE8, 0xBEA1E89B, 
    0x40400000, 0x40400000, 0x3F3504F4, 0x3F3504F4, 0x40400000, 0xC0800000, 0x3F19999A, 0xBF4CCCCD, 
    0x40400000, 0x358637BD, 0x3F800000, 0x34B2F4FC, 0x40400000, 0x358637BE, 0x3F800000, 0x34B2F4FD, 
    0x40400000, 0x358637BC, 0x3F800000, 0x34B2F4FB, 0x40400000, 0x358637BF, 0x3F800000, 0x34B2F4FF, 
    0x40400000, 0xB58637BD, 0x3F800000, 0xB4B2F4FC, 0x40400000, 0x33D6BF95, 0x3F800000, 0x330F2A63, 
    0x40400000, 0x353BE7A2, 0x3F800000, 0x347A8A2D, 0x40400000, 0x353DD002, 0x3F800000, 0x347D1558, 
    0x40400000, 0x00000001, 0x3F800000, 0x00000000, 0x40400000, 0x0DA24260, 0x3F800000, 0x0CD85880, 
    0x40400000, 0x5F0AC723, 0x20B116B8, 0x3F800000, 0x40400000, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x40400000, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x40400000, 0x7F800000, 0x00000000, 0x00000000, 
    0x40400000, 0xFF800000, 0x00000000, 0x00000000, 0x40400000, 0x7FC00000, 0x00000000, 0x00000000, 
    0x40400000, 0xFFC12345, 0x00000000, 0x00000000, 0x40400000, 0x3DCCCCCD, 0x3F7FDB9F, 0x3D087521, 
    0x40400000, 0x449A522B, 0x3B1F4085, 0x3F7FFFCE, 0xC0800000, 0x00000000, 0xBF800000, 0x00000000, 
    0xC0800000, 0x80000000, 0xBF800000, 0x80000000, 0xC0800000, 0x3F800000, 0xBF785B43, 0x3E785B43, 
    0xC0800000, 0xBF800000, 0xBF785B43, 0xBE785B43, 0xC0800000, 0x40400000, 0xBF4CCCCD, 0x3F19999A, 
    0xC0800000, 0xC0800000, 0xBF3504F3, 0xBF3504F3, 0xC0800000, 0x358637BD, 0xBF800000, 0x348637BD, 
    0xC0800000, 0x358637BE, 0xBF800000, 0x348637BE, 0xC0800000, 0x358637BC, 0xBF800000, 0x348637BC, 
    0xC0800000, 0x358637BF, 0xBF800000, 0x348637BF, 0xC0800000, 0xB58637BD, 0xBF800000, 0xB48637BD, 
    0xC0800000, 0x33D6BF95, 0xBF800000, 0x32D6BF95, 0xC0800000, 0x353BE7A2, 0xBF800000, 0x343BE7A2, 
    0xC0800000, 0x353DD002, 0xBF800000, 0x343DD002, 0xC0800000, 0x00000001, 0xBF800000, 0x00000000, 
    0xC0800000, 0x0DA24260, 0xBF800000, 0x0CA24260, 0xC0800000, 0x5F0AC723, 0xA0EC1E4B, 0x3F800000, 
    0xC0800000, 0x60AD78EC, 0x00000000, 0x00000000, 0xC0800000, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0xC0800000, 0x7F800000, 0x00000000, 0x00000000, 0xC0800000, 0xFF800000, 0x00000000, 0x00000000, 
    0xC0800000, 0x7FC00000, 0x00000000, 0x00000000, 0xC0800000, 0xFFC12345, 0x00000000, 0x00000000, 
    0xC0800000, 0x3DCCCCCD, 0xBF7FEB88, 0x3CCCBC6D, 0xC0800000, 0x449A522B, 0xBB5455E7, 0x3F7FFFA8, 
    0x358637BD, 0x00000000, 0x00000000, 0x00000000, 0x358637BD, 0x80000000, 0x00000000, 0x00000000, 
    0x358637BD, 0x3F800000, 0x358637BD, 0x3F800000, 0x358637BD, 0xBF800000, 0x358637BD, 0xBF800000, 
    0x358637BD, 0x40400000, 0x34B2F4FC, 0x3F800000, 0x358637BD, 0xC0800000, 0x348637BD, 0xBF800000, 
    0x358637BD, 0x358637BD, 0x3F3504F3, 0x3F3504F3, 0x358637BD, 0x358637BE, 0x3F3504F2, 0x3F3504F4, 
    0x358637BD, 0x358637BC, 0x3F3504F4, 0x3F3504F3, 0x358637BD, 0x358637BF, 0x3F3504F2, 0x3F3504F5, 
    0x358637BD, 0xB58637BD, 0x3F3504F3, 0xBF3504F3, 0x358637BD, 0x33D6BF95, 0x3F7EBAC2, 0x3DCBC89B, 
    0x358637BD, 0x353BE7A2, 0x3F51B92F, 0x3F12CE6D, 0x358637BD, 0x353DD002, 0x3F5105EB, 0x3F13CD3A, 
    0x358637BD, 0x00000001, 0x00000000, 0x00000000, 0x358637BD, 0x0DA24260, 0x00000000, 0x00000000, 
    0x358637BD, 0x5F0AC723, 0x15F79688, 0x3F800000, 0x358637BD, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x358637BD, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x358637BD, 0x7F800000, 0x00000000, 0x00000000, 
    0x358637BD, 0xFF800000, 0x00000000, 0x00000000, 0x358637BD, 0x7FC00000, 0x00000000, 0x00000000, 
    0x358637BD, 0xFFC12345, 0x00000000, 0x00000000, 0x358637BD, 0x3DCCCCCD, 0x3727C5AC, 0x3F800000, 
    0x358637BD, 0x449A522B, 0x305EA6B1, 0x3F800000, 0x358637BE, 0x00000000, 0x3F800000, 0x00000000, 
    0x358637BE, 0x80000000, 0x3F800000, 0x80000000, 0x358637BE, 0x3F800000, 0x358637BE, 0x3F800000, 
    0x358637BE, 0xBF800000, 0x358637BE, 0xBF800000, 0x358637BE, 0x40400000, 0x34B2F4FD, 0x3F800000, 
    0x358637BE, 0xC0800000, 0x348637BE, 0xBF800000, 0x358637BE, 0x358637BD, 0x3F3504F4, 0x3F3504F2, 
    0x358637BE, 0x358637BE, 0x3F3504F4, 0x3F3504F4, 0x358637BE, 0x358637BC, 0x3F3504F5, 0x3F3504F2, 
    0x358637BE, 0x358637BF, 0x3F3504F3, 0x3F3504F4, 0x358637BE, 0xB58637BD, 0x3F3504F4, 0xBF3504F2, 
    0x358637BE, 0x33D6BF95, 0x3F7EBAC2, 0x3DCBC89A, 0x358637BE, 0x353BE7A2, 0x3F51B92F, 0x3F12CE6C, 
    0x358637BE, 0x353DD002, 0x3F5105EC, 0x3F13CD39, 0x358637BE, 0x00000001, 0x3F800000, 0x000F4240, 
    0x358637BE, 0x0DA24260, 0x3F800000, 0x179ABE14, 0x358637BE, 0x5F0AC723, 0x15F7968A, 0x3F800000, 
    0x358637BE, 0x60AD78EC, 0x00000000, 0x00000000, 0x358637BE, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x358637BE, 0x7F800000, 0x00000000, 0x00000000, 0x358637BE, 0xFF800000, 0x00000000, 0x00000000, 
    0x358637BE, 0x7FC00000, 0x00000000, 0x00000000, 0x358637BE, 0xFFC12345, 0x00000000, 0x00000000, 
    0x358637BE, 0x3DCCCCCD, 0x3727C5AD, 0x3F800000, 0x358637BE, 0x449A522B, 0x305EA6B2, 0x3F800000, 
    0x358637BC, 0x00000000, 0x00000000, 0x00000000, 0x358637BC, 0x80000000, 0x00000000, 0x00000000, 
    0x358637BC, 0x3F800000, 0x358637BC, 0x3F800000, 0x358637BC, 0xBF800000, 0x358637BC, 0xBF800000, 
    0x358637BC, 0x40400000, 0x34B2F4FB, 0x3F800000, 0x358637BC, 0xC0800000, 0x348637BC, 0xBF800000, 
    0x358637BC, 0x358637BD, 0x3F3504F3, 0x3F3504F4, 0x358637BC, 0x358637BE, 0x3F3504F2, 0x3F3504F5, 
    0x358637BC, 0x358637BC, 0x3F3504F3, 0x3F3504F3, 0x358637BC, 0x358637BF, 0x3F3504F1, 0x3F3504F5, 
    0x358637BC, 0xB58637BD, 0x3F3504F3, 0xBF3504F4, 0x358637BC, 0x33D6BF95, 0x3F7EBAC2, 0x3DCBC89D, 
    0x358637BC, 0x353BE7A2, 0x3F51B92E, 0x3F12CE6E, 0x358637BC, 0x353DD002, 0x3F5105EB, 0x3F13CD3B, 
    0x358637BC, 0x00000001, 0x00000000, 0x00000000, 0x358637BC, 0x0DA24260, 0x00000000, 0x00000000, 
    0x358637BC, 0x5F0AC723, 0x15F79686, 0x3F800000, 0x358637BC, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x358637BC, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x358637BC, 0x7F800000, 0x00000000, 0x00000000, 
    0x358637BC, 0xFF800000, 0x00000000, 0x00000000, 0x358637BC, 0x7FC00000, 0x00000000, 0x00000000, 
    0x358637BC, 0xFFC12345, 0x00000000, 0x00000000, 0x358637BC, 0x3DCCCCCD, 0x3727C5AB, 0x3F800000, 
    0x358637BC, 0x449A522B, 0x305EA6AF, 0x3F800000, 0x358637BF, 0x00000000, 0x3F800000, 0x00000000, 
    0x358637BF, 0x80000000, 0x3F800000, 0x80000000, 0x358637BF, 0x3F800000, 0x358637BF, 0x3F800000, 
    0x358637BF, 0xBF800000, 0x358637BF, 0xBF800000, 0x358637BF, 0x40400000, 0x34B2F4FF, 0x3F800000, 
    0x358637BF, 0xC0800000, 0x348637BF, 0xBF800000, 0x358637BF, 0x358637BD, 0x3F3504F5, 0x3F3504F2, 
    0x358637BF, 0x358637BE, 0x3F3504F4, 0x3F3504F3, 0x358637BF, 0x358637BC, 0x3F3504F5, 0x3F3504F1, 
    0x358637BF, 0x358637BF, 0x3F3504F3, 0x3F3504F3, 0x358637BF, 0xB58637BD, 0x3F3504F5, 0xBF3504F2, 
    0x358637BF, 0x33D6BF95, 0x3F7EBAC2, 0x3DCBC898, 0x358637BF, 0x353BE7A2, 0x3F51B931, 0x3F12CE6C, 
    0x358637BF, 0x353DD002, 0x3F5105ED, 0x3F13CD39, 0x358637BF, 0x00000001, 0x3F800000, 0x000F4240, 
    0x358637BF, 0x0DA24260, 0x3F800000, 0x179ABE13, 0x358637BF, 0x5F0AC723, 0x15F7968B, 0x3F800000, 
    0x358637BF, 0x60AD78EC, 0x00000000, 0x00000000, 0x358637BF, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x358637BF, 0x7F800000, 0x00000000, 0x00000000, 0x358637BF, 0xFF800000, 0x00000000, 0x00000000, 
    0x358637BF, 0x7FC00000, 0x00000000, 0x00000000, 0x358637BF, 0xFFC12345, 0x00000000, 0x00000000, 
    0x358637BF, 0x3DCCCCCD, 0x3727C5AF, 0x3F800000, 0x358637BF, 0x449A522B, 0x305EA6B4, 0x3F800000, 
    0xB58637BD, 0x00000000, 0x00000000, 0x00000000, 0xB58637BD, 0x80000000, 0x00000000, 0x00000000, 
    0xB58637BD, 0x3F800000, 0xB58637BD, 0x3F800000, 0xB58637BD, 0xBF800000, 0xB58637BD, 0xBF800000, 
    0xB58637BD, 0x40400000, 0xB4B2F4FC, 0x3F800000, 0xB58637BD, 0xC0800000, 0xB48637BD, 0xBF800000, 
    0xB58637BD, 0x358637BD, 0xBF3504F3, 0x3F3504F3, 0xB58637BD, 0x358637BE, 0xBF3504F2, 0x3F3504F4, 
    0xB58637BD, 0x358637BC, 0xBF3504F4, 0x3F3504F3, 0xB58637BD, 0x358637BF, 0xBF3504F2, 0x3F3504F5, 
    0xB58637BD, 0xB58637BD, 0xBF3504F3, 0xBF3504F3, 0xB58637BD, 0x33D6BF95, 0xBF7EBAC2, 0x3DCBC89B, 
    0xB58637BD, 0x353BE7A2, 0xBF51B92F, 0x3F12CE6D, 0xB58637BD, 0x353DD002, 0xBF5105EB, 0x3F13CD3A, 
    0xB58637BD, 0x00000001, 0x00000000, 0x00000000, 0xB58637BD, 0x0DA24260, 0x00000000, 0x00000000, 
    0xB58637BD, 0x5F0AC723, 0x95F79688, 0x3F800000, 0xB58637BD, 0x60AD78EC, 0x00000000, 0x00000000, 
    0xB58637BD, 0x7F7FFFFF, 0x00000000, 0x00000000, 0xB58637BD, 0x7F800000, 0x00000000, 0x00000000, 
    0xB58637BD, 0xFF800000, 0x00000000, 0x00000000, 0xB58637BD, 0x7FC00000, 0x00000000, 0x00000000, 
    0xB58637BD, 0xFFC12345, 0x00000000, 0x00000000, 0xB58637BD, 0x3DCCCCCD, 0xB727C5AC, 0x3F800000, 
    0xB58637BD, 0x449A522B, 0xB05EA6B1, 0x3F800000, 0x33D6BF95, 0x00000000, 0x00000000, 0x00000000, 
    0x33D6BF95, 0x80000000, 0x00000000, 0x00000000, 0x33D6BF95, 0x3F800000, 0x33D6BF95, 0x3F800000, 
    0x33D6BF95, 0xBF800000, 0x33D6BF95, 0xBF800000, 0x33D6BF95, 0x40400000, 0x330F2A63, 0x3F800000, 
    0x33D6BF95, 0xC0800000, 0x32D6BF95, 0xBF800000, 0x33D6BF95, 0x358637BD, 0x3DCBC89B, 0x3F7EBAC2, 
    0x33D6BF95, 0x358637BE, 0x3DCBC89A, 0x3F7EBAC2, 0x33D6BF95, 0x358637BC, 0x3DCBC89D, 0x3F7EBAC2, 
    0x33D6BF95, 0x358637BF, 0x3DCBC898, 0x3F7EBAC2, 0x33D6BF95, 0xB58637BD, 0x3DCBC89B, 0xBF7EBAC2, 
    0x33D6BF95, 0x33D6BF95, 0x00000000, 0x00000000, 0x33D6BF95, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x33D6BF95, 0x353DD002, 0x00000000, 0x00000000, 0x33D6BF95, 0x00000001, 0x00000000, 0x00000000, 
    0x33D6BF95, 0x0DA24260, 0x00000000, 0x00000000, 0x33D6BF95, 0x5F0AC723, 0x14461206, 0x3F800000, 
    0x33D6BF95, 0x60AD78EC, 0x00000000, 0x00000000, 0x33D6BF95, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x33D6BF95, 0x7F800000, 0x00000000, 0x00000000, 0x33D6BF95, 0xFF800000, 0x00000000, 0x00000000, 
    0x33D6BF95, 0x7FC00000, 0x00000000, 0x00000000, 0x33D6BF95, 0xFFC12345, 0x00000000, 0x00000000, 
    0x33D6BF95, 0x3DCCCCCD, 0x358637BD, 0x3F800000, 0x33D6BF95, 0x449A522B, 0x2EB21EF4, 0x3F800000, 
    0x353BE7A2, 0x00000000, 0x00000000, 0x00000000, 0x353BE7A2, 0x80000000, 0x00000000, 0x00000000, 
    0x353BE7A2, 0x3F800000, 0x353BE7A2, 0x3F800000, 0x353BE7A2, 0xBF800000, 0x353BE7A2, 0xBF800000, 
    0x353BE7A2, 0x40400000, 0x347A8A2D, 0x3F800000, 0x353BE7A2, 0xC0800000, 0x343BE7A2, 0xBF800000, 
    0x353BE7A2, 0x358637BD, 0x3F12CE6D, 0x3F51B92F, 0x353BE7A2, 0x358637BE, 0x3F12CE6C, 0x3F51B92F, 
    0x353BE7A2, 0x358637BC, 0x3F12CE6E, 0x3F51B92E, 0x353BE7A2, 0x358637BF, 0x3F12CE6C, 0x3F51B931, 
    0x353BE7A2, 0xB58637BD, 0x3F12CE6D, 0xBF51B92F, 0x353BE7A2, 0x33D6BF95, 0x00000000, 0x00000000, 
    0x353BE7A2, 0x353BE7A2, 0x00000000, 0x00000000, 0x353BE7A2, 0x353DD002, 0x00000000, 0x00000000, 
    0x353BE7A2, 0x00000001, 0x00000000, 0x00000000, 0x353BE7A2, 0x0DA24260, 0x00000000, 0x00000000, 
    0x353BE7A2, 0x5F0AC723, 0x15AD4FC5, 0x3F800000, 0x353BE7A2, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x353BE7A2, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x353BE7A2, 0x7F800000, 0x00000000, 0x00000000, 
    0x353BE7A2, 0xFF800000, 0x00000000, 0x00000000, 0x353BE7A2, 0x7FC00000, 0x00000000, 0x00000000, 
    0x353BE7A2, 0xFFC12345, 0x00000000, 0x00000000, 0x353BE7A2, 0x3DCCCCCD, 0x36EAE18A, 0x3F800000, 
    0x353BE7A2, 0x449A522B, 0x301BDB15, 0x3F800000, 0x353DD002, 0x00000000, 0x00000000, 0x00000000, 
    0x353DD002, 0x80000000, 0x00000000, 0x00000000, 0x353DD002, 0x3F800000, 0x353DD002, 0x3F800000, 
    0x353DD002, 0xBF800000, 0x353DD002, 0xBF800000, 0x353DD002, 0x40400000, 0x347D1558, 0x3F800000, 
    0x353DD002, 0xC0800000, 0x343DD002, 0xBF800000, 0x353DD002, 0x358637BD, 0x3F13CD3A, 0x3F5105EB, 
    0x353DD002, 0x358637BE, 0x3F13CD39, 0x3F5105EC, 0x353DD002, 0x358637BC, 0x3F13CD3B, 0x3F5105EB, 
    0x353DD002, 0x358637BF, 0x3F13CD39, 0x3F5105ED, 0x353DD002, 0xB58637BD, 0x3F13CD3A, 0xBF5105EB, 
    0x353DD002, 0x33D6BF95, 0x00000000, 0x00000000, 0x353DD002, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x353DD002, 0x353DD002, 0x00000000, 0x00000000, 0x353DD002, 0x00000001, 0x00000000, 0x00000000, 
    0x353DD002, 0x0DA24260, 0x00000000, 0x00000000, 0x353DD002, 0x5F0AC723, 0x15AF1237, 0x3F800000, 
    0x353DD002, 0x60AD78EC, 0x00000000, 0x00000000, 0x353DD002, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x353DD002, 0x7F800000, 0x00000000, 0x00000000, 0x353DD002, 0xFF800000, 0x00000000, 0x00000000, 
    0x353DD002, 0x7FC00000, 0x00000000, 0x00000000, 0x353DD002, 0xFFC12345, 0x00000000, 0x00000000, 
    0x353DD002, 0x3DCCCCCD, 0x36ED4402, 0x3F800000, 0x353DD002, 0x449A522B, 0x301D7029, 0x3F800000, 
    0x00000001, 0x00000000, 0x00000000, 0x00000000, 0x00000001, 0x80000000, 0x00000000, 0x00000000, 
    0x00000001, 0x3F800000, 0x00000001, 0x3F800000, 0x00000001, 0xBF800000, 0x00000001, 0xBF800000, 
    0x00000001, 0x40400000, 0x00000000, 0x3F800000, 0x00000001, 0xC0800000, 0x00000000, 0xBF800000, 
    0x00000001, 0x358637BD, 0x00000000, 0x00000000, 0x00000001, 0x358637BE, 0x000F4240, 0x3F800000, 
    0x00000001, 0x358637BC, 0x00000000, 0x00000000, 0x00000001, 0x358637BF, 0x000F4240, 0x3F800000, 
    0x00000001, 0xB58637BD, 0x00000000, 0x00000000, 0x00000001, 0x33D6BF95, 0x00000000, 0x00000000, 
    0x00000001, 0x353BE7A2, 0x00000000, 0x00000000, 0x00000001, 0x353DD002, 0x00000000, 0x00000000, 
    0x00000001, 0x00000001, 0x00000000, 0x00000000, 0x00000001, 0x0DA24260, 0x00000000, 0x00000000, 
    0x00000001, 0x5F0AC723, 0x00000000, 0x3F800000, 0x00000001, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x00000001, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x00000001, 0x7F800000, 0x00000000, 0x00000000, 
    0x00000001, 0xFF800000, 0x00000000, 0x00000000, 0x00000001, 0x7FC00000, 0x00000000, 0x00000000, 
    0x00000001, 0xFFC12345, 0x00000000, 0x00000000, 0x00000001, 0x3DCCCCCD, 0x0000000A, 0x3F800000, 
    0x00000001, 0x449A522B, 0x00000000, 0x3F800000, 0x0DA24260, 0x00000000, 0x00000000, 0x00000000, 
    0x0DA24260, 0x80000000, 0x00000000, 0x00000000, 0x0DA24260, 0x3F800000, 0x0DA24260, 0x3F800000, 
    0x0DA24260, 0xBF800000, 0x0DA24260, 0xBF800000, 0x0DA24260, 0x40400000, 0x0CD85880, 0x3F800000, 
    0x0DA24260, 0xC0800000, 0x0CA24260, 0xBF800000, 0x0DA24260, 0x358637BD, 0x00000000, 0x00000000, 
    0x0DA24260, 0x358637BE, 0x179ABE14, 0x3F800000, 0x0DA24260, 0x358637BC, 0x00000000, 0x00000000, 
    0x0DA24260, 0x358637BF, 0x179ABE13, 0x3F800000, 0x0DA24260, 0xB58637BD, 0x00000000, 0x00000000, 
    0x0DA24260, 0x33D6BF95, 0x00000000, 0x00000000, 0x0DA24260, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x0DA24260, 0x353DD002, 0x00000000, 0x00000000, 0x0DA24260, 0x00000001, 0x00000000, 0x00000000, 
    0x0DA24260, 0x0DA24260, 0x00000000, 0x00000000, 0x0DA24260, 0x5F0AC723, 0x00000000, 0x3F800000, 
    0x0DA24260, 0x60AD78EC, 0x00000000, 0x00000000, 0x0DA24260, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x0DA24260, 0x7F800000, 0x00000000, 0x00000000, 0x0DA24260, 0xFF800000, 0x00000000, 0x00000000, 
    0x0DA24260, 0x7FC00000, 0x00000000, 0x00000000, 0x0DA24260, 0xFFC12345, 0x00000000, 0x00000000, 
    0x0DA24260, 0x3DCCCCCD, 0x0F4AD2F8, 0x3F800000, 0x0DA24260, 0x449A522B, 0x08869598, 0x3F800000, 
    0x5F0AC723, 0x00000000, 0x3F800000, 0x00000000, 0x5F0AC723, 0x80000000, 0x3F800000, 0x80000000, 
    0x5F0AC723, 0x3F800000, 0x3F800000, 0x1FEC1E4B, 0x5F0AC723, 0xBF800000, 0x3F800000, 0x9FEC1E4B, 
    0x5F0AC723, 0x40400000, 0x3F800000, 0x20B116B8, 0x5F0AC723, 0xC0800000, 0x3F800000, 0xA0EC1E4B, 
    0x5F0AC723, 0x358637BD, 0x3F800000, 0x15F79688, 0x5F0AC723, 0x358637BE, 0x3F800000, 0x15F7968A, 
    0x5F0AC723, 0x358637BC, 0x3F800000, 0x15F79686, 0x5F0AC723, 0x358637BF, 0x3F800000, 0x15F7968B, 
    0x5F0AC723, 0xB58637BD, 0x3F800000, 0x95F79688, 0x5F0AC723, 0x33D6BF95, 0x3F800000, 0x14461206, 
    0x5F0AC723, 0x353BE7A2, 0x3F800000, 0x15AD4FC5, 0x5F0AC723, 0x353DD002, 0x3F800000, 0x15AF1237, 
    0x5F0AC723, 0x00000001, 0x3F800000, 0x00000000, 0x5F0AC723, 0x0DA24260, 0x3F800000, 0x00000000, 
    0x5F0AC723, 0x5F0AC723, 0x3F3504F4, 0x3F3504F4, 0x5F0AC723, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x5F0AC723, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x5F0AC723, 0x7F800000, 0x00000000, 0x00000000, 
    0x5F0AC723, 0xFF800000, 0x00000000, 0x00000000, 0x5F0AC723, 0x7FC00000, 0x00000000, 0x00000000, 
    0x5F0AC723, 0xFFC12345, 0x00000000, 0x00000000, 0x5F0AC723, 0x3DCCCCCD, 0x3F800000, 0x1E3CE509, 
    0x5F0AC723, 0x449A522B, 0x3F800000, 0x250E5602, 0x60AD78EC, 0x00000000, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x80000000, 0x00000000, 0x00000000, 0x60AD78EC, 0x3F800000, 0x00000000, 0x00000000, 
    0x60AD78EC, 0xBF800000, 0x00000000, 0x00000000, 0x60AD78EC, 0x40400000, 0x00000000, 0x00000000, 
    0x60AD78EC, 0xC0800000, 0x00000000, 0x00000000, 0x60AD78EC, 0x358637BD, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x358637BE, 0x00000000, 0x00000000, 0x60AD78EC, 0x358637BC, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x358637BF, 0x00000000, 0x00000000, 0x60AD78EC, 0xB58637BD, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x33D6BF95, 0x00000000, 0x00000000, 0x60AD78EC, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x353DD002, 0x00000000, 0x00000000, 0x60AD78EC, 0x00000001, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x0DA24260, 0x00000000, 0x00000000, 0x60AD78EC, 0x5F0AC723, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x60AD78EC, 0x00000000, 0x00000000, 0x60AD78EC, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x7F800000, 0x00000000, 0x00000000, 0x60AD78EC, 0xFF800000, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x7FC00000, 0x00000000, 0x00000000, 0x60AD78EC, 0xFFC12345, 0x00000000, 0x00000000, 
    0x60AD78EC, 0x3DCCCCCD, 0x00000000, 0x00000000, 0x60AD78EC, 0x449A522B, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x00000000, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x80000000, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x3F800000, 0x00000000, 0x00000000, 0x7F7FFFFF, 0xBF800000, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x40400000, 0x00000000, 0x00000000, 0x7F7FFFFF, 0xC0800000, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x358637BD, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x358637BE, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x358637BC, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x358637BF, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0xB58637BD, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x33D6BF95, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x353BE7A2, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x353DD002, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x00000001, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x0DA24260, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x5F0AC723, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x7F800000, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0xFF800000, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x7FC00000, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0xFFC12345, 0x00000000, 0x00000000, 0x7F7FFFFF, 0x3DCCCCCD, 0x00000000, 0x00000000, 
    0x7F7FFFFF, 0x449A522B, 0x00000000, 0x00000000, 0x7F800000, 0x00000000, 0x00000000, 0x00000000, 
    0x7F800000, 0x80000000, 0x00000000, 0x00000000, 0x7F800000, 0x3F800000, 0x00000000, 0x00000000, 
    0x7F800000, 0xBF800000, 0x00000000, 0x00000000, 0x7F800000, 0x40400000, 0x00000000, 0x00000000, 
    0x7F800000, 0xC0800000, 0x00000000, 0x00000000, 0x7F800000, 0x358637BD, 0x00000000, 0x00000000, 
    0x7F800000, 0x358637BE, 0x00000000, 0x00000000, 0x7F800000, 0x358637BC, 0x00000000, 0x00000000, 
    0x7F800000, 0x358637BF, 0x00000000, 0x00000000, 0x7F800000, 0xB58637BD, 0x00000000, 0x00000000, 
    0x7F800000, 0x33D6BF95, 0x00000000, 0x00000000, 0x7F800000, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x7F800000, 0x353DD002, 0x00000000, 0x00000000, 0x7F800000, 0x00000001, 0x00000000, 0x00000000, 
    0x7F800000, 0x0DA24260, 0x00000000, 0x00000000, 0x7F800000, 0x5F0AC723, 0x00000000, 0x00000000, 
    0x7F800000, 0x60AD78EC, 0x00000000, 0x00000000, 0x7F800000, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x7F800000, 0x7F800000, 0x00000000, 0x00000000, 0x7F800000, 0xFF800000, 0x00000000, 0x00000000, 
    0x7F800000, 0x7FC00000, 0x00000000, 0x00000000, 0x7F800000, 0xFFC12345, 0x00000000, 0x00000000, 
    0x7F800000, 0x3DCCCCCD, 0x00000000, 0x00000000, 0x7F800000, 0x449A522B, 0x00000000, 0x00000000, 
    0xFF800000, 0x00000000, 0x00000000, 0x00000000, 0xFF800000, 0x80000000, 0x00000000, 0x00000000, 
    0xFF800000, 0x3F800000, 0x00000000, 0x00000000, 0xFF800000, 0xBF800000, 0x00000000, 0x00000000, 
    0xFF800000, 0x40400000, 0x00000000, 0x00000000, 0xFF800000, 0xC0800000, 0x00000000, 0x00000000, 
    0xFF800000, 0x358637BD, 0x00000000, 0x00000000, 0xFF800000, 0x358637BE, 0x00000000, 0x00000000, 
    0xFF800000, 0x358637BC, 0x00000000, 0x00000000, 0xFF800000, 0x358637BF, 0x00000000, 0x00000000, 
    0xFF800000, 0xB58637BD, 0x00000000, 0x00000000, 0xFF800000, 0x33D6BF95, 0x00000000, 0x00000000, 
    0xFF800000, 0x353BE7A2, 0x00000000, 0x00000000, 0xFF800000, 0x353DD002, 0x00000000, 0x00000000, 
    0xFF800000, 0x00000001, 0x00000000, 0x00000000, 0xFF800000, 0x0DA24260, 0x00000000, 0x00000000, 
    0xFF800000, 0x5F0AC723, 0x00000000, 0x00000000, 0xFF800000, 0x60AD78EC, 0x00000000, 0x00000000, 
    0xFF800000, 0x7F7FFFFF, 0x00000000, 0x00000000, 0xFF800000, 0x7F800000, 0x00000000, 0x00000000, 
    0xFF800000, 0xFF800000, 0x00000000, 0x00000000, 0xFF800000, 0x7FC00000, 0x00000000, 0x00000000, 
    0xFF800000, 0xFFC12345, 0x00000000, 0x00000000, 0xFF800000, 0x3DCCCCCD, 0x00000000, 0x00000000, 
    0xFF800000, 0x449A522B, 0x00000000, 0x00000000, 0x7FC00000, 0x00000000, 0x00000000, 0x00000000, 
    0x7FC00000, 0x80000000, 0x00000000, 0x00000000, 0x7FC00000, 0x3F800000, 0x00000000, 0x00000000, 
    0x7FC00000, 0xBF800000, 0x00000000, 0x00000000, 0x7FC00000, 0x40400000, 0x00000000, 0x00000000, 
    0x7FC00000, 0xC0800000, 0x00000000, 0x00000000, 0x7FC00000, 0x358637BD, 0x00000000, 0x00000000, 
    0x7FC00000, 0x358637BE, 0x00000000, 0x00000000, 0x7FC00000, 0x358637BC, 0x00000000, 0x00000000, 
    0x7FC00000, 0x358637BF, 0x00000000, 0x00000000, 0x7FC00000, 0xB58637BD, 0x00000000, 0x00000000, 
    0x7FC00000, 0x33D6BF95, 0x00000000, 0x00000000, 0x7FC00000, 0x353BE7A2, 0x00000000, 0x00000000, 
    0x7FC00000, 0x353DD002, 0x00000000, 0x00000000, 0x7FC00000, 0x00000001, 0x00000000, 0x00000000, 
    0x7FC00000, 0x0DA24260, 0x00000000, 0x00000000, 0x7FC00000, 0x5F0AC723, 0x00000000, 0x00000000, 
    0x7FC00000, 0x60AD78EC, 0x00000000, 0x00000000, 0x7FC00000, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x7FC00000, 0x7F800000, 0x00000000, 0x00000000, 0x7FC00000, 0xFF800000, 0x00000000, 0x00000000, 
    0x7FC00000, 0x7FC00000, 0x00000000, 0x00000000, 0x7FC00000, 0xFFC12345, 0x00000000, 0x00000000, 
    0x7FC00000, 0x3DCCCCCD, 0x00000000, 0x00000000, 0x7FC00000, 0x449A522B, 0x00000000, 0x00000000, 
    0xFFC12345, 0x00000000, 0x00000000, 0x00000000, 0xFFC12345, 0x80000000, 0x00000000, 0x00000000, 
    0xFFC12345, 0x3F800000, 0x00000000, 0x00000000, 0xFFC12345, 0xBF800000, 0x00000000, 0x00000000, 
    0xFFC12345, 0x40400000, 0x00000000, 0x00000000, 0xFFC12345, 0xC0800000, 0x00000000, 0x00000000, 
    0xFFC12345, 0x358637BD, 0x00000000, 0x00000000, 0xFFC12345, 0x358637BE, 0x00000000, 0x00000000, 
    0xFFC12345, 0x358637BC, 0x00000000, 0x00000000, 0xFFC12345, 0x358637BF, 0x00000000, 0x00000000, 
    0xFFC12345, 0xB58637BD, 0x00000000, 0x00000000, 0xFFC12345, 0x33D6BF95, 0x00000000, 0x00000000, 
    0xFFC12345, 0x353BE7A2, 0x00000000, 0x00000000, 0xFFC12345, 0x353DD002, 0x00000000, 0x00000000, 
    0xFFC12345, 0x00000001, 0x00000000, 0x00000000, 0xFFC12345, 0x0DA24260, 0x00000000, 0x00000000, 
    0xFFC12345, 0x5F0AC723, 0x00000000, 0x00000000, 0xFFC12345, 0x60AD78EC, 0x00000000, 0x00000000, 
    0xFFC12345, 0x7F7FFFFF, 0x00000000, 0x00000000, 0xFFC12345, 0x7F800000, 0x00000000, 0x00000000, 
    0xFFC12345, 0xFF800000, 0x00000000, 0x00000000, 0xFFC12345, 0x7FC00000, 0x00000000, 0x00000000, 
    0xFFC12345, 0xFFC12345, 0x00000000, 0x00000000, 0xFFC12345, 0x3DCCCCCD, 0x00000000, 0x00000000, 
    0xFFC12345, 0x449A522B, 0x00000000, 0x00000000, 0x3DCCCCCD, 0x00000000, 0x3F800000, 0x00000000, 
    0x3DCCCCCD, 0x80000000, 0x3F800000, 0x80000000, 0x3DCCCCCD, 0x3F800000, 0x3DCBC89B, 0x3F7EBAC1, 
    0x3DCCCCCD, 0xBF800000, 0x3DCBC89B, 0xBF7EBAC1, 0x3DCCCCCD, 0x40400000, 0x3D087521, 0x3F7FDB9F, 
    0x3DCCCCCD, 0xC0800000, 0x3CCCBC6D, 0xBF7FEB88, 0x3DCCCCCD, 0x358637BD, 0x3F800000, 0x3727C5AC, 
    0x3DCCCCCD, 0x358637BE, 0x3F800000, 0x3727C5AD, 0x3DCCCCCD, 0x358637BC, 0x3F800000, 0x3727C5AB, 
    0x3DCCCCCD, 0x358637BF, 0x3F800000, 0x3727C5AF, 0x3DCCCCCD, 0xB58637BD, 0x3F800000, 0xB727C5AC, 
    0x3DCCCCCD, 0x33D6BF95, 0x3F800000, 0x358637BD, 0x3DCCCCCD, 0x353BE7A2, 0x3F800000, 0x36EAE18A, 
    0x3DCCCCCD, 0x353DD002, 0x3F800000, 0x36ED4402, 0x3DCCCCCD, 0x00000001, 0x3F800000, 0x0000000A, 
    0x3DCCCCCD, 0x0DA24260, 0x3F800000, 0x0F4AD2F8, 0x3DCCCCCD, 0x5F0AC723, 0x1E3CE509, 0x3F800000, 
    0x3DCCCCCD, 0x60AD78EC, 0x00000000, 0x00000000, 0x3DCCCCCD, 0x7F7FFFFF, 0x00000000, 0x00000000, 
    0x3DCCCCCD, 0x7F800000, 0x00000000, 0x00000000, 0x3DCCCCCD, 0xFF800000, 0x00000000, 0x00000000, 
    0x3DCCCCCD, 0x7FC00000, 0x00000000, 0x00000000, 0x3DCCCCCD, 0xFFC12345, 0x00000000, 0x00000000, 
    0x3DCCCCCD, 0x3DCCCCCD, 0x3F3504F3, 0x3F3504F3, 0x3DCCCCCD, 0x449A522B, 0x38A9DE8D, 0x3F800000, 
    0x449A522B, 0x00000000, 0x3F800000, 0x00000000, 0x449A522B, 0x80000000, 0x3F800000, 0x80000000, 
    0x449A522B, 0x3F800000, 0x3F7FFFFB, 0x3A54562C, 0x449A522B, 0xBF800000, 0x3F7FFFFB, 0xBA54562C, 
    0x449A522B, 0x40400000, 0x3F7FFFCE, 0x3B1F4085, 0x449A522B, 0xC0800000, 0x3F7FFFA8, 0xBB5455E7, 
    0x449A522B, 0x358637BD, 0x3F800000, 0x305EA6B1, 0x449A522B, 0x358637BE, 0x3F800000, 0x305EA6B2, 
    0x449A522B, 0x358637BC, 0x3F800000, 0x305EA6AF, 0x449A522B, 0x358637BF, 0x3F800000, 0x305EA6B4, 
    0x449A522B, 0xB58637BD, 0x3F800000, 0xB05EA6B1, 0x449A522B, 0x33D6BF95, 0x3F800000, 0x2EB21EF4, 
    0x449A522B, 0x353BE7A2, 0x3F800000, 0x301BDB15, 0x449A522B, 0x353DD002, 0x3F800000, 0x301D7029, 
    0x449A522B, 0x00000001, 0x3F800000, 0x00000000, 0x449A522B, 0x0DA24260, 0x3F800000, 0x08869598, 
    0x449A522B, 0x5F0AC723, 0x250E5602, 0x3F800000, 0x449A522B, 0x60AD78EC, 0x00000000, 0x00000000, 
    0x449A522B, 0x7F7FFFFF, 0x00000000, 0x00000000, 0x449A522B, 0x7F800000, 0x00000000, 0x00000000, 
    0x449A522B, 0xFF800000, 0x00000000, 0x00000000, 0x449A522B, 0x7FC00000, 0x00000000, 0x00000000, 
    0x449A522B, 0xFFC12345, 0x00000000, 0x00000000, 0x449A522B, 0x3DCCCCCD, 0x3F800000, 0x38A9DE8D, 
    0x449A522B, 0x449A522B, 0x3F3504F4, 0x3F3504F4, 
];
let STEP_CASES: u32[648] = [
    0x00000000, 0x409FFF2E, 0x3F800000, 0xBF800000, 0x40A00000, 0x00000000, 0x00000000, 0x40A00000, 
    0xBF800000, 0x3F3504F3, 0x00000000, 0x4108918C, 0x00000000, 0x40A000D2, 0x00000000, 0x3F800000, 
    0x00000000, 0x41200069, 0x00000000, 0x461C2C00, 0x3F19999A, 0xBF4CCCCD, 0x40400000, 0x461C1C00, 
    0x00000000, 0x461C3600, 0xBF4CCCCD, 0xBF3504F3, 0x00000000, 0x461C27DC, 0x00000000, 0x461C3FFF, 
    0x3F3504F3, 0x3F19999A, 0x40624630, 0x461C4000, 0x00000000, 0x461C4000, 0x3A83126F, 0x80000000, 
    0x3BA3D70B, 0x461C4000, 0x00000000, 0x459C40FC, 0x80000000, 0x00000000, 0x00000000, 0x459C40FC, 
    0x00000000, 0x3F000000, 0xBF3504F3, 0x3A83126F, 0x00000000, 0x3F0147AE, 0x3A83126F, 0x461C3FFF, 
    0x3F800000, 0x00000000, 0x40A00831, 0x461C3FFF, 0x3A83126F, 0x461C4000, 0xBF800000, 0x3A83126F, 
    0x00000000, 0x461C4000, 0x3A83126F, 0x459C40FC, 0x00000000, 0xBF800000, 0x3A83126F, 0x459C18FC, 
    0x3A83126F, 0x3F000000, 0x3F19999A, 0x3F3504F3, 0x40401062, 0x40812318, 0x3A83126F, 0x00000000, 
    0xBF4CCCCD, 0x3F800000, 0x00000000, 0x40A00000, 0x3A83126F, 0x3A83126F, 0x3F3504F3, 0xBF4CCCCD, 
    0x40625692, 0x00000000, 0x3A83126F, 0x40000000, 0x3A83126F, 0xBF3504F3, 0x3BC49BA7, 0x00000000, 
    0x3A83126F, 0x409FFF2E, 0x80000000, 0x3F19999A, 0x3A83126F, 0x40FFFF2E, 0x3A83126F, 0x40A00000, 
    0xBF3504F3, 0x80000000, 0x00000000, 0x40A00000, 0x40000000, 0x3A83126F, 0x3F800000, 0x3F19999A, 
    0x40E00000, 0x40401062, 0x40000000, 0x40000000, 0xBF800000, 0x80000000, 0x00000000, 0x40000000, 
    0x40000000, 0x409FFF2E, 0x00000000, 0x00000000, 0x40000000, 0x409FFF2E, 0x40000000, 0x40A00000, 
    0x3F19999A, 0x3A83126F, 0x40A00000, 0x40A028F6, 0x40000000, 0x40A000D2, 0xBF4CCCCD, 0xBF800000, 
    0x00000000, 0x38D20000, 0x40000000, 0x461C2C00, 0x3F3504F3, 0x3F3504F3, 0x40B12318, 0x461C3A24, 
    0x40000000, 0x461C3600, 0x3A83126F, 0x3F800000, 0x400051EC, 0x461C4000, 0x40000000, 0x461C3FFF, 
    0x80000000, 0xBF4CCCCD, 0x40000000, 0x461C2FFF, 0x40000000, 0x461C4000, 0xBF3504F3, 0xBF3504F3, 
    0x00000000, 0x461C31DC, 0x409FFF2E, 0x461C2C00, 0x3F800000, 0xBF4CCCCD, 0x411FFF97, 0x461C1C00, 
    0x409FFF2E, 0x461C3600, 0xBF800000, 0xBF3504F3, 0x00000000, 0x461C27DC, 0x409FFF2E, 0x461C3FFF, 
    0x00000000, 0x3F19999A, 0x409FFF2E, 0x461C4000, 0x409FFF2E, 0x461C4000, 0x3F19999A, 0x80000000, 
    0x40FFFF2E, 0x461C4000, 0x409FFF2E, 0x459C40FC, 0xBF4CCCCD, 0x00000000, 0x3F7FF970, 0x459C40FC, 
    0x409FFF2E, 0x3F000000, 0x3F3504F3, 0x3A83126F, 0x41089123, 0x3F0147AE, 0x409FFF2E, 0x00000000, 
    0x3A83126F, 0xBF800000, 0x40A02824, 0x00000000, 0x409FFF2E, 0x3A83126F, 0x80000000, 0x3F3504F3, 
    0x409FFF2E, 0x40625692, 0x409FFF2E, 0x40000000, 0xBF3504F3, 0x3F800000, 0x3FBB7058, 0x40E00000, 
    0x40A00000, 0x3F000000, 0x3F800000, 0x3F3504F3, 0x41200000, 0x40812318, 0x40A00000, 0x00000000, 
    0xBF800000, 0x3F800000, 0x00000000, 0x40A00000, 0x40A00000, 0x3A83126F, 0x00000000, 0xBF4CCCCD, 
    0x40A00000, 0x00000000, 0x40A00000, 0x40000000, 0x3F19999A, 0xBF3504F3, 0x41000000, 0x00000000, 
    0x40A00000, 0x409FFF2E, 0xBF4CCCCD, 0x3F19999A, 0x3F800000, 0x40FFFF2E, 0x40A00000, 0x40A00000, 
    0x3F3504F3, 0x80000000, 0x4108918C, 0x40A00000, 0x40A00000, 0x40A000D2, 0x3A83126F, 0x00000000, 
    0x40A028F6, 0x40A000D2, 0x40A00000, 0x461C2C00, 0x80000000, 0x3A83126F, 0x40A00000, 0x461C2C05, 
    0x40A00000, 0x461C3600, 0xBF3504F3, 0xBF800000, 0x3FBB73A0, 0x461C2200, 0x40A000D2, 0x40A00000, 
    0x3F800000, 0x3A83126F, 0x41200069, 0x40A028F6, 0x40A000D2, 0x40A000D2, 0xBF800000, 0xBF800000, 
    0x38D20000, 0x38D20000, 0x40A000D2, 0x461C2C00, 0x00000000, 0x3F3504F3, 0x40A000D2, 0x461C3A24, 
    0x40A000D2, 0x461C3600, 0x3F19999A, 0x3F800000, 0x41000069, 0x461C4000, 0x40A000D2, 0x461C3FFF, 
    0xBF4CCCCD, 0xBF4CCCCD, 0x3F800348, 0x461C2FFF, 0x40A000D2, 0x461C4000, 0x3F3504F3, 0xBF3504F3, 
    0x410891F5, 0x461C31DC, 0x40A000D2, 0x459C40FC, 0x3A83126F, 0x3F19999A, 0x40A029C8, 0x459C58FC, 
    0x40A000D2, 0x3F000000, 0x80000000, 0x80000000, 0x40A000D2, 0x3F000000, 0x40A000D2, 0x00000000, 
    0xBF3504F3, 0x00000000, 0x3FBB76E8, 0x00000000, 0x461C2C00, 0x461C4000, 0x3F800000, 0x80000000, 
    0x461C4000, 0x461C4000, 0x461C2C00, 0x459C40FC, 0xBF800000, 0x00000000, 0x461C1800, 0x459C40FC, 
    0x461C2C00, 0x3F000000, 0x00000000, 0x3A83126F, 0x461C2C00, 0x3F0147AE, 0x461C2C00, 0x00000000, 
    0x3F19999A, 0xBF800000, 0x461C3800, 0x00000000, 0x461C2C00, 0x3A83126F, 0xBF4CCCCD, 0x3F3504F3, 
    0x461C1C00, 0x40625692, 0x461C2C00, 0x40000000, 0x3F3504F3, 0x3F800000, 0x461C3A24, 0x40E00000, 
    0x461C2C00, 0x409FFF2E, 0x3A83126F, 0xBF4CCCCD, 0x461C2C05, 0x3F7FF970, 0x461C2C00, 0x40A00000, 
    0x80000000, 0xBF3504F3, 0x461C2C00, 0x3FBB73A0, 0x461C2C00, 0x40A000D2, 0xBF3504F3, 0x3F19999A, 
    0x461C1DDC, 0x41000069, 0x461C3600, 0x40000000, 0x3F800000, 0xBF3504F3, 0x461C4000, 0x00000000, 
    0x461C3600, 0x409FFF2E, 0xBF800000, 0x3F19999A, 0x461C2200, 0x40FFFF2E, 0x461C3600, 0x40A00000, 
    0x00000000, 0x80000000, 0x461C3600, 0x40A00000, 0x461C3600, 0x40A000D2, 0x3F19999A, 0x00000000, 
    0x461C4000, 0x40A000D2, 0x461C3600, 0x461C2C00, 0xBF4CCCCD, 0x3A83126F, 0x461C2600, 0x461C2C05, 
    0x461C3600, 0x461C3600, 0x3F3504F3, 0xBF800000, 0x461C4000, 0x461C2200, 0x461C3600, 0x461C3FFF, 
    0x3A83126F, 0x3F3504F3, 0x461C3605, 0x461C4000, 0x461C3600, 0x461C4000, 0x80000000, 0x3F800000, 
    0x461C3600, 0x461C4000, 0x461C3600, 0x459C40FC, 0xBF3504F3, 0xBF4CCCCD, 0x461C27DC, 0x459C20FC, 
    0x461C3FFF, 0x461C3600, 0x3F800000, 0x3F800000, 0x461C4000, 0x461C4000, 0x461C3FFF, 0x461C3FFF, 
    0xBF800000, 0xBF4CCCCD, 0x461C2BFF, 0x461C2FFF, 0x461C3FFF, 0x461C4000, 0x00000000, 0xBF3504F3, 
    0x461C3FFF, 0x461C31DC, 0x461C3FFF, 0x459C40FC, 0x3F19999A, 0x3F19999A, 0x461C4000, 0x459C58FC, 
    0x461C3FFF, 0x3F000000, 0xBF4CCCCD, 0x80000000, 0x461C2FFF, 0x3F000000, 0x461C3FFF, 0x00000000, 
    0x3F3504F3, 0x00000000, 0x461C4000, 0x00000000, 0x461C3FFF, 0x3A83126F, 0x3A83126F, 0x3A83126F, 
    0x461C4000, 0x3BC49BA7, 0x461C3FFF, 0x40000000, 0x80000000, 0xBF800000, 0x461C3FFF, 0x00000000, 
    0x461C3FFF, 0x409FFF2E, 0xBF3504F3, 0x3F3504F3, 0x461C31DB, 0x41089123, 0x461C4000, 0x00000000, 
    0x3F800000, 0xBF800000, 0x461C4000, 0x00000000, 0x461C4000, 0x3A83126F, 0xBF800000, 0x3F3504F3, 
    0x461C2C00, 0x40625692, 0x461C4000, 0x40000000, 0x00000000, 0x3F800000, 0x461C4000, 0x40E00000, 
    0x461C4000, 0x409FFF2E, 0x3F19999A, 0xBF4CCCCD, 0x461C4000, 0x3F7FF970, 0x461C4000, 0x40A00000, 
    0xBF4CCCCD, 0xBF3504F3, 0x461C3000, 0x3FBB73A0, 0x461C4000, 0x40A000D2, 0x3F3504F3, 0x3F19999A, 
    0x461C4000, 0x41000069, 0x461C4000, 0x461C2C00, 0x3A83126F, 0x80000000, 0x461C4000, 0x461C2C00, 
    0x461C4000, 0x461C3600, 0x80000000, 0x00000000, 0x461C4000, 0x461C3600, 0x461C4000, 0x461C3FFF, 
    0xBF3504F3, 0x3A83126F, 0x461C31DC, 0x461C4000, 0x459C40FC, 0x40A000D2, 0x3F800000, 0x00000000, 
    0x459C68FC, 0x40A000D2, 0x459C40FC, 0x461C2C00, 0xBF800000, 0x3A83126F, 0x459C18FC, 0x461C2C05, 
    0x459C40FC, 0x461C3600, 0x00000000, 0xBF800000, 0x459C40FC, 0x461C2200, 0x459C40FC, 0x461C3FFF, 
    0x3F19999A, 0x3F3504F3, 0x459C58FC, 0x461C4000, 0x459C40FC, 0x461C4000, 0xBF4CCCCD, 0x3F800000, 
    0x459C20FC, 0x461C4000, 0x459C40FC, 0x459C40FC, 0x3F3504F3, 0xBF4CCCCD, 0x459C5D45, 0x459C20FC, 
    0x459C40FC, 0x3F000000, 0x3A83126F, 0xBF3504F3, 0x459C4106, 0x00000000, 0x459C40FC, 0x00000000, 
    0x80000000, 0x3F19999A, 0x459C40FC, 0x40400000, 0x459C40FC, 0x3A83126F, 0xBF3504F3, 0x80000000, 
    0x459C24B3, 0x3A83126F, 0x3F000000, 0x459C40FC, 0x3F800000, 0x3F19999A, 0x40B00000, 0x459C58FC, 
    0x3F000000, 0x3F000000, 0xBF800000, 0x80000000, 0x00000000, 0x3F000000, 0x3F000000, 0x00000000, 
    0x00000000, 0x00000000, 0x3F000000, 0x00000000, 0x3F000000, 0x3A83126F, 0x3F19999A, 0x3A83126F, 
    0x40600000, 0x3BC49BA7, 0x3F000000, 0x40000000, 0xBF4CCCCD, 0xBF800000, 0x00000000, 0x00000000, 
    0x3F000000, 0x409FFF2E, 0x3F3504F3, 0x3F3504F3, 0x40812318, 0x41089123, 0x3F000000, 0x40A00000, 
    0x3A83126F, 0x3F800000, 0x3F0147AE, 0x41200000, 0x3F000000, 0x40A000D2, 0x80000000, 0xBF4CCCCD, 
    0x3F000000, 0x3F800348, 0x3F000000, 0x461C2C00, 0xBF3504F3, 0xBF3504F3, 0x00000000, 0x461C1DDC, 
];
let AXIS_CASES: u32[19] = [
    0x7FC00000, 0xBF800000, 0x80000000, 0x00000000, 0x41C7FFFF, 0x41C80000, 0x4247FFFF, 0x42480000, 
    0x461BDBFF, 0x461BDC00, 0x461C3FFF, 0x461C4000, 0x461C4400, 0x4E6E6B28, 0x7149F2CA, 0x7F800000, 
    0xFF800000, 0xF149F2CA, 0x459CA400, 
];
let AXIS_CELLS: i64[38] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 400, 
    1, 400, 2, 800, 398, 159200, 399, 159600, 399, 159600, 399, 159600, 
    399, 159600, 399, 159600, 399, 159600, 399, 159600, 0, 0, 0, 0, 
    200, 80000, 
];
let OPEN_WALKER_HASH: u64[1] = [
    0xD0AA6C3FEF142F21, 
];
let HOTSPOT_SEEDS: u64[6] = [
    0x0000000000000000, 0x0000000000000001, 0x000000000000002A, 0x1234567890ABCDEF, 
    0xFFFFFFFFFFFFFFFF, 0x0000000001352962, 
];
let OPEN_HOTSPOT_BITS: u64[384] = [
    0x40C080E60D126828, 0x40B11FC08154C59D, 0x40BDA77C55090674, 0x40B30FBAAC0BB7B9, 
    0x40C0854A941A5798, 0x40B0EDEC996994DC, 0x40BFFA9869197EAE, 0x40B830A314AC4D0E, 
    0x40BA81B592FA1892, 0x40C146BC0CD75208, 0x40BFE6A91229E618, 0x40BD4344600D6040, 
    0x40C0BDC82FB2C0B9, 0x40B1A6B7974616FA, 0x40C0E6685FA4EC17, 0x40BD5D9DDCC812A6, 
    0x40BD3A6B4DD0646C, 0x40B9E30B59237190, 0x40B3E7187B46A51A, 0x40C07DE966EA91B5, 
    0x40B4B6EC48DA53B8, 0x40B54B07E354CEB8, 0x40A241A7EDD72A6D, 0x40B389465AD27322, 
    0x409732F8FE0E3E90, 0x40AF1C2E6FC4EDA7, 0x4086121F3032D6C4, 0x4090F36BF92D5538, 
    0x40A9930EFD826820, 0x40870A0E45CB7283, 0x40867992CD665E60, 0x408D9056BC99CDF6, 
    0x408F39F602ECEB30, 0x40A7C1B7394CA298, 0x409CC6ED7C0758C7, 0x40B72021A2032E9F, 
    0x40AB7592EAB52A03, 0x40AACBF25E78F135, 0x40B4F0CB2B197768, 0x4090A4B5CDADB672, 
    0x40AD5952A12C2F7E, 0x40A34BDB199BB950, 0x40B943643730044E, 0x409282986080D68F, 
    0x40B3AA9D0AA88859, 0x40ADD8C92F4A78DE, 0x40BB6D0013CF34DD, 0x409890E48A3CBA22, 
    0x40B101A8C5573C24, 0x408906B0504A6480, 0x409BFC9D755E1EBE, 0x40A271A66ED04B64, 
    0x409B0A50F9F14C52, 0x40B4F036A4DB4186, 0x40934126B84F6C80, 0x40A826F58640A7D6, 
    0x40AEE48A055F25A8, 0x409C98D12CE0BD56, 0x40BA6C01EDF15BD4, 0x408856B2BBDA5FD2, 
    0x40BCDA2067FECEBD, 0x40AD033F07B72B5C, 0x40C118E301A668D2, 0x40B20B111EA5C05D, 
    0x40BC67FFB026E18A, 0x40B39374CB809F48, 0x40C0C04A467F05BA, 0x40A20BECEB24935D, 
    0x40B78AE41A266773, 0x40AE659FCB2DBB6A, 0x40B71CC3A385B0B0, 0x40BAE8CA43C44E64, 
    0x40B8319030EBFBCC, 0x40C1D200DF4AF474, 0x40AB2CEB6D1EC3E8, 0x40C0CBFD40EAFA5C, 
    0x40A2629CFED8998E, 0x40BDC3024D7F7C80, 0x4099636C9A86B6B0, 0x40BC59B2351A763F, 
    0x40B0C62DA8F6914F, 0x40C0D97329911006, 0x40BC468149DD67D6, 0x40C1F91643774F55, 
    0x40C1B8CDB309F33D, 0x40C088B80AB55D02, 0x40C1AED6C75F67A1, 0x40B5DB2E97A30A0B, 
    0x40BC64EDF0FA197C, 0x40B091D3C9A1F9D6, 0x40BCD1EF875CC9EA, 0x40BC47D8A3CC3D5A, 
    0x40B2E918759364F8, 0x40C1449DEE9E8B94, 0x409DD68DF0FAEF60, 0x40C2836D64A23145, 
    0x40AE5B9AD83B6D92, 0x40BC5FFBF3F4A2A2, 0x40B83696DF608324, 0x40B4E938873AD694, 
    0x40C0299CDFC330F7, 0x40A8E846D9570DF9, 0x40C0DD640BDE1F16, 0x40B4DC548E4C09C4, 
    0x40BCD284B1D5F5C6, 0x40B5F68164F9DF7B, 0x40BF7B0785C4526B, 0x40A5196A1C68B6FB, 
    0x40B6427ED7610BF9, 0x408A8A07E6B5BD72, 0x40BAB46FE77F7AAC, 0x40AC521DB5FD3652, 
    0x40BEFE7DD46EFDB6, 0x408A09E1046AF33C, 0x40BFF53BD36992D0, 0x408EFFBD78478100, 
    0x40BFEBA6A9FB5844, 0x40A78008CBEC8EC8, 0x40BFC52D7714CC78, 0x409A69B25F70BF80, 
    0x40B9C2B5B05A8C20, 0x40B0A9E86F81DB00, 0x40BA55BAC1391D6B, 0x40BC5E4DA6213D58, 
    0x40C18A87B7C1D772, 0x40B491F50DFAC5E2, 0x40C09D9767FE56E9, 0x40BEB135C7A95D04, 
    0x40B5DF0DDE83B0BA, 0x40BC2C092B321A68, 0x40C0B2B318DDEF84, 0x40BA0C7835AFCCD8, 
    0x40B662DF06816A56, 0x40BE100A1A7D60FA, 0x40A6C1E86882C00C, 0x40C10AA4396BE28F, 
    0x40A8A77BBCCBC373, 0x40B6671F9ADF3648, 0x40B4BC227D146AAE, 0x40AC7AACF189270A, 
    0x40A2472D905E5330, 0x40A9181ACF03E73F, 0x409A2F38650D973D, 0x40B7F9B22F582214, 
    0x40A37D32DB01751E, 0x40A96730ECD47BBE, 0x408E8C242B2FF2C0, 0x40B35731DEA6058F, 
    0x40A2A82A47F40FEC, 0x40A844702864F889, 0x409751E30B073520, 0x40AED0A1EC571C43, 
    0x40A32C38A652C850, 0x40AA696B5C6B0D85, 0x409469517D5F05B0, 0x40B1CB6E4B3CFE66, 
    0x40A5E0A041A3B2E5, 0x40BBF4F8B08F2783, 0x408E34A3F44F3854, 0x40B2AEA542473358, 
    0x40A0E82BDC9F080E, 0x409FC00D23C4A028, 0x408C9F32E6B84104, 0x409A7FFBE6E48EF0, 
    0x40A8AB9620282306, 0x409445E333549530, 0x40B70FD1A797747C, 0x40A3930240E5BF82, 
    0x40C0A3E5005459C6, 0x40AF0C268972943C, 0x40B590CB523EEB6E, 0x40AFA7749208F11F, 
    0x40BDF32B92A4D8D6, 0x40B803B160B3949C, 0x40BB41A0C4F5A37E, 0x40C1B5AFBBFF4CE8, 
    0x40C1E29CE149D6CC, 0x40C1A9A3FABF71B3, 0x40B81B7A583EF27E, 0x40C11799C5CCB4A6, 
    0x40B57674C3B615B6, 0x40B6C497B9451A31, 0x40C05EEA528341C9, 0x40B9F2E1FB1A75B4, 
    0x40BDC2783E748D4C, 0x40B9C86ED46D9139, 0x40B42FD7F7497ABA, 0x40B305FD82806D4F, 
    0x40A4521AFA1E7CFD, 0x40A9EA200E07DA42, 0x4088D205E0789D80, 0x40B4034E0EFA001B, 
    0x40A757FA63460AE8, 0x40B8656A1E02862F, 0x40A6DC978E53AF45, 0x40C20E63DACEDCFE, 
    0x408FEB5A9923FD00, 0x40C0F7908116F68B, 0x40A664B3EA68E034, 0x40BEC23EA5CC71C6, 
    0x40A6222D78ABBC35, 0x40B30A6DDB0136B0, 0x40AFD99494633A5A, 0x40A0C0BEEF6DC377, 
    0x40A4600C517A8D05, 0x4096FDF3423BB6B0, 0x40B1C2B914BC5EA4, 0x409C67BB6650FBC0, 
    0x40AD6EEBEA75E044, 0x40A03E2ECC22AF78, 0x40AF707CF39273B1, 0x40B3CC14E31AC09A, 
    0x40A26A9CF4DEC7FC, 0x40A41BA60B573290, 0x40B12BE86576E2F2, 0x408398DE18BF1F00, 
    0x40B768BB572B6CA0, 0x40A6C136A3B4A570, 0x40B22049B128096F, 0x40B5D675A02AC8C2, 
    0x40B874CEDB223436, 0x40BFB31EE7243623, 0x40C0D57B460152B5, 0x40B874A36BB4C581, 
    0x40BE8D3ED018A2FC, 0x40B258333828E26A, 0x40BACCFB126D7BD1, 0x40BD725D02258402, 
    0x40C15E5F04C7EC96, 0x40C21331B80AC227, 0x40BD5F4D2CFC549C, 0x40BBA6778CFEA366, 
    0x40C0F914FBA4D76D, 0x40B759245D823C6A, 0x40B8BF3D1434624C, 0x40BE9BB95445837F, 
    0x40C15D7104276BA2, 0x40C25F76C6444C37, 0x40B9904B627AA09A, 0x40BD71D4C9A622F6, 
    0x40C00F8BDEBEEDF0, 0x40C187F086D4A844, 0x40BEC722C2E78F22, 0x40C003B3259D93D8, 
    0x40C18FADF318EC9A, 0x40B7C64BBBC10104, 0x40B790B60EE16AC8, 0x40B5D5E7E070D544, 
    0x40C11C10DC3DDA04, 0x40BAB76062403CC0, 0x40C1323A0F084AB3, 0x40ADFF68686AD1C3, 
    0x40B6F0EA4974E5FF, 0x40A904EA660CB057, 0x40B4C64FDE367B22, 0x40874EA8CCECF0C0, 
    0x40BC06157B0E84AC, 0x409E4CC62E45DFCC, 0x40B9EDDCC41F037D, 0x40B31AE1DD48F2C0, 
    0x40B3644033D6B1B6, 0x40BCD4AA90828CA1, 0x40BEC702EE526C34, 0x40BF9AB73D30F598, 
    0x40C1C1E9280C8EE7, 0x40B6F9150112CD99, 0x40C2324464830E37, 0x40C13B14DD5F5BF2, 
    0x40C1148C14D854B5, 0x40B754B24E7C1A98, 0x40BBE2B630C99EDB, 0x40C09D3033329537, 
    0x40B34451ACAEA83C, 0x40B949AF94264B9C, 0x40B68B11B40845D0, 0x40C245066A07081A, 
    0x40A5ABF569461E19, 0x40C287143CFCC847, 0x4092FD99996E85D0, 0x40C208F9003CDEE7, 
    0x40A591D34A087A44, 0x40C14CD9343362DC, 0x40935180955E1385, 0x40B881F14A5AB6C1, 
    0x40A06B44B9F76DFA, 0x40C1DD3A3B466F78, 0x40B18879CF92EEE8, 0x40BF6422018CDBEE, 
    0x409746B3D4A014DC, 0x40BFB8F84619A519, 0x40AF26E8F6E76AF0, 0x40C200AFFE5D7B65, 
    0x40A66147A663F3AE, 0x40B9236AEC3B509C, 0x40B67D70F2BAA4CD, 0x40B6089F1E614669, 
    0x40C07F752C4E89FB, 0x40BB39CE10A696EC, 0x40B781D4AEA1D352, 0x40B459406C47015C, 
    0x40ADE92EB8F5D507, 0x40A8AC324E764470, 0x40B96CC148754072, 0x40B199F4E6963020, 
    0x40B767B7723CC92C, 0x40BD2510E4E9297E, 0x40B6D09813BC6B00, 0x40B170DFEF734353, 
    0x40B9683559495678, 0x40980CC539FDF99A, 0x40C22D5A74AF1818, 0x40809A952E99AAA0, 
    0x40C029F5D90E5A2C, 0x40A9AC0FA631C778, 0x40C19E28603E13F6, 0x408361300590DF20, 
    0x40C055FF12061F3F, 0x40A6B73601964930, 0x40B99CA09E82107A, 0x4080092D674AB934, 
    0x40BBF6A4C9DCB37E, 0x40AAC3A80D8F3238, 0x40B45AB7B5BDA9A8, 0x4091E1036C897842, 
    0x40A79F088990B291, 0x40A8FB292B648440, 0x40B69F5A6B4FBB12, 0x40B102C45EB7F63E, 
    0x40B57146FDA18007, 0x40BCAB851FDC3759, 0x40B644507CCC3235, 0x40B0FAF3B6376654, 
    0x40C00A9E8D3708A1, 0x40B7619D0F47C655, 0x40B493473F15611A, 0x40B52AC3CACD0913, 
    0x40BAE9C585323324, 0x40BF0628929138DA, 0x40B9388992E120A2, 0x40BF9949CE4CA4E6, 
    0x40BB09CD79CDD2B9, 0x40B40596264BE823, 0x40B54874BF41027F, 0x40A3A09B3ADE672E, 
    0x40B0337021F7A1FF, 0x40B45F83BE7A843E, 0x40BA4E9F736A7CDE, 0x40BA4E390B9B877B, 
    0x40C0D1295405F567, 0x40C1B9C4AA3AFBFF, 0x40B5EBBA577774A6, 0x40C18BDDA1ABED09, 
    0x40C0B62C44615627, 0x40C06CF99A0F6865, 0x40B9800801265726, 0x40C05DD11E2FC144, 
    0x40BDEAB04F4B14D9, 0x40BEA1964B169CE4, 0x40C245BDF9A99187, 0x40C0F62F71870B40, 
    0x40BF8B8E8B118398, 0x40BDB25E43FAFEAA, 0x40BF1C9FB661A158, 0x40BF9BB97D378FC2, 
    0x40C2223D816230FB, 0x40B515A937C1123E, 0x40BF86DF3F86A21D, 0x40A4BC30A170968B, 
    0x40B48671738965F8, 0x409953247361D498, 0x40BCD19FB35A2392, 0x40976AB0F1988700, 
    0x40C0F5E5BAA41E68, 0x40A06D37F50808E2, 0x40C09FBAFDB0C346, 0x40B3E9A7C6822A06, 
    0x40BD899A39513060, 0x40B15798AF54F765, 0x40B47C355F34B022, 0x40A3CCD8A52864F8, 
    0x40BFBDAD3068D356, 0x40AA52BF2F4C0B3E, 0x40BA6C70ACA9C108, 0x40B79AC47520D46A, 
];
let OPEN_HOTSPOT_HASHES: u64[6] = [
    0x326AE7970FBDE015, 0x37B04B26615E922B, 0x2851F64A05A6EDF1, 0xCA2C8603BF61D40E, 
    0xCDE0282CB14727CF, 0x26E03034176955FE, 
];
let OPEN_SUMMARY: u64[6] = [
    0x33B37CBF924C8825, 0x000000000000000F, 0x000000000000000F, 0x0000000000000001, 
    0x06FA5EB07A6B4E73, 0x20775BF13E186BA5, 
];
let VARIANT_ACCEPTED: u8[32] = [
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 
    0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x01, 
];
let VARIANT_SUMMARIES: u64[128] = [
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000002, 0x0000000000000000, 
    0xEC2F5E8276D3FD25, 0x0000000000000003, 0x0000000000000002, 0x0000000000000000, 
    0x33B37CBF924C8825, 0x000000000000000F, 0x0000000000000002, 0x0000000000000001, 
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000002, 0x0000000000000000, 
    0x33B37CBF924C8825, 0x000000000000000F, 0x000000000000000F, 0x0000000000000001, 
    0x6742C34E0F6208A5, 0x000000000000000F, 0x000000000000000F, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000003, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000003, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000001, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x0000000000000007, 0x0000000000000001, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x000000000000000F, 0x000000000000000F, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x000000000000000F, 0x000000000000000F, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000003, 0x0000000000000000, 
    0x6742C34E0F6208A5, 0x000000000000000F, 0x000000000000000F, 0x0000000000000000, 
    0xEC2F5E8276D3FD25, 0x0000000000000002, 0x0000000000000002, 0x0000000000000000, 
];
let MAP_A_HOTSPOT_BITS: u64[256] = [
    0x40A0219F2057F6B0, 0x40BD13EB440AAD85, 0x409B730A990CA600, 0x40B918BC211AB136, 
    0x40A15E117D08CAD0, 0x40B7BD22EB88CA38, 0x40A38E2A4A6A6E04, 0x40A82478EE9E7E5B, 
    0x40AA232387B2DF9C, 0x40B751827CAC1C80, 0x40B39A9FDA322E9E, 0x40AB2EB413CACCF7, 
    0x40AC03B15B556552, 0x40B7E318896A6D47, 0x40995BEB046A11D2, 0x40AE0CB94F5EFF58, 
    0x40B0F8F615B63C28, 0x40A4322C5F8EB62D, 0x40BC250FAA6A9BC8, 0x40AB450F95230B8B, 
    0x40BD39DC37D0E6E4, 0x40B94DBBC8374E79, 0x40B197B291C2EC72, 0x40B7E46BAFD24838, 
    0x40BC05051417D015, 0x40BD3D9FCDD9F204, 0x40C15953A580ACB2, 0x40BF7CE601A670A1, 
    0x40BD057564EFF4EC, 0x40C258A4B2A68BFA, 0x40C03716380E9F98, 0x40B97B07E78567FB, 
    0x40C108D4D001E2F0, 0x40C1261895263167, 0x40BC7BA3298E6E12, 0x40C1B32F007D1C43, 
    0x40BF2425FD7CCAB7, 0x40B7FC91AA34B488, 0x40B5EB9D4F198445, 0x40B0C11D98D710B9, 
    0x40C039649704AFC5, 0x40A7370B9579F26A, 0x40BA7051674F1F32, 0x40B5AB01A262A456, 
    0x40C197D30ACCD856, 0x40ABBD52147859C1, 0x40C0904C14F35605, 0x40B7FDE9C3EAC403, 
    0x40C03EBEA38AAFB4, 0x40C1D8BCED399E8E, 0x40C215B8D9A3CA31, 0x40BB663D77974560, 
    0x40BB63E117EA3700, 0x40B68783C770FA22, 0x40C14D05F74B3F11, 0x40AA95B04E94BFA8, 
    0x40BF6E6979EB7C14, 0x4093A037E1AFA7DC, 0x40C246D8D8BF7059, 0x40ADA8B5681ECA17, 
    0x40C22281B142F97A, 0x40898DA731ECB96C, 0x40B88D4389FF4882, 0x40885772A929869F, 
    0x40C03C0A9049565B, 0x40A75D7018A62A0A, 0x40C0355BBD66EAB4, 0x40B2C50756118EB5, 
    0x40BFEDA97EA03A39, 0x409C3E8B80D72B76, 0x40C15694E0B88B18, 0x40B273FBFE22D699, 
    0x40C19792C1FECC44, 0x409E4CA5F89811AA, 0x40B9A20228F18E00, 0x4088F83653149DA0, 
    0x40BBFF6BA96BC077, 0x40A88680A135F304, 0x40B07D4071F55D32, 0x40A41AF946C1DE44, 
    0x4093173F1BA3CAAC, 0x40A48EE3510A59D0, 0x40A5A8B96E23D138, 0x40A604A4B1D001F0, 
    0x40B429A1601DCA7B, 0x40B2188AE55346B7, 0x40A151BC02CC97F7, 0x40AFB703840566D2, 
    0x4097B530F32FF5F0, 0x40B4AE2631ECE715, 0x408702C8081AE185, 0x40BFFEB81394BF01, 
    0x40A11819FCB28551, 0x40B5BD59D19BCB28, 0x4087C3C2710530AA, 0x40C005F4EEB94E9D, 
    0x40A737992E7B98FE, 0x40B8209828C46AAA, 0x409C4CC5D4616B64, 0x40AAA46139C7BA64, 
    0x40B08953D104133E, 0x4099A058A0E05EBA, 0x40B01AE315AD5C82, 0x40B21E0D927D9240, 
    0x40998C1F46D65F6A, 0x40A72327B3FDCAA0, 0x40A3A6D453C8E1F3, 0x40B6C57D862E319E, 
    0x40AB053CDDB51E29, 0x40C0F2AE2CBAEBB1, 0x40A3BB4E28398B3E, 0x40B6C21EB557EDB0, 
    0x40A3F4C5829CDA4C, 0x40C13CFDBDBCA468, 0x40B176EAB1914748, 0x40B975F8FE2B8A3E, 
    0x40A6AA872193BE30, 0x40C1B948F4A998CA, 0x40AB853FFE753902, 0x40B7FB9FA15CBBB1, 
    0x40881F4A26D48144, 0x40B34E4DDE9A50D4, 0x4081AFC186A408A0, 0x40BEF3375A81D796, 
    0x4097CECE6F8AA329, 0x40C014E2112FAD06, 0x40ADD460EFD76974, 0x40B89D11262E4E27, 
    0x40C20B832C10D790, 0x40B1933BA2D7385C, 0x40C0BF9ED49AF5AC, 0x40BD00E06AAD66D0, 
    0x40C259047EB9A00C, 0x40B1BAC6B1BF829B, 0x40B9717B16B76AD9, 0x40B500DF93B89478, 
    0x40BF4776D83182E0, 0x40BF2A69F90ABD95, 0x40C01B4148258D13, 0x40C1F13926543C05, 
    0x40C0CF8E97A77C39, 0x40BE25969BA86BEA, 0x40BCE12FB42C186C, 0x40BDFB2374FB876F, 
    0x40B1996A6BD328B2, 0x40BACE41189A0C1F, 0x40B1782732F496B3, 0x40AE2CE09B9DA213, 
    0x40B653DAC0D055C6, 0x4091B187AA11F054, 0x40B097169F5BFF1C, 0x40A366F4BB82A6A4, 
    0x40A4284D40045283, 0x408F963BFD6EA000, 0x40994F8B895C085A, 0x40AE19E29354EB2F, 
    0x40AC874BB2F2BEE1, 0x40B7AC30D76F6D47, 0x40A1CC69F9CBB5C0, 0x40C10BAAED2DA2C9, 
    0x4090D2DF98BDC6B0, 0x40C06F0A9770B9AC, 0x40AC60B9B493CD48, 0x40C19B5B4C6DBBDD, 
    0x40B9822259E47BA2, 0x40C0171DEB36A771, 0x40C0E9D1D86589A6, 0x40B7ED2146F32836, 
    0x40BDBCF0A59AA374, 0x40BCCE99C8C28FB2, 0x40BB92563A5C3897, 0x40B14A4F7C1E996F, 
    0x40B961628A7229E0, 0x40BCCD663E0690D2, 0x40AD754D74116E2A, 0x40B7EA6E2935B0A7, 
    0x40B74557E8CA22B7, 0x40BFF04C9B47B5A0, 0x40BC7B497378F707, 0x40B5712ECD47DF37, 
    0x40C254E40CCA9F71, 0x40BCDB99B76F9A00, 0x40BCA915A49774B0, 0x40B53A7C0E252854, 
    0x40B3B870C2F78BBE, 0x40BCCE19A048C01C, 0x40BAF56B2D8386DB, 0x40B396C3502D60DB, 
    0x40B9F04D93D19513, 0x409FA897A98199F4, 0x40C26139BFA520EE, 0x40A41F4B57545CA2, 
    0x40BBE9C5C689FFCE, 0x40B1BF310751A6D2, 0x40C26A72D8C12C68, 0x40B8A4E9CE3FF1C7, 
    0x40C06322772B41DF, 0x40AB4CE2032DE06A, 0x40C24ED8B68DF4B9, 0x40B8B8ACB208202A, 
    0x40BB5A23CF81795E, 0x40BFE5FDF7BEE67A, 0x40BC2B4064839E16, 0x40BEA14E04B4ECE0, 
    0x40C1DBA43472D04C, 0x40C21406BE2F98CA, 0x40BB495D484B2C9C, 0x40C1556C9181140A, 
    0x40C08263A97139B9, 0x40B8723AA5EA8876, 0x40C1B8D0FFC92596, 0x40C1F4A431B9F974, 
    0x40C149D03516D00C, 0x40B8F866EDDC36B9, 0x40C1FBEE73D9FA6E, 0x40C24D968FC15F74, 
    0x40C092A564AF25F6, 0x40BA3D244FA0D40A, 0x40C165DEBBEBD37C, 0x40C21139B6106739, 
    0x40C24E2EA1761CC8, 0x40B88EA6056E3976, 0x40C0DDA580055793, 0x40C1F558C5FF1A48, 
    0x40B8D77615C7BE74, 0x40BEAAAC693786C4, 0x40C1D4E86D777FFE, 0x40C194E8CE837A52, 
    0x40BAF8B730F25968, 0x40C277D7E95F4CC8, 0x40BDF242649DF5C6, 0x40B999F45217AAE7, 
    0x40B35B6EEDF50C02, 0x40BE9F07F79A419C, 0x40AC8BB9E02FD9F2, 0x40C08502FB71F9BB, 
    0x40B3EB47BBE75664, 0x40B6C530696C9A14, 0x40BE978DA5A214D4, 0x40BB9C033BCA202E, 
    0x40BA94F5DE11B1B5, 0x40C1CC8D3AFD3EA7, 0x40C0A204D63AF1B3, 0x40BCFEB5D7135EB8, 
    0x40B75B0690DD0DDA, 0x40C19FE9A57C3D5F, 0x40A9A3E5FAFF76EA, 0x40C0EB3E2C994D15, 
    0x40B36F43AB2B6A44, 0x40BEB516B2036EB6, 0x40A3BDB7BD120A58, 0x40C25EAA010EE268, 
    0x409AB1860BA507AD, 0x40B9772351A6DD6E, 0x4091E99B21D36630, 0x40B041380AC291EE, 
];
let MAP_A_HOTSPOT_HASHES: u64[6] = [
    0x4F71DB06F7AB2418, 0x44FF62C22591CF95, 0xA93505AF115B55BC, 0x30082B13391FF62F, 
    0x96C7B34CDB1FA561, 0x68320B35F5D8EB21, 
];
let MAP_A_SUMMARY: u64[6] = [
    0x6742C34E0F6208A5, 0x0000000000000003, 0x0000000000000002, 0x0000000000000000, 
    0x0A90F60FCFC140AA, 0x445E16121E186BA5, 
];
let MAP_B_HOTSPOT_HASHES: u64[6] = [
    0x06071967D7E1184B, 0x30DB2B126C7CED25, 0x9CCB6D926C7CED25, 0xC628DC526C7CED25, 
    0x3F0067526C7CED25, 0xA1662F126C7CED25, 
];
let MAP_B_SUMMARY: u64[6] = [
    0xEC2F5E8276D3FD25, 0x0000000000000003, 0x0000000000000002, 0x0000000000000000, 
    0x06FA5EB07A6B4E73, 0x83E014E73E186BA5, 
];
let MAP_C_HOTSPOT_HASHES: u64[2] = [
    0xFF4857B2FCE0B35C, 0x45172310F6E4843A, 
];
let MAP_C_SUMMARY: u64[6] = [
    0x33B37CBF924C8825, 0x000000000000000F, 0x0000000000000002, 0x0000000000000001, 
    0x06FA5EB07A6B4E73, 0x9CC08A5B354B0935, 
];
let TIDEPOOL_HOTSPOT_HASHES: u64[6] = [
    0x3722B4579ACC31E2, 0xDD8B69BAE2F7E81B, 0xD29EF5C3065D7E7E, 0xDE7B0ECBAC9AF2E7, 
    0xD7B0A20434044F1E, 0x943C37D3CEFF374E, 
];
let TIDEPOOL_SUMMARY: u64[6] = [
    0x9D43A85DC6017A72, 0x0000000000000003, 0x0000000000000002, 0x0000000000000000, 
    0x03EE1B0BCBF7705B, 0x7EA2F0645E186BA5, 
];
let SNAP_TIE_CASES: u64[20] = [
    0x4070680000000000, 0x4070680000000000, 0x4070680000000000, 0x406A900000000000, 
    0x4070680000000000, 0x406F400000000000, 0x4070680000000000, 0x406A900000000000, 
    0x406F400000000000, 0x4070680000000000, 0x406A900000000000, 0x4070680000000000, 
    0x40C3878000000000, 0x40C3878000000000, 0x4073880000000000, 0x4070680000000000, 
    0x4072C00000000000, 0x4072C00000000000, 0x4073880000000000, 0x4070680000000000, 
];
let ROLL_TABLE_HASH: u64[1] = [
    0xAC0B0FECC0E35F84, 
];
let CORE_NUMBERS: u64[15] = [
    0x0000000000000014, 0x0000000000000002, 0x00000000000004B0, 0x0000000000000258, 
    0x0000000000000001, 0x00000000000000FA, 0x0000000000000005, 0x0000000000000064, 
    0x0000000000000019, 0x0000000000000028, 0x0000000000000064, 0x0000000000000009, 
    0x00000000000003E8, 0x0000000000000001, 0x0000000000002710, 
];
