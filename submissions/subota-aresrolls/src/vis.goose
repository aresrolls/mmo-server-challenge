namespace vis;
import std;
import math;
import row;
import shim;

let WORLD_SIZE = 10000;
let CELL_SIZE = 32;
let GRID_SIDE = WORLD_SIZE / CELL_SIZE + 1;
let CELL_COUNT = GRID_SIDE * GRID_SIDE;
let CELL_START_COUNT = CELL_COUNT + 2;

let ROW_CAPACITY = 65536;
let SLOT_COUNT = 65536;
let SLOT_MASK = 0xFFFF;
let NO_ID = 0xFFFFFFFF;
let RECORD_SIZE = 13;

let SURVEY_PERIOD = 4;
let HISTORY_DEPTH = SURVEY_PERIOD + 1;
let HISTORY_SIZE = HISTORY_DEPTH * SLOT_COUNT;

let SURVEY_RADIUS = 150.0;
let NEARBY_RADIUS = 50.0;
let SURVEY_RADIUS_SQUARED = SURVEY_RADIUS * SURVEY_RADIUS;
let NEARBY_RADIUS_SQUARED = NEARBY_RADIUS * NEARBY_RADIUS;
let GEOMETRY_MARGIN = 0.05;

let ABSENT_COORDINATE = 1.0e15;
let ABSENT_THRESHOLD = 1.0e14;

let LOOSE_CAPACITY = ROW_CAPACITY;
let DEPARTED_CAPACITY = SURVEY_PERIOD * ROW_CAPACITY;
let PICK_CAPACITY = ROW_CAPACITY + shim::PICK_SLACK;
let VECTOR_ROWS_MIN = 8;

type Row = board::Row;

struct Departure { id: u32, epoch: i64 }

struct Run { start: u32, count: u32 }

root struct Index {
    epoch:             i64      = -1,
    row_count:         i64      = 0,
    drift:             f32      = 0.0,
    vector:            bool     = false,
    rows:              Row[ROW_CAPACITY]       = [Row { 0, 0.0, 0.0, 0 }; ROW_CAPACITY],
    xs:                f32[ROW_CAPACITY]       = [0.0; ROW_CAPACITY],
    ys:                f32[ROW_CAPACITY]       = [0.0; ROW_CAPACITY],
    old_xs:            f32[ROW_CAPACITY]       = [0.0; ROW_CAPACITY],
    old_ys:            f32[ROW_CAPACITY]       = [0.0; ROW_CAPACITY],
    cell_keys:         u32[ROW_CAPACITY]       = [0; ROW_CAPACITY],
    cell_starts:       u32[CELL_START_COUNT]   = [0; CELL_START_COUNT],
    newborn_positions: u32[..ROW_CAPACITY]     = [],
    departed:          Departure[..DEPARTED_CAPACITY] = [],
    previous_ids:      u32[..ROW_CAPACITY]     = [],
    history_ids:       u32[HISTORY_SIZE]       = [NO_ID; HISTORY_SIZE],
    history_xs:        f32[HISTORY_SIZE]       = [0.0; HISTORY_SIZE],
    history_ys:        f32[HISTORY_SIZE]       = [0.0; HISTORY_SIZE],
    birth_epochs:      i64[SLOT_COUNT]         = [0; SLOT_COUNT],
    positions_by_slot: u32[SLOT_COUNT]         = [0; SLOT_COUNT],
}

root struct Selection {
    survey:       bool     = false,
    record_total: i64      = 0,
    loose_count:  i64      = 0,
    runs:         Run[..ROW_CAPACITY]                     = [],
    enter_ids:    u32[..ROW_CAPACITY]                     = [],
    leave_ids:    u32[..DEPARTED_CAPACITY + ROW_CAPACITY] = [],
    loose:        Row[LOOSE_CAPACITY]                     = [Row { 0, 0.0, 0.0, 0 }; LOOSE_CAPACITY],
    picks:        u32[PICK_CAPACITY]                      = [0; PICK_CAPACITY],
}

struct Viewer {
    position:    i64,
    slot:        i64,
    x:           f32,
    y:           f32,
    old_x:       f32,
    old_y:       f32,
    established: bool,
}

inline fn cell_of(coordinate: f32) -> i64 {
    clamp((coordinate * (1.0 / CELL_SIZE)) as! i64, 0, GRID_SIDE - 1)
}

inline fn history_base(index: Index&, age: i64) -> i64 {
    ((index.epoch - age) % HISTORY_DEPTH) * SLOT_COUNT
}

inline fn slot_of(id: u32) -> i64 { id & SLOT_MASK }

fn rebuild(index: Index&, board: const Row[:]) {
    let count = board.len;
    assert(count <= ROW_CAPACITY);
    index.epoch += 1;
    let epoch = index.epoch;
    let now_base = history_base(index, 0);
    let recent_base = history_base(index, 1);
    let old_base = history_base(index, SURVEY_PERIOD);

    let now_ids = index.history_ids[now_base..now_base + SLOT_COUNT];
    let now_xs = index.history_xs[now_base..now_base + SLOT_COUNT];
    let now_ys = index.history_ys[now_base..now_base + SLOT_COUNT];
    let starts = index.cell_starts[..CELL_START_COUNT];
    let keys = index.cell_keys[..count];
    assert(now_ids.len == SLOT_COUNT && now_xs.len == SLOT_COUNT && now_ys.len == SLOT_COUNT);
    assert(starts.len == CELL_START_COUNT && keys.len == count);
    for &id in now_ids { id = NO_ID; }
    for &start in starts { start = 0; }
    for row, i in board {
        let slot = slot_of(row.id);
        assert(row.id != NO_ID && now_ids[slot] == NO_ID);
        now_ids[slot] = row.id;
        now_xs[slot] = row.x;
        now_ys[slot] = row.y;
        let key = cell_of(row.y) * GRID_SIDE + cell_of(row.x);
        keys[i] = key as u32;
        starts[key + 2] += 1;
    }
    for k in 2..CELL_START_COUNT { starts[k] += starts[k - 1]; }

    let recent_ids = index.history_ids[recent_base..recent_base + SLOT_COUNT];
    let old_ids = index.history_ids[old_base..old_base + SLOT_COUNT];
    let old_xs = index.history_xs[old_base..old_base + SLOT_COUNT];
    let old_ys = index.history_ys[old_base..old_base + SLOT_COUNT];
    assert(recent_ids.len == SLOT_COUNT && old_ids.len == SLOT_COUNT && old_xs.len == SLOT_COUNT && old_ys.len == SLOT_COUNT);
    index.newborn_positions.clear();
    var drift_squared: f32 = 0.0;
    for row, i in board {
        let slot = slot_of(row.id);
        let cursor = keys[i] as i64 + 1;
        let position = starts[cursor] as i64;
        starts[cursor] = (position + 1) as u32;
        index.rows[position] = row;
        index.xs[position] = row.x;
        index.ys[position] = row.y;
        if old_ids[slot] == row.id {
            let old_x = old_xs[slot];
            let old_y = old_ys[slot];
            index.old_xs[position] = old_x;
            index.old_ys[position] = old_y;
            let dx = row.x - old_x;
            let dy = row.y - old_y;
            drift_squared = max(drift_squared, dx * dx + dy * dy);
        } else {
            index.old_xs[position] = ABSENT_COORDINATE;
            index.old_ys[position] = ABSENT_COORDINATE;
            index.newborn_positions.push(position as u32);
        }
        if recent_ids[slot] != row.id { index.birth_epochs[slot] = epoch; }
        index.positions_by_slot[slot] = position as u32;
    }
    index.row_count = count;
    index.drift = sqrt(drift_squared);

    var kept = 0;
    for i in index.departed.len {
        let departure = index.departed[i];
        if departure.epoch > epoch - SURVEY_PERIOD {
            index.departed[kept] = departure;
            kept += 1;
        }
    }
    index.departed.resize(kept);
    for id in index.previous_ids {
        if now_ids[slot_of(id)] != id { index.departed.push(Departure { id: id, epoch: epoch }); }
    }
    index.previous_ids.clear();
    for row in board { index.previous_ids.push(row.id); }
}

inline fn id_at(index: Index&, position: i64) -> u32 { index.rows[position].id }

fn position_of(index: Index&, id: u32) -> i64 {
    let slot = slot_of(id);
    guard index.epoch >= 0 && index.history_ids[history_base(index, 0) + slot] == id else { return -1; }
    return index.positions_by_slot[slot];
}

inline fn survey_age(index: Index&, slot: i64) -> i64 {
    (index.epoch - index.birth_epochs[slot]) % SURVEY_PERIOD
}

fn surveys_now(index: Index&, position: i64) -> bool {
    survey_age(index, slot_of(index.rows[position].id)) == 0
}

inline fn add_run(selection: Selection&, first: i64, last: i64) {
    guard first < last else { return; }
    selection.record_total += last - first;
    let count = selection.runs.len;
    if count > 0 && selection.runs[count - 1].start as i64 + selection.runs[count - 1].count == first {
        selection.runs[count - 1].count += (last - first) as u32;
    } else {
        selection.runs.push(Run { start: first as u32, count: (last - first) as u32 });
    }
}

inline fn add_run_without(selection: Selection&, first: i64, last: i64, excluded: i64) {
    if excluded >= first && excluded < last {
        add_run(selection, first, excluded);
        add_run(selection, excluded + 1, last);
    } else {
        add_run(selection, first, last);
    }
}

inline fn add_enter(selection: Selection&, id: u32) {
    selection.enter_ids.push(id);
}

inline fn add_leave(selection: Selection&, id: u32) {
    selection.leave_ids.push(id);
}

checkfree inline fn count_changed(xs: const f32[:], ys: const f32[:], old_xs: const f32[:], old_ys: const f32[:], viewer: Viewer) -> u32 {
    assert(ys.len == xs.len && old_xs.len == xs.len && old_ys.len == xs.len);
    var changed: u32 = 0;
    for i in xs.len {
        let dx = xs[i] - viewer.x;
        let dy = ys[i] - viewer.y;
        let old_dx = old_xs[i] - viewer.old_x;
        let old_dy = old_ys[i] - viewer.old_y;
        let now = dx * dx + dy * dy <= SURVEY_RADIUS_SQUARED;
        let before = old_dx * old_dx + old_dy * old_dy <= SURVEY_RADIUS_SQUARED;
        changed += if now != before { 1 } else { 0 };
    }
    return changed;
}

inline fn note_change(index: Index&, selection: Selection&, position: i64, now: bool, viewer: Viewer) {
    guard position != viewer.position else { return; }
    guard !(viewer.established && index.old_xs[position] > ABSENT_THRESHOLD) else { return; }
    if now { add_enter(selection, index.rows[position].id); } else { add_leave(selection, index.rows[position].id); }
}

fn note_changes(index: Index&, selection: Selection&, first: i64, last: i64, viewer: Viewer) {
    assert(first >= 0 && last <= index.xs.len && last <= index.ys.len && last <= index.old_xs.len && last <= index.old_ys.len);
    for i in first..last {
        let dx = index.xs[i] - viewer.x;
        let dy = index.ys[i] - viewer.y;
        let old_dx = index.old_xs[i] - viewer.old_x;
        let old_dy = index.old_ys[i] - viewer.old_y;
        let now = dx * dx + dy * dy <= SURVEY_RADIUS_SQUARED;
        let before = old_dx * old_dx + old_dy * old_dy <= SURVEY_RADIUS_SQUARED;
        if now != before { note_change(index, selection, i, now, viewer); }
    }
}

fn note_picked(index: Index&, selection: Selection&, first: i64, last: i64, viewer: Viewer) {
    let count = shim::changed(index.xs[first..last], index.ys[first..last], index.old_xs[first..last], index.old_ys[first..last],
        viewer.x, viewer.y, viewer.old_x, viewer.old_y, SURVEY_RADIUS_SQUARED, selection.picks);
    assert(count >= 0 && count <= last - first);
    for pick in selection.picks[..count] {
        note_change(index, selection, first + (pick & shim::PICK_INDEX), pick >= shim::PICK_NOW, viewer);
    }
}

inline fn watch(index: Index&, selection: Selection&, first: i64, last: i64, viewer: Viewer) {
    guard first < last else { return; }
    if index.vector && last - first >= VECTOR_ROWS_MIN {
        note_picked(index, selection, first, last, viewer);
        return;
    }
    let changed = count_changed(index.xs[first..last], index.ys[first..last], index.old_xs[first..last], index.old_ys[first..last], viewer);
    if changed > 0 { note_changes(index, selection, first, last, viewer); }
}

checkfree inline fn keep_inside(xs: const f32[:], ys: const f32[:], rows: const Row[:], loose: Row[:], x: f32, y: f32, limit: f32) -> i64 {
    assert(ys.len == xs.len && rows.len == xs.len && loose.len >= xs.len);
    var filled = 0;
    for i in xs.len {
        let dx = xs[i] - x;
        let dy = ys[i] - y;
        loose[filled] = rows[i];
        filled += if dx * dx + dy * dy <= limit { 1 } else { 0 };
    }
    return filled;
}

inline fn keep_picked(xs: const f32[:], ys: const f32[:], rows: const Row[:], loose: Row[:], picks: u32[:], x: f32, y: f32, limit: f32) -> i64 {
    let filled = shim::inside(xs, ys, x, y, limit, picks);
    assert(filled >= 0 && filled <= rows.len && filled <= loose.len && filled <= picks.len);
    for i in filled { loose[i] = rows[picks[i]]; }
    return filled;
}

inline fn gather(index: Index&, selection: Selection&, first: i64, last: i64, viewer: Viewer, limit: f32) {
    guard first < last else { return; }
    let room = selection.loose[selection.loose_count..selection.loose_count + (last - first)];
    let filled = if index.vector && last - first >= VECTOR_ROWS_MIN {
        keep_picked(index.xs[first..last], index.ys[first..last], index.rows[first..last], room, selection.picks, viewer.x, viewer.y, limit)
    } else {
        keep_inside(index.xs[first..last], index.ys[first..last], index.rows[first..last], room, viewer.x, viewer.y, limit)
    };
    selection.loose_count += filled;
    selection.record_total += filled;
}

inline fn gather_without(index: Index&, selection: Selection&, first: i64, last: i64, viewer: Viewer, limit: f32) {
    if viewer.position >= first && viewer.position < last {
        gather(index, selection, first, viewer.position, viewer, limit);
        gather(index, selection, viewer.position + 1, last, viewer, limit);
    } else {
        gather(index, selection, first, last, viewer, limit);
    }
}

inline fn band_gaps(row: i64, y: f32) -> f32, f32 {
    let low = row * CELL_SIZE - GEOMETRY_MARGIN;
    let high = (row + 1) * CELL_SIZE + GEOMETRY_MARGIN;
    let nearest:  f32 = if y < low { low - y } else if y > high { y - high } else { 0.0 };
    let farthest: f32 = max(y - low, high - y);
    return nearest, farthest;
}

inline fn touched_cells(x: f32, nearest: f32, radius: f32) -> i64, i64 {
    guard nearest < radius else { return 1, 0; }
    let half = sqrt(radius * radius - nearest * nearest);
    return cell_of(x - half), cell_of(x + half);
}

inline fn covered_cells(x: f32, farthest: f32, radius: f32) -> i64, i64 {
    guard farthest < radius else { return 1, 0; }
    let half = sqrt(radius * radius - farthest * farthest);
    let low = x - half;
    let high = x + half;
    let first = if low <= 0.0 { 0 } else { (low * (1.0 / CELL_SIZE)) as! i64 + 1 };
    let last = if high >= WORLD_SIZE { GRID_SIDE - 1 } else { (high * (1.0 / CELL_SIZE)) as! i64 - 1 };
    return first, last;
}

inline fn cell_start(index: Index&, row: i64, cell: i64) -> i64 {
    index.cell_starts[row * GRID_SIDE + cell]
}

fn was_told_since_survey(index: Index&, viewer_slot: i64, id: u32, ages: i64) -> bool {
    let slot = slot_of(id);
    for age in 1..ages + 1 {
        let base = history_base(index, age);
        if index.history_ids[base + slot] == id {
            let dx = index.history_xs[base + slot] - index.history_xs[base + viewer_slot];
            let dy = index.history_ys[base + slot] - index.history_ys[base + viewer_slot];
            if dx * dx + dy * dy <= NEARBY_RADIUS_SQUARED { return true; }
        }
    }
    return false;
}

fn select_nearby(index: Index&, selection: Selection&, viewer: Viewer, age: i64) {
    let reach = NEARBY_RADIUS + GEOMETRY_MARGIN;
    let core = NEARBY_RADIUS - GEOMETRY_MARGIN;
    let bound_low = cell_of(viewer.x - reach);
    let bound_high = cell_of(viewer.x + reach) + 1;
    for row in cell_of(viewer.y - reach)..cell_of(viewer.y + reach) + 1 {
        guard cell_start(index, row, bound_low) < cell_start(index, row, bound_high) else { continue; }
        let nearest, farthest = band_gaps(row, viewer.y);
        let touched_low, touched_high = touched_cells(viewer.x, nearest, reach);
        guard touched_low <= touched_high else { continue; }
        let first = cell_start(index, row, touched_low);
        let last = cell_start(index, row, touched_high + 1);
        guard first < last else { continue; }
        let covered_low, covered_high = covered_cells(viewer.x, farthest, core);
        let sure_low = max(covered_low, touched_low);
        let sure_high = min(covered_high, touched_high);
        if sure_low <= sure_high {
            let sure_first = cell_start(index, row, sure_low);
            let sure_last = cell_start(index, row, sure_high + 1);
            gather_without(index, selection, first, sure_first, viewer, NEARBY_RADIUS_SQUARED);
            add_run_without(selection, sure_first, sure_last, viewer.position);
            gather_without(index, selection, sure_last, last, viewer, NEARBY_RADIUS_SQUARED);
        } else {
            gather_without(index, selection, first, last, viewer, NEARBY_RADIUS_SQUARED);
        }
    }
    let survey_base = history_base(index, age);
    for newborn in index.newborn_positions {
        let position = newborn as i64;
        guard position != viewer.position else { continue; }
        let dx = index.xs[position] - viewer.x;
        let dy = index.ys[position] - viewer.y;
        guard dx * dx + dy * dy <= NEARBY_RADIUS_SQUARED else { continue; }
        let id = index.rows[position].id;
        let known = index.history_ids[survey_base + slot_of(id)] == id
            || was_told_since_survey(index, viewer.slot, id, age - 1);
        if !known { add_enter(selection, id); }
    }
}

fn select_survey(index: Index&, selection: Selection&, viewer: Viewer) {
    let reach = SURVEY_RADIUS + GEOMETRY_MARGIN;
    let core = SURVEY_RADIUS - GEOMETRY_MARGIN;
    let old_reach = SURVEY_RADIUS + index.drift + GEOMETRY_MARGIN;
    let old_core = SURVEY_RADIUS - index.drift - GEOMETRY_MARGIN;
    var low_y = viewer.y - reach;
    var high_y = viewer.y + reach;
    var low_x = viewer.x - reach;
    var high_x = viewer.x + reach;
    if viewer.established {
        low_y = min(low_y, viewer.old_y - old_reach);
        high_y = max(high_y, viewer.old_y + old_reach);
        low_x = min(low_x, viewer.old_x - old_reach);
        high_x = max(high_x, viewer.old_x + old_reach);
    }
    let bound_low = cell_of(low_x);
    let bound_high = cell_of(high_x) + 1;
    for row in cell_of(low_y)..cell_of(high_y) + 1 {
        guard cell_start(index, row, bound_low) < cell_start(index, row, bound_high) else { continue; }
        let nearest, farthest = band_gaps(row, viewer.y);
        let touched_low, touched_high = touched_cells(viewer.x, nearest, reach);
        let touched = touched_low <= touched_high;
        var lowest = touched_low;
        var highest = touched_high;
        var old_farthest = old_reach;
        if viewer.established {
            let old_nearest, far = band_gaps(row, viewer.old_y);
            old_farthest = far;
            let wide_low, wide_high = touched_cells(viewer.old_x, old_nearest, old_reach);
            if wide_low <= wide_high {
                lowest = if touched { min(touched_low, wide_low) } else { wide_low };
                highest = if touched { max(touched_high, wide_high) } else { wide_high };
            }
        }
        guard lowest <= highest else { continue; }
        let first = cell_start(index, row, lowest);
        let last = cell_start(index, row, highest + 1);
        guard first < last else { continue; }
        if !touched {
            watch(index, selection, first, last, viewer);
            continue;
        }
        let touched_first = cell_start(index, row, touched_low);
        let touched_last = cell_start(index, row, touched_high + 1);
        let covered_low, covered_high = covered_cells(viewer.x, farthest, core);
        let sure_low = max(covered_low, touched_low);
        let sure_high = min(covered_high, touched_high);
        var free_first = last;
        var free_last = last;
        if sure_low <= sure_high {
            let sure_first = cell_start(index, row, sure_low);
            let sure_last = cell_start(index, row, sure_high + 1);
            gather_without(index, selection, touched_first, sure_first, viewer, SURVEY_RADIUS_SQUARED);
            add_run_without(selection, sure_first, sure_last, viewer.position);
            gather_without(index, selection, sure_last, touched_last, viewer, SURVEY_RADIUS_SQUARED);
            let settled_low, settled_high = covered_cells(viewer.old_x, old_farthest, old_core);
            let free_low = max(settled_low, sure_low);
            let free_high = min(settled_high, sure_high);
            if viewer.established && free_low <= free_high {
                free_first = cell_start(index, row, free_low);
                free_last = cell_start(index, row, free_high + 1);
            }
        } else {
            gather_without(index, selection, touched_first, touched_last, viewer, SURVEY_RADIUS_SQUARED);
        }
        if viewer.established {
            watch(index, selection, first, free_first, viewer);
            watch(index, selection, free_last, last, viewer);
        } else {
            note_changes(index, selection, touched_first, touched_last, viewer);
        }
    }
    guard viewer.established else { return; }
    for newborn in index.newborn_positions {
        let position = newborn as i64;
        guard position != viewer.position else { continue; }
        let dx = index.xs[position] - viewer.x;
        let dy = index.ys[position] - viewer.y;
        let now = dx * dx + dy * dy <= SURVEY_RADIUS_SQUARED;
        let id = index.rows[position].id;
        let told = was_told_since_survey(index, viewer.slot, id, SURVEY_PERIOD - 1);
        if now && !told { add_enter(selection, id); }
        if told && !now { add_leave(selection, id); }
    }
    let old_base = history_base(index, SURVEY_PERIOD);
    for departure in index.departed {
        let id = departure.id;
        let slot = slot_of(id);
        if index.history_ids[old_base + slot] == id {
            let dx = index.history_xs[old_base + slot] - viewer.old_x;
            let dy = index.history_ys[old_base + slot] - viewer.old_y;
            if dx * dx + dy * dy <= SURVEY_RADIUS_SQUARED { add_leave(selection, id); }
        } else if was_told_since_survey(index, viewer.slot, id, SURVEY_PERIOD - 1) {
            add_leave(selection, id);
        }
    }
}

fn select(index: Index&, position: i64, selection: Selection&) {
    assert(position >= 0 && position < index.row_count);
    selection.record_total = 0;
    selection.runs.clear();
    selection.loose_count = 0;
    selection.enter_ids.clear();
    selection.leave_ids.clear();
    let slot = slot_of(index.rows[position].id);
    let age = survey_age(index, slot);
    let established = index.old_xs[position] < ABSENT_THRESHOLD;
    let viewer = Viewer {
        position:    position,
        slot:        slot,
        x:           index.xs[position],
        y:           index.ys[position],
        old_x:       if established { index.old_xs[position] } else { -ABSENT_COORDINATE },
        old_y:       if established { index.old_ys[position] } else { -ABSENT_COORDINATE },
        established: established,
    };
    selection.survey = age == 0;
    if age == 0 { select_survey(index, selection, viewer); } else { select_nearby(index, selection, viewer, age); }
}

inline fn run_bytes(index: Index&, run: Run) -> const u8[:] {
    let first = run.start as i64 * RECORD_SIZE;
    bytes_of(index.rows)[first..first + run.count as i64 * RECORD_SIZE]
}

inline fn loose_bytes(selection: Selection&) -> const u8[:] {
    bytes_of(selection.loose)[..selection.loose_count * RECORD_SIZE]
}

fn copy_records(index: Index&, selection: Selection&, out: u8[:]) -> i64 {
    var at = 0;
    for run in selection.runs {
        let bytes = run_bytes(index, run);
        out[at..at + bytes.len].move_from(bytes);
        at += bytes.len;
    }
    let bytes = loose_bytes(selection);
    out[at..at + bytes.len].move_from(bytes);
    return at + bytes.len;
}
