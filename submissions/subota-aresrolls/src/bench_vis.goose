import std;
import math;
import os;
import shim;
import vis;

let WORLD = 10000.0;
let STEP = 5.0;
let SWARM_RADIUS = 300.0;
let CROWD_RADIUS = 210.0;
let ARRIVAL_SPREAD = 180.0;
let WORKER_COUNT = 8;
let WARMUP_TICKS = 12;
let MEASURED_TICKS = 24;
let JOIN_WAVES = 4;
let ARENA_SIZE = 32 * 1024 * 1024;
let TICKS_PER_SECOND = 20;

enum Scene { Standing, Marching, Converging }

struct Mover {
    id:      u32,
    wanders: bool,
    swarms:  bool,
    wave:    i64,
    x:       f32,
    y:       f32,
    goal_x:  f32,
    goal_y:  f32,
}

struct Lap {
    nanoseconds: i64,
    records:     i64,
    bytes:       i64,
    runs:        i64,
    loose:       i64,
    enters:      i64,
    leaves:      i64,
    viewers:     i64,
    checksum:    u64,
}

root struct Bench {
    movers:    Mover[>..]    = [],
    board:     vis::Row[>..] = [],
    arena:     u8[>..]       = [],
    scattered: u32[>..]      = [],
    arena_at:  i64           = 0,
}

fn populate(bench: Bench&, count: i64, seed: u64, scene: Scene) {
    var r = rng { seed };
    bench.movers.clear();
    let hotspot_x = 500.0 + r.rand_f32() * 9000.0;
    let hotspot_y = 500.0 + r.rand_f32() * 9000.0;
    for n in count {
        let role = n % 10;
        var x = r.rand_f32() * WORLD;
        var y = r.rand_f32() * WORLD;
        var goal_x = r.rand_f32() * WORLD;
        var goal_y = r.rand_f32() * WORLD;
        if role >= 4 && role < 8 {
            let angle = r.rand_f32() * 6.2831855;
            let reach = sqrt(r.rand_f32()) * (if scene == Scene.Converging { CROWD_RADIUS } else { SWARM_RADIUS });
            x = clamp(hotspot_x + cos(angle) * reach, 0.0, WORLD);
            y = clamp(hotspot_y + sin(angle) * reach, 0.0, WORLD);
            if scene == Scene.Converging {
                goal_x = x;
                goal_y = y;
                let bearing = r.rand_f32() * 6.2831855;
                let away = r.rand_f32() * ARRIVAL_SPREAD;
                x = clamp(x + cos(bearing) * away, 0.0, WORLD);
                y = clamp(y + sin(bearing) * away, 0.0, WORLD);
            }
        }
        bench.movers.push(Mover {
            id:      (((n % 7 + 1) << 16) | n) as u32,
            wanders: role < 4,
            swarms:  role >= 4 && role < 8,
            wave:    r.rand_int(JOIN_WAVES),
            x:       x,
            y:       y,
            goal_x:  goal_x,
            goal_y:  goal_y,
        });
    }
    shuffle(bench.movers, r);
}

fn approach(mover: Mover&) {
    let dx = mover.goal_x - mover.x;
    let dy = mover.goal_y - mover.y;
    let distance = sqrt(dx * dx + dy * dy);
    if distance <= STEP {
        mover.x = mover.goal_x;
        mover.y = mover.goal_y;
    } else {
        mover.x += STEP * dx / distance;
        mover.y += STEP * dy / distance;
    }
}

fn advance(bench: Bench&, tick: i64, scene: Scene) {
    bench.board.clear();
    for &mover in bench.movers {
        guard mover.wave <= tick else { continue; }
        if mover.wanders {
            let dx = mover.goal_x - mover.x;
            let dy = mover.goal_y - mover.y;
            let distance = sqrt(dx * dx + dy * dy);
            if distance < 6.0 {
                mover.goal_x = WORLD - mover.goal_x;
                mover.goal_y = WORLD - mover.y;
            } else {
                mover.x = clamp(mover.x + STEP * dx / distance, 0.0, WORLD);
                mover.y = clamp(mover.y + STEP * dy / distance, 0.0, WORLD);
            }
        }
        if scene == Scene.Marching && mover.swarms {
            mover.x = clamp(mover.x + 3.0, 0.0, WORLD);
            mover.y = clamp(mover.y + 4.0, 0.0, WORLD);
        }
        if scene == Scene.Converging && mover.swarms { approach(mover); }
        bench.board.push(vis::Row { mover.id, mover.x, mover.y, 1 });
    }
}

let KERNEL_NAMES = ["scalar", "avx2", "avx512"];

fn serves(id: u32) -> bool { (id & vis::SLOT_MASK) % WORKER_COUNT == 0 }

fn serve(bench: Bench&, index: vis::Index&, selection: vis::Selection&, position: i64, copies: bool, lap: Lap&) {
    vis::select(index, position, selection);
    lap.viewers += 1;
    lap.records += selection.record_total;
    lap.runs += selection.run_count;
    lap.loose += selection.loose_count;
    lap.enters += selection.enter_count;
    lap.leaves += selection.leave_count;
    guard copies else { return; }
    let size = selection.record_total * vis::RECORD_SIZE;
    if bench.arena_at + size > ARENA_SIZE { bench.arena_at = 0; }
    let written = vis::copy_records(index, selection, bench.arena[bench.arena_at..bench.arena_at + size]);
    if written > 0 { lap.checksum += bench.arena[bench.arena_at + written - 1]; }
    bench.arena_at += written;
    lap.bytes += written;
}

fn sweep(bench: Bench&, index: vis::Index&, selection: vis::Selection&, sorted: bool, copies: bool, lap: Lap&) {
    let begin = clock_ns();
    if sorted {
        for position in index.row_count {
            if serves(vis::id_at(index, position)) { serve(bench, index, selection, position, copies, lap); }
        }
    } else {
        for id in bench.scattered {
            let position = vis::position_of(index, id);
            if position >= 0 { serve(bench, index, selection, position, copies, lap); }
        }
    }
    lap.nanoseconds += clock_ns() - begin;
}

fn report(label: const u8[:], lap: Lap, ticks: i64) {
    let per_tick_ms = lap.nanoseconds as f64 / ticks / 1.0e6;
    let per_record = lap.nanoseconds as f64 / max(lap.records, 1);
    print("  ", label, ": ", fixed(per_tick_ms, 3), " ms/tick, ", fixed(per_record, 2), " ns/record, ",
          lap.records / ticks, " records/tick, ", lap.viewers / ticks, " viewers/tick, ",
          fixed(lap.runs as f64 / max(lap.viewers, 1), 1), " runs/viewer, ",
          fixed(100.0 * lap.loose / max(lap.records, 1), 1), "% loose, ",
          lap.enters / ticks, " INFO/tick, ", lap.leaves / ticks, " LEAVE/tick");
}

fn fixed(value: f64, decimals: i64) -> u8[..32] {
    var text: u8[..32] = [];
    format_flt(text, value, decimals);
    return text;
}

fn empty_lap() -> Lap { Lap { 0, 0, 0, 0, 0, 0, 0, 0, 0 } }

fn measure(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64, scene: Scene, level: i64) {
    populate(bench, count, 0x5EED + count as u64, scene);
    let granted = shim::simd_set(level);
    index.vector = granted > shim::SIMD_NONE;
    index.epoch = -1;
    index.previous_count = 0;
    index.departed_count = 0;
    for &id in index.history_ids { id = vis::NO_ID; }
    bench.scattered.clear();
    for mover in bench.movers { if serves(mover.id) { bench.scattered.push(mover.id); } }
    var build_ns = 0;
    var select_sorted = empty_lap();
    var copy_sorted = empty_lap();
    var copy_scattered = empty_lap();
    for tick in WARMUP_TICKS + MEASURED_TICKS {
        advance(bench, tick, scene);
        let begin = clock_ns();
        vis::rebuild(index, bench.board);
        let built = clock_ns();
        guard tick >= WARMUP_TICKS else { continue; }
        build_ns += built - begin;
        sweep(bench, index, selection, true, false, select_sorted);
        sweep(bench, index, selection, true, true, copy_sorted);
        sweep(bench, index, selection, false, true, copy_scattered);
    }
    let all_records = copy_sorted.records / MEASURED_TICKS * WORKER_COUNT;
    print("players ", count, ", swarm ", scene, ", kernel ", if index.vector { KERNEL_NAMES[granted] } else { "scalar" }, ", cell ", vis::CELL_SIZE, ", drift ", fixed(index.drift, 2),
          ", index build ", fixed(build_ns as f64 / MEASURED_TICKS / 1.0e6, 3), " ms/tick");
    report("select only, spatial order ", select_sorted, MEASURED_TICKS);
    report("select + copy, spatial order", copy_sorted, MEASURED_TICKS);
    report("select + copy, slot order   ", copy_scattered, MEASURED_TICKS);
    print("  all viewers: ", all_records, " records/tick, ",
          fixed(all_records as f64 * vis::RECORD_SIZE * TICKS_PER_SECOND / 1.0e6, 1), " MB/s of records, ",
          fixed(all_records as f64 * vis::RECORD_SIZE * TICKS_PER_SECOND / count / 1000.0, 1), " KB/s per player, checksum ",
          copy_sorted.checksum + copy_scattered.checksum);
}

fn compare(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64, scene: Scene) {
    measure(bench, index, selection, count, scene, shim::SIMD_NONE);
    let best = shim::simd_supported();
    for level in 1..best + 1 { measure(bench, index, selection, count, scene, level); }
}

fn main() {
    var bench = Bench { .. };
    var index = vis::Index { .. };
    var selection = vis::Selection { .. };
    bench.arena.resize(ARENA_SIZE, 0);
    vis::prepare(index);
    vis::prepare(selection);
    let arguments = args();
    if arguments.len > 1 {
        for n in 1..arguments.len {
            let count, ok = parse_int(arguments[n]);
            guard ok && count > 0 && count <= vis::ROW_CAPACITY else { continue; }
            compare(bench, index, selection, count, Scene.Standing);
            compare(bench, index, selection, count, Scene.Marching);
            compare(bench, index, selection, count, Scene.Converging);
        }
    } else {
        compare(bench, index, selection, 13000, Scene.Standing);
        compare(bench, index, selection, 26000, Scene.Standing);
        compare(bench, index, selection, 26000, Scene.Marching);
        compare(bench, index, selection, 26000, Scene.Converging);
    }
}
