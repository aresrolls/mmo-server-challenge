import std;
import math;
import binary;
import shim;
import vis;

let ACTOR_COUNT = 1024;
let PAIR_COUNT = ACTOR_COUNT * ACTOR_COUNT;
let KNOWN_WAYS = 4;
let SLOT_STRIDE = 64;
let STEP = 5.0;
let WORLD = 10000.0;
let BOT_NEAR = 49.0;
let BOT_FAR = 148.0;
let BOT_BEYOND = 155.5;
let BOT_WINDOW = 5;

let ROLE_SWARMER = 0;
let ROLE_WANDERER = 1;
let ROLE_STANDER = 2;

struct Actor {
    alive:      bool,
    id:         u32,
    generation: u32,
    role:       i64,
    joined:     i64,
    x:          f32,
    y:          f32,
    goal_x:     f32,
    goal_y:     f32,
    flags:      u8,
}

struct Scenario {
    name:           const u8[:],
    seed:           u64,
    ticks:          i64,
    population:     i64,
    box:            f32,
    hotspot_period: i64,
    hotspot_jump:   f32,
    churn:          f64,
    mass_period:    i64,
    freeze_tick:    i64,
}

struct Tally {
    selections:  i64,
    surveys:     i64,
    records:     i64,
    enters:      i64,
    leaves:      i64,
    beyond:      i64,
    near_checks: i64,
    near_misses: i64,
    far_checks:  i64,
    far_misses:  i64,
    joins:       i64,
    departures:  i64,
    reuses:      i64,
}

let LATTICE_SIDE = 36;
let LATTICE_PITCH: f32 = 10.0;
let LATTICE_ORIGIN: f32 = 1030.0;
let LATTICE_GRAIN: f32 = 1.0 / 8192.0;
let LATTICE_TICKS = 40;
let CROWD_COUNT = 5000;
let CROWD_RADIUS: f32 = 260.0;
let CROWD_CENTRE: f32 = 4000.0;
let CROWD_TICKS = 16;

root struct Model {
    tick:          i64           = 0,
    stamp:         i64           = 0,
    hotspot_x:     f32           = 5000.0,
    hotspot_y:     f32           = 5000.0,
    actors:        Actor[>..]    = [],
    board:         vis::Row[>..] = [],
    known:         u32[>..]      = [],
    last_sent:     i64[>..]      = [],
    within_far:    u8[>..]       = [],
    within_survey: u8[>..]       = [],
    sent_stamp:    i64[>..]      = [],
    bytes:         u8[>..]       = [],
}

fn slot_of_actor(actor: i64) -> u32 { (actor * SLOT_STRIDE + actor % SLOT_STRIDE) as u32 }
fn actor_of_id(id: u32) -> i64 { (id & 0xFFFF) as i64 / SLOT_STRIDE }

fn prepare(model: Model&) {
    model.actors.resize(ACTOR_COUNT, Actor { false, 0, 0, 0, 0, 0.0, 0.0, 0.0, 0.0, 0 });
    model.known.resize(PAIR_COUNT * KNOWN_WAYS, vis::NO_ID);
    model.last_sent.resize(PAIR_COUNT, -1000);
    model.within_far.resize(PAIR_COUNT, 0);
    model.within_survey.resize(PAIR_COUNT, 0);
    model.sent_stamp.resize(ACTOR_COUNT, 0);
    model.bytes.resize(vis::ROW_CAPACITY * vis::RECORD_SIZE, 0);
}

fn reset(model: Model&) {
    model.tick = 0;
    model.hotspot_x = 5000.0;
    model.hotspot_y = 5000.0;
    for &actor in model.actors { actor.alive = false; }
    for &id in model.known { id = vis::NO_ID; }
    for &tick in model.last_sent { tick = -1000; }
    for &count in model.within_far { count = 0; }
    for &count in model.within_survey { count = 0; }
}

fn knows(model: Model&, pair: i64, id: u32) -> bool {
    for way in KNOWN_WAYS { if model.known[pair * KNOWN_WAYS + way] == id { return true; } }
    return false;
}

fn known_count(model: Model&, pair: i64) -> i64 {
    var count = 0;
    for way in KNOWN_WAYS { if model.known[pair * KNOWN_WAYS + way] != vis::NO_ID { count += 1; } }
    return count;
}

fn learn(model: Model&, pair: i64, id: u32) {
    for way in KNOWN_WAYS {
        if model.known[pair * KNOWN_WAYS + way] == vis::NO_ID {
            model.known[pair * KNOWN_WAYS + way] = id;
            return;
        }
    }
    abort("a viewer holds more ids of one slot than the model can track");
}

fn forget(model: Model&, pair: i64, id: u32) {
    for way in KNOWN_WAYS {
        if model.known[pair * KNOWN_WAYS + way] == id {
            model.known[pair * KNOWN_WAYS + way] = vis::NO_ID;
            return;
        }
    }
    abort("LEAVE for an id the viewer was never told about");
}

fn disc_point(r: rng&, x: f32, y: f32, radius: f32) -> f32, f32 {
    let angle = r.rand_f32() * 6.2831855;
    let reach = sqrt(r.rand_f32()) * radius;
    return clamp(x + cos(angle) * reach, 0.0, WORLD), clamp(y + sin(angle) * reach, 0.0, WORLD);
}

fn box_point(r: rng&, model: Model&, box: f32) -> f32, f32 {
    if box >= WORLD { return r.rand_f32() * WORLD, r.rand_f32() * WORLD; }
    return clamp(model.hotspot_x + (r.rand_f32() - 0.5) * box, 0.0, WORLD),
           clamp(model.hotspot_y + (r.rand_f32() - 0.5) * box, 0.0, WORLD);
}

fn pick_goal(model: Model&, r: rng&, actor: Actor&, box: f32) {
    if actor.role == ROLE_SWARMER {
        actor.goal_x, actor.goal_y = disc_point(r, model.hotspot_x, model.hotspot_y, 300.0);
    } else if actor.role == ROLE_WANDERER {
        actor.goal_x, actor.goal_y = box_point(r, model, box);
    } else {
        actor.goal_x = actor.x;
        actor.goal_y = actor.y;
    }
}

fn join(model: Model&, r: rng&, which: i64, box: f32, tally: Tally&) {
    let actor .= model.actors[which];
    assert(!actor.alive);
    actor.generation = (actor.generation + 1) % 65536;
    actor.id = (actor.generation << 16) | slot_of_actor(which);
    actor.alive = true;
    actor.joined = model.tick;
    actor.flags = (r.rand_int(256)) as u8;
    let roll = r.rand_int(10);
    actor.role = if roll < 4 { ROLE_SWARMER } else if roll < 8 { ROLE_WANDERER } else { ROLE_STANDER };
    let place = r.rand_int(8);
    if place == 0 {
        actor.x, actor.y = disc_point(r, model.hotspot_x, model.hotspot_y, 300.0);
    } else if place == 1 {
        let other = model.actors[r.rand_int(ACTOR_COUNT)];
        actor.x = other.x;
        actor.y = other.y;
    } else if place == 2 {
        actor.x = if r.rand_int(2) == 0 { 0.0 } else { WORLD };
        actor.y = if r.rand_int(2) == 0 { 0.0 } else { WORLD };
    } else {
        actor.x, actor.y = box_point(r, model, box);
    }
    pick_goal(model, r, actor, box);
    for other in ACTOR_COUNT {
        model.within_far[which * ACTOR_COUNT + other] = 0;
        model.within_far[other * ACTOR_COUNT + which] = 0;
        model.within_survey[which * ACTOR_COUNT + other] = 0;
        model.within_survey[other * ACTOR_COUNT + which] = 0;
        for way in KNOWN_WAYS { model.known[(which * ACTOR_COUNT + other) * KNOWN_WAYS + way] = vis::NO_ID; }
    }
    tally.joins += 1;
}

fn depart(model: Model&, which: i64, tally: Tally&) {
    model.actors[which].alive = false;
    tally.departures += 1;
}

fn advance(model: Model&, r: rng&, scenario: Scenario, tally: Tally&) {
    if model.tick > 0 && model.tick % scenario.hotspot_period == 0 {
        let angle = r.rand_f32() * 6.2831855;
        model.hotspot_x = clamp(model.hotspot_x + cos(angle) * scenario.hotspot_jump, 500.0, 9500.0);
        model.hotspot_y = clamp(model.hotspot_y + sin(angle) * scenario.hotspot_jump, 500.0, 9500.0);
        for &actor in model.actors {
            if actor.alive && actor.role == ROLE_SWARMER { pick_goal(model, r, actor, scenario.box); }
        }
    }
    for &actor in model.actors {
        guard actor.alive && model.tick < scenario.freeze_tick else { continue; }
        let dx = actor.goal_x - actor.x;
        let dy = actor.goal_y - actor.y;
        let distance = sqrt(dx * dx + dy * dy);
        if distance < 6.0 {
            if actor.role == ROLE_WANDERER { pick_goal(model, r, actor, scenario.box); }
            continue;
        }
        actor.x = clamp(actor.x + STEP * dx / distance, 0.0, WORLD);
        actor.y = clamp(actor.y + STEP * dy / distance, 0.0, WORLD);
    }
    var alive = 0;
    for actor in model.actors { if actor.alive { alive += 1; } }
    let mass = scenario.mass_period > 0 && model.tick % scenario.mass_period == scenario.mass_period - 1;
    for which in ACTOR_COUNT {
        let roll = r.rand_flt();
        if model.actors[which].alive {
            if roll < scenario.churn || (mass && roll < 0.3) {
                depart(model, which, tally);
                if r.rand_int(3) == 0 {
                    join(model, r, which, scenario.box, tally);
                    tally.reuses += 1;
                }
            }
        } else if alive < scenario.population && (roll < scenario.churn * 4.0 || model.tick == 0 || (mass && roll < 0.5)) {
            join(model, r, which, scenario.box, tally);
            alive += 1;
        }
    }
}

fn publish(model: Model&, r: rng&) {
    model.board.clear();
    for actor in model.actors {
        if actor.alive { model.board.push(vis::Row { actor.id, actor.x, actor.y, actor.flags }); }
    }
    shuffle(model.board, r);
}

fn distance_between(a: Actor, b: Actor) -> f32 {
    let dx = a.x - b.x;
    let dy = a.y - b.y;
    return sqrt(dx * dx + dy * dy);
}

fn squared_between(a: Actor, b: Actor) -> f32 {
    let dx = a.x - b.x;
    let dy = a.y - b.y;
    return dx * dx + dy * dy;
}

fn bump(count: u8) -> u8 { if count < 200 { count + 1 } else { count } }

fn track_pairs(model: Model&) {
    for a in ACTOR_COUNT {
        let first = model.actors[a];
        for b in ACTOR_COUNT {
            let pair = a * ACTOR_COUNT + b;
            let second = model.actors[b];
            if a == b || !first.alive || !second.alive {
                model.within_far[pair] = 0;
                model.within_survey[pair] = 0;
                continue;
            }
            model.within_far[pair] = if distance_between(first, second) <= BOT_FAR { bump(model.within_far[pair]) } else { 0 };
            model.within_survey[pair] =
                if squared_between(first, second) <= vis::SURVEY_RADIUS_SQUARED { bump(model.within_survey[pair]) } else { 0 };
        }
    }
}

fn check_record(model: Model&, viewer: i64, record: vis::Row, tally: Tally&) {
    let target = actor_of_id(record.id);
    let actor = model.actors[target];
    let pair = viewer * ACTOR_COUNT + target;
    assert(target != viewer);
    assert(actor.alive && actor.id == record.id);
    assert(record.x == actor.x && record.y == actor.y && record.flags == actor.flags);
    if distance_between(model.actors[viewer], actor) > BOT_BEYOND { tally.beyond += 1; }
    assert(squared_between(model.actors[viewer], actor) <= vis::SURVEY_RADIUS_SQUARED);
    assert(model.sent_stamp[target] != model.stamp);
    model.sent_stamp[target] = model.stamp;
    assert(knows(model, pair, record.id));
    model.last_sent[pair] = model.tick;
    tally.records += 1;
}

fn check_viewer(model: Model&, index: vis::Index&, selection: vis::Selection&, position: i64, tally: Tally&) {
    let viewer = actor_of_id(vis::id_at(index, position));
    let me = model.actors[viewer];
    assert(me.alive && me.id == vis::id_at(index, position));
    assert(vis::position_of(index, me.id) == position);
    vis::select(index, position, selection);
    model.stamp += 1;
    tally.selections += 1;
    let survey = (model.tick - me.joined) % vis::SURVEY_PERIOD == 0;
    assert(selection.survey == survey);
    assert(vis::surveys_now(index, position) == survey);
    if survey { tally.surveys += 1; }

    for n in selection.enter_count {
        let id = selection.enter_ids[n];
        let target = actor_of_id(id);
        assert(target != viewer);
        assert(model.actors[target].alive && model.actors[target].id == id);
        assert(!knows(model, viewer * ACTOR_COUNT + target, id));
        learn(model, viewer * ACTOR_COUNT + target, id);
        tally.enters += 1;
    }
    for n in selection.leave_count {
        let id = selection.leave_ids[n];
        forget(model, viewer * ACTOR_COUNT + actor_of_id(id), id);
        tally.leaves += 1;
    }

    var total = 0;
    for run in selection.run_count {
        let first = selection.run_starts[run] as i64;
        let count = selection.run_counts[run] as i64;
        assert(count > 0 && first + count <= index.row_count);
        assert(vis::run_bytes(index, selection, run).len == count * vis::RECORD_SIZE);
        for at in first..first + count { check_record(model, viewer, index.rows[at], tally); }
        total += count;
    }
    for n in selection.loose_count { check_record(model, viewer, selection.loose[n], tally); }
    total += selection.loose_count;
    assert(total == selection.record_total);

    let written = vis::copy_records(index, selection, model.bytes);
    assert(written == total * vis::RECORD_SIZE);
    var at = 0;
    var sum: u64 = 0;
    for n in total {
        let id, id_ok = binary::read_u32le(model.bytes, at);
        let x, x_ok = binary::read_f32le(model.bytes, at + 4);
        let y, y_ok = binary::read_f32le(model.bytes, at + 8);
        let target = model.actors[actor_of_id(id)];
        assert(id_ok && x_ok && y_ok && target.id == id && target.x == x && target.y == y);
        assert(model.bytes[at + 12] == target.flags && model.sent_stamp[actor_of_id(id)] == model.stamp);
        sum += id;
        at += vis::RECORD_SIZE;
    }

    for target in ACTOR_COUNT {
        guard target != viewer else { continue; }
        let pair = viewer * ACTOR_COUNT + target;
        let other = model.actors[target];
        let sent_now = model.sent_stamp[target] == model.stamp;
        let in_survey_range = other.alive && squared_between(me, other) <= vis::SURVEY_RADIUS_SQUARED;
        let in_nearby_range = other.alive && squared_between(me, other) <= vis::NEARBY_RADIUS_SQUARED;
        if in_nearby_range { assert(sent_now); }
        if survey {
            assert(sent_now == in_survey_range);
            let expected = if in_survey_range { 1 } else { 0 };
            assert(known_count(model, pair) == expected);
            if in_survey_range { assert(knows(model, pair, other.id)); }
        }
        if model.within_survey[pair] >= vis::SURVEY_PERIOD {
            assert(model.last_sent[pair] > model.tick - vis::SURVEY_PERIOD);
        }
        if model.within_far[pair] >= BOT_WINDOW {
            if distance_between(me, other) <= BOT_NEAR {
                tally.near_checks += 1;
                if !sent_now { tally.near_misses += 1; }
            } else {
                tally.far_checks += 1;
                if model.last_sent[pair] <= model.tick - vis::SURVEY_PERIOD { tally.far_misses += 1; }
            }
        }
    }
}

fn same_selection(a: vis::Selection&, b: vis::Selection&) -> bool {
    guard a.survey == b.survey && a.record_total == b.record_total && a.run_count == b.run_count && a.loose_count == b.loose_count else { return false; }
    guard a.enter_count == b.enter_count && a.leave_count == b.leave_count else { return false; }
    guard a.run_starts[..a.run_count] == b.run_starts[..b.run_count] && a.run_counts[..a.run_count] == b.run_counts[..b.run_count] else { return false; }
    guard vis::loose_bytes(a) == vis::loose_bytes(b) else { return false; }
    return a.enter_ids[..a.enter_count] == b.enter_ids[..b.enter_count] && a.leave_ids[..a.leave_count] == b.leave_ids[..b.leave_count];
}

fn agree(plain: vis::Index&, vector: vis::Index&, kept: vis::Selection&, picked: vis::Selection&, board: const vis::Row[:]) -> i64 {
    vis::rebuild(plain, board);
    vis::rebuild(vector, board);
    let levels = shim::simd_supported() + 1;
    for position in plain.row_count {
        vis::select(plain, position, kept);
        for level in levels {
            shim::simd_set(level);
            vis::select(vector, position, picked);
            assert(same_selection(kept, picked));
        }
    }
    return plain.row_count * levels;
}

fn lattice_board(board: vis::Row[>..]&, r: rng&, tick: i64) {
    board.clear();
    for n in LATTICE_SIDE * LATTICE_SIDE {
        let column = n % LATTICE_SIDE;
        let line = n / LATTICE_SIDE;
        guard (n * 7 + tick / 9) % 23 != 0 else { continue; }
        let hop = if (n + tick / 3) % 5 == 0 { LATTICE_PITCH } else { 0.0 };
        let nudge = if n % 11 == 0 { (r.rand_int(5) - 2) * LATTICE_GRAIN } else { 0.0 };
        board.push(vis::Row { ((n % 5 + 1) << 16 | n) as u32, LATTICE_ORIGIN + column * LATTICE_PITCH + hop + nudge, LATTICE_ORIGIN + line * LATTICE_PITCH + tick % 2 * LATTICE_PITCH, 1 });
    }
    shuffle(board, r);
}

fn crowd_board(board: vis::Row[>..]&, r: rng&, tick: i64) {
    board.clear();
    for n in CROWD_COUNT {
        var walker = rng { 0xABCD + n as u64 };
        let angle = walker.rand_f32() * 6.2831855;
        let reach = sqrt(walker.rand_f32()) * CROWD_RADIUS;
        let pace = walker.rand_f32() * STEP;
        let swing = walker.rand_f32() * 6.2831855;
        guard walker.rand_int(40) != tick % 40 else { continue; }
        let x = CROWD_CENTRE + cos(angle) * reach + cos(swing) * pace * (tick % 30);
        let y = CROWD_CENTRE + sin(angle) * reach + sin(swing) * pace * (tick % 30);
        board.push(vis::Row { ((n % 3 + 1) << 16 | n) as u32, x, y, 1 });
    }
    shuffle(board, r);
}

fn run_agreement(plain: vis::Index&, vector: vis::Index&, kept: vis::Selection&, picked: vis::Selection&) {
    var board: vis::Row[>..] = [];
    var r = rng { 0x1A77 };
    var compared = 0;
    for tick in LATTICE_TICKS {
        lattice_board(board, r, tick);
        compared += agree(plain, vector, kept, picked, board);
    }
    print("lattice on the thresholds: ok, ", compared, " selections agree between the scalar and vector paths");
    compared = 0;
    for tick in CROWD_TICKS {
        crowd_board(board, r, tick);
        compared += agree(plain, vector, kept, picked, board);
    }
    print("moving crowd: ok, ", compared, " selections agree between the scalar and vector paths");
}

fn run(model: Model&, index: vis::Index&, selection: vis::Selection&, vector: vis::Index&, picked: vis::Selection&, scenario: Scenario) {
    reset(model);
    var r = rng { scenario.seed };
    var tally = Tally { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    var agreed = 0;
    for tick in scenario.ticks {
        model.tick = tick;
        advance(model, r, scenario, tally);
        publish(model, r);
        vis::rebuild(index, model.board);
        vis::rebuild(vector, model.board);
        assert(index.row_count == model.board.len);
        track_pairs(model);
        for position in index.row_count {
            check_viewer(model, index, selection, position, tally);
            vis::select(index, position, selection);
            for level in shim::simd_supported() + 1 {
                shim::simd_set(level);
                vis::select(vector, position, picked);
                assert(same_selection(selection, picked));
                agreed += 1;
            }
        }
    }
    assert(tally.beyond == 0);
    assert(tally.near_misses == 0 && tally.far_misses == 0);
    assert(tally.near_checks > 0 && tally.far_checks > 0);
    assert(tally.enters > 0 && tally.leaves > 0 && tally.reuses > 0);
    print(scenario.name, ": ok, ", tally.selections, " selections, ", tally.surveys, " surveys, ", tally.records, " records, ",
          tally.enters, " INFO, ", tally.leaves, " LEAVE, ", tally.joins, " joins, ", tally.departures, " departures, ",
          tally.reuses, " immediate id reuses, bot near ", tally.near_checks - tally.near_misses, "/", tally.near_checks,
          ", bot far ", tally.far_checks - tally.far_misses, "/", tally.far_checks, ", beyond 155.5: ", tally.beyond,
          ", vector path agrees in ", agreed, " selections");
}

fn main() {
    var model = Model { .. };
    var index = vis::Index { .. };
    var selection = vis::Selection { .. };
    var plain_index = vis::Index { .. };
    var plain_selection = vis::Selection { .. };
    var vector_index = vis::Index { .. };
    var vector_selection = vis::Selection { .. };
    var twin_index = vis::Index { .. };
    prepare(model);
    vis::prepare(index);
    vis::prepare(selection);
    vis::prepare(plain_index);
    vis::prepare(plain_selection);
    vis::prepare(vector_index);
    vis::prepare(vector_selection);
    vis::prepare(twin_index);
    vector_index.vector = true;
    twin_index.vector = true;
    run_agreement(plain_index, vector_index, plain_selection, vector_selection);
    run(model, index, selection, twin_index, vector_selection, Scenario { "dense swarm with migration", 11, 420, 900, 1400.0, 130, 900.0, 0.002, 0, 100000 });
    run(model, index, selection, twin_index, vector_selection, Scenario { "heavy churn and mass joins", 23, 300, 700, 900.0, 90, 400.0, 0.03, 37, 100000 });
    run(model, index, selection, twin_index, vector_selection, Scenario { "whole world with long jumps", 37, 300, 1000, 10000.0, 60, 3000.0, 0.005, 0, 100000 });
    run(model, index, selection, twin_index, vector_selection, Scenario { "packed crowd in a corner", 41, 200, 1000, 320.0, 50, 9000.0, 0.01, 53, 100000 });
    run(model, index, selection, twin_index, vector_selection, Scenario { "crowd that stops moving", 59, 160, 1000, 500.0, 1000, 0.0, 0.004, 0, 40 });
    shim::simd_set(shim::SIMD_NONE);
}
