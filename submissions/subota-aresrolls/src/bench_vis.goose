import std;
import math;
import os;
import shim;
import vis;
import rules;
import transport;
import game;
import worker;
import wire;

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
let WORKER_SLOTS = 65536 / WORKER_COUNT;
let LOOPBACK: u32 = 0x7F000001;
let PORT_FIRST = 43000;
let PORT_STEP = 100;
let PORT_TRIES = 20;
let SINK_SOCKET = 1;
let CARDLESS_EVERY = 5;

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
    whole:       i64,
    loose:       i64,
    enters:      i64,
    leaves:      i64,
    viewers:     i64,
    checksum:    u64,
}

struct Heard { slot: u32, from: u32, size: u32 }

root struct Tape {
    bytes:  u8[>..]    = [],
    heard:  Heard[>..] = [],
    order:  u32[>..]   = [],
    starts: u32[>..]   = [],
}

root struct Bench {
    movers:    Mover[>..]    = [],
    board:     vis::Row[>..] = [],
    arena:     u8[>..]       = [],
    scattered: u32[>..]      = [],
    arena_at:  i64           = 0,
}

fn mover_id(n: i64) -> u32 {
    (((n % 7 + 1) << 16) | ((n % WORKER_COUNT) * WORKER_SLOTS + n / WORKER_COUNT)) as u32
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
            id:      mover_id(n),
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

fn serves(id: u32) -> bool { (id & vis::SLOT_MASK) < WORKER_SLOTS }

fn whole_segment_records(selection: vis::Selection&) -> i64 {
    var whole = 0;
    var at = 0;
    for run in selection.runs {
        let first = (at + transport::SEGMENT_RECORDS - 1) / transport::SEGMENT_RECORDS;
        let last = (at + run.count) / transport::SEGMENT_RECORDS;
        if last > first { whole += (last - first) * transport::SEGMENT_RECORDS; }
        at += run.count;
    }
    return whole;
}

fn serve(bench: Bench&, index: vis::Index&, selection: vis::Selection&, position: i64, copies: bool, lap: Lap&) {
    vis::select(index, position, selection);
    lap.viewers += 1;
    lap.records += selection.record_total;
    lap.runs += selection.runs.len;
    lap.whole += whole_segment_records(selection);
    lap.loose += selection.loose_count;
    lap.enters += selection.enter_ids.len;
    lap.leaves += selection.leave_ids.len;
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
          fixed(100.0 * lap.whole / max(lap.records, 1), 1), "% in whole datagrams of one run, ",
          lap.enters / ticks, " INFO/tick, ", lap.leaves / ticks, " LEAVE/tick");
}

fn fixed(value: f64, decimals: i64) -> u8[..32] {
    var text: u8[..32] = [];
    format_flt(text, value, decimals);
    return text;
}

fn empty_lap() -> Lap { Lap { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } }

fn forget(index: vis::Index&) {
    index.epoch = -1;
    index.previous_ids.clear();
    index.departed.clear();
    for &id in index.history_ids { id = vis::NO_ID; }
}

fn measure(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64, scene: Scene, level: i64) {
    populate(bench, count, 0x5EED + count as u64, scene);
    let granted = shim::simd_set(level);
    index.vector = granted > shim::SIMD_NONE;
    forget(index);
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

struct Path {
    fan_ns:     i64,
    send_ns:    i64,
    worst_ns:   i64,
    worst_send: i64,
}

fn open_sockets() -> i64 {
    for attempt in PORT_TRIES {
        let base = PORT_FIRST + attempt * PORT_STEP;
        if shim::net_open(base, shim::MAX_SOCKETS, WORKER_COUNT) { return base; }
    }
    abort("no free port range for the benchmark sockets");
}

fn enlist(c: worker::Ctx, count: i64, sink: u16) {
    let w .= c.world;
    for slot in (count + WORKER_COUNT - 1) / WORKER_COUNT {
        let opened = transport::session_open(c.net, 0, LOOPBACK, sink, slot as u64);
        assert(opened == slot);
        w.players.push(worker::Player { .. });
        let p .= w.players[slot];
        p.id = mover_id(slot * WORKER_COUNT);
        p.present = true;
        p.joined = true;
        p.socket = (slot % w.sockets) as! u8;
    }
}

fn enroll(id: u32, name: const u8[:], carded: bool) {
    var card: u8[shim::DIR_CARD_BYTES] = [0; shim::DIR_CARD_BYTES];
    shim::dir_put(id, name);
    if carded { shim::dir_card(id, card[..wire::write_info(card, 0, id, name)]); }
}

fn settle(c: worker::Ctx) {
    for slot in c.net.sessions.len {
        let s .= c.net.sessions[slot];
        guard s.live else { continue; }
        if s.open_bytes > 0 { transport::seal(c.net, slot); }
        transport::acknowledge(c.net, slot, s.send_first + s.unacked);
    }
}

fn announce_all(c: worker::Ctx) {
    let w .= c.world;
    for position in c.index.row_count {
        let id = vis::id_at(c.index, position);
        let slot: i64 = id & vis::SLOT_MASK;
        guard slot < w.players.len && w.players[slot].id == id else { continue; }
        vis::select(c.index, position, c.selection);
        if c.selection.enter_ids.len + c.selection.leave_ids.len > 0 { worker::announce(c, slot); }
    }
}

struct Way { flush_bytes: i64, batch: i64, by_slot: bool, cards: bool }

fn way_name(way: Way) -> u8[>..] {
    str("flush ", way.flush_bytes / 1024, " KB, batch ", way.batch, if way.by_slot { ", by slot" } else { ", by cell" },
        if way.cards { ", cards" } else { ", names" })
}

fn drive(c: worker::Ctx, way: Way, timed: bool, total: Path&) {
    let w .= c.world;
    worker::settings.flush_bytes = way.flush_bytes;
    worker::settings.by_slot = way.by_slot;
    worker::settings.cards = way.cards;
    shim::send_batch_set(way.batch);
    let send_before = w.phase_ns[worker::PHASE_SEND];
    let begin = clock_ns();
    worker::fan_out(c);
    let fanned = clock_ns() - begin;
    settle(c);
    guard timed else {
        w.records_sent = 0;
        w.bytes_built = 0;
        return;
    }
    let sending = w.phase_ns[worker::PHASE_SEND] - send_before;
    total.fan_ns += fanned;
    total.send_ns += sending;
    if fanned > total.worst_ns {
        total.worst_ns = fanned;
        total.worst_send = sending;
    }
}

fn account(c: worker::Ctx, lane: const u8[:], way: Way, total: Path) {
    let w .= c.world;
    let ticks = MEASURED_TICKS as f64 * 1.0e6;
    print("  ", lane, " ", way_name(way), ": fan-out ", fixed(total.fan_ns / ticks, 3), " ms/tick of which build ", fixed((total.fan_ns - total.send_ns) / ticks, 3),
          " and send ", fixed(total.send_ns / ticks, 3), ", worst tick ", fixed(total.worst_ns / 1.0e6, 3), " ms of which send ", fixed(total.worst_send / 1.0e6, 3),
          ", ", w.records_sent / MEASURED_TICKS, " records/tick, ", w.bytes_built / MEASURED_TICKS / 1024, " KB/tick built, ",
          transport::live_count(c.net), " of ", w.players.len, " viewers still connected");
}

fn path(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64, scene: Scene, level: i64, first_way: Way, second_way: Way) {
    populate(bench, count, 0x5EED + count as u64, scene);
    let granted = shim::simd_set(level);
    index.vector = granted > shim::SIMD_NONE;
    forget(index);
    worker::settings = worker::Settings { workers: WORKER_COUNT, seed: 42, pin: false, report: false, kernel: granted, flush_bytes: worker::FLUSH_BYTES, by_slot: false, cards: true };
    rules::load_terrain(worker::terrain, "");
    let base = open_sockets();
    var told_world = worker::World { .. };
    var told_net = transport::Transport { .. };
    var first_world = worker::World { .. };
    var first_net = transport::Transport { .. };
    var second_world = worker::World { .. };
    var second_net = transport::Transport { .. };
    var game_state = game::State { .. };
    worker::prepare(told_world, 0);
    worker::prepare(first_world, 0);
    worker::prepare(second_world, 0);
    transport::init(told_net, 1, 2);
    transport::init(first_net, 1, 2);
    transport::init(second_net, 1, 2);
    let told = worker::Ctx { world: told_world, net: told_net, index: index, selection: selection, game: game_state };
    let first = worker::Ctx { world: first_world, net: first_net, index: index, selection: selection, game: game_state };
    let second = worker::Ctx { world: second_world, net: second_net, index: index, selection: selection, game: game_state };
    enlist(told, count, (base + SINK_SOCKET) as u16);
    enlist(first, count, (base + SINK_SOCKET) as u16);
    enlist(second, count, (base + SINK_SOCKET) as u16);
    for n in count {
        var name: u8[>..] = [];
        format(name, "Bot", n);
        enroll(mover_id(n), name, true);
    }
    var select_ns = 0;
    var announce_ns = 0;
    var first_total = Path { 0, 0, 0, 0 };
    var second_total = Path { 0, 0, 0, 0 };
    var glance = empty_lap();
    for tick in WARMUP_TICKS + MEASURED_TICKS {
        advance(bench, tick, scene);
        vis::rebuild(index, bench.board);
        told_world.tick = tick as u32;
        first_world.tick = tick as u32;
        second_world.tick = tick as u32;
        let timed = tick >= WARMUP_TICKS;
        let begin = clock_ns();
        sweep(bench, index, selection, true, false, glance);
        let selected = clock_ns();
        announce_all(told);
        let announced = clock_ns();
        settle(told);
        if timed {
            select_ns += selected - begin;
            announce_ns += announced - selected;
        }
        if tick % 2 == 0 {
            drive(first, first_way, timed, first_total);
            drive(second, second_way, timed, second_total);
        } else {
            drive(second, second_way, timed, second_total);
            drive(first, first_way, timed, first_total);
        }
    }
    var stats = shim::Stats { .. };
    shim::stats_read(stats);
    let ticks = MEASURED_TICKS as f64 * 1.0e6;
    print("players ", count, ", swarm ", scene, ", kernel ", if index.vector { KERNEL_NAMES[granted] } else { "scalar" }, ", worker path: select ",
          fixed(select_ns / ticks, 3), " ms/tick, select + announce ", fixed(announce_ns / ticks, 3), " ms/tick, ",
          stats.datagrams_sent, " datagrams sent, ", stats.datagrams_dropped, " dropped, ", stats.send_errors, " send errors, gso ", stats.gso_active);
    account(first, "first", first_way, first_total);
    account(second, "second", second_way, second_total);
}

fn listen(tape: Tape&, scratch: u8[:], meta: shim::RecvMeta[:]) {
    tape.bytes.clear();
    tape.heard.clear();
    tape.order.clear();
    tape.starts.clear();
    tape.starts.resize(transport::SESSION_CAPACITY + 1, 0);
    loop {
        let got = shim::net_recv(SINK_SOCKET, scratch, meta);
        guard got > 0 else { break; }
        for k in got {
            let datagram = scratch[k * shim::RECV_SLOT_BYTES..k * shim::RECV_SLOT_BYTES + meta[k].len];
            let slot = if datagram.len >= transport::BYE_BYTES { transport::read_u32(datagram, 1) & transport::SLOT_MASK } else { 0 };
            tape.heard.push(Heard { slot: slot, from: tape.bytes.len as u32, size: datagram.len as u32 });
            tape.bytes.append(datagram);
            tape.starts[slot + 1] += 1;
        }
    }
    for slot in transport::SESSION_CAPACITY { tape.starts[slot + 1] += tape.starts[slot]; }
    tape.order.resize(tape.heard.len, 0);
    for heard, n in tape.heard {
        tape.order[tape.starts[heard.slot]] = n as u32;
        tape.starts[heard.slot] += 1;
    }
}

fn same_tapes(first: Tape&, second: Tape&) -> bool {
    guard first.heard.len == second.heard.len else { return false; }
    for n in first.heard.len {
        let a = first.heard[first.order[n]];
        let b = second.heard[second.order[n]];
        guard a.slot == b.slot && a.size == b.size else { return false; }
        guard first.bytes[a.from..a.from + a.size] == second.bytes[b.from..b.from + b.size] else { return false; }
    }
    return true;
}

fn agree(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64, scene: Scene, level: i64, first_way: Way, second_way: Way) -> bool {
    populate(bench, count, 0x5EED + count as u64, scene);
    let granted = shim::simd_set(level);
    index.vector = granted > shim::SIMD_NONE;
    forget(index);
    worker::settings = worker::Settings { workers: WORKER_COUNT, seed: 42, pin: false, report: false, kernel: granted, flush_bytes: worker::FLUSH_BYTES, by_slot: false, cards: true };
    rules::load_terrain(worker::terrain, "");
    let base = open_sockets();
    var first_world = worker::World { .. };
    var first_net = transport::Transport { .. };
    var second_world = worker::World { .. };
    var second_net = transport::Transport { .. };
    var game_state = game::State { .. };
    var first_tape = Tape { .. };
    var second_tape = Tape { .. };
    var scratch: u8[>..] = [];
    var meta: shim::RecvMeta[>..] = [];
    scratch.resize(worker::RECV_BATCH * shim::RECV_SLOT_BYTES, 0);
    meta.resize(worker::RECV_BATCH, shim::RecvMeta { 0, 0, 0 });
    worker::prepare(first_world, 0);
    worker::prepare(second_world, 0);
    transport::init(first_net, 1, 2);
    transport::init(second_net, 1, 2);
    let first = worker::Ctx { world: first_world, net: first_net, index: index, selection: selection, game: game_state };
    let second = worker::Ctx { world: second_world, net: second_net, index: index, selection: selection, game: game_state };
    enlist(first, count, (base + SINK_SOCKET) as u16);
    enlist(second, count, (base + SINK_SOCKET) as u16);
    for n in count {
        var name: u8[>..] = [];
        format(name, "Bot", n);
        enroll(mover_id(n), name, n % CARDLESS_EVERY != 0);
    }
    var unused = Path { 0, 0, 0, 0 };
    var datagrams = 0;
    var bytes = 0;
    var largest = 0;
    var differing = 0;
    for tick in WARMUP_TICKS + MEASURED_TICKS {
        advance(bench, tick, scene);
        vis::rebuild(index, bench.board);
        first_world.tick = tick as u32;
        second_world.tick = tick as u32;
        drive(first, first_way, false, unused);
        listen(first_tape, scratch, meta);
        drive(second, second_way, false, unused);
        listen(second_tape, scratch, meta);
        if !same_tapes(first_tape, second_tape) { differing += 1; }
        datagrams += first_tape.heard.len;
        bytes += first_tape.bytes.len;
        largest = max(largest, first_tape.heard.len);
    }
    var stats = shim::Stats { .. };
    shim::stats_read(stats);
    let whole = differing == 0 && datagrams > 0 && stats.datagrams_received == stats.datagrams_sent && stats.datagrams_dropped == 0 && stats.send_errors == 0;
    print(if whole { "ok   " } else { "FAIL " }, "players ", count, ", swarm ", scene, ": ", way_name(first_way), " against ", way_name(second_way), ", ",
          WARMUP_TICKS + MEASURED_TICKS, " ticks, ", differing, " differ, ", datagrams, " datagrams and ", bytes, " bytes compared per viewer, at most ",
          largest, " datagrams in a tick, ", stats.datagrams_sent, " sent and ", stats.datagrams_received, " received");
    return whole;
}

fn survey(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64) {
    compare(bench, index, selection, count, Scene.Standing);
    compare(bench, index, selection, count, Scene.Marching);
    compare(bench, index, selection, count, Scene.Converging);
}

fn paths(bench: Bench&, index: vis::Index&, selection: vis::Selection&, count: i64, tried: Way) {
    let best = shim::simd_supported();
    let usual = Way { flush_bytes: worker::FLUSH_BYTES, batch: shim::SEND_BATCH_MESSAGES, by_slot: false, cards: true };
    path(bench, index, selection, count, Scene.Standing, best, usual, tried);
    path(bench, index, selection, count, Scene.Converging, best, usual, tried);
}

fn number_after(argument: const u8[:], prefix: const u8[:], fallback: i64) -> i64 {
    guard starts_with(argument, prefix) else { return fallback; }
    let value, ok = parse_int(argument[prefix.len..]);
    if ok { value } else { fallback }
}

fn main() {
    var bench = Bench { .. };
    var index = vis::Index { .. };
    var selection = vis::Selection { .. };
    bench.arena.resize(ARENA_SIZE, 0);
    var surveyed = true;
    var followed = true;
    var checked = false;
    var agreed = true;
    var counted = 0;
    var tried = Way { flush_bytes: worker::FLUSH_BYTES, batch: shim::SEND_BATCH_MESSAGES, by_slot: false, cards: true };
    let arguments = args();
    for n in 1..arguments.len {
        if arguments[n] == "vis" { followed = false; }
        if arguments[n] == "path" { surveyed = false; }
        if arguments[n] == "check" { checked = true; }
        if arguments[n] == "slot" { tried.by_slot = true; }
        if arguments[n] == "names" { tried.cards = false; }
        tried.flush_bytes = number_after(arguments[n], "flush=", tried.flush_bytes);
        tried.batch = number_after(arguments[n], "batch=", tried.batch);
        let count, ok = parse_int(arguments[n]);
        guard ok && count > 0 && count <= vis::ROW_CAPACITY else { continue; }
        counted += 1;
        if checked {
            let usual = Way { flush_bytes: worker::FLUSH_BYTES, batch: shim::SEND_BATCH_MESSAGES, by_slot: false, cards: true };
            let best = shim::simd_supported();
            agreed = agree(bench, index, selection, count, Scene.Standing, best, usual, tried) && agreed;
            agreed = agree(bench, index, selection, count, Scene.Marching, best, usual, tried) && agreed;
            agreed = agree(bench, index, selection, count, Scene.Converging, best, usual, tried) && agreed;
            continue;
        }
        if surveyed { survey(bench, index, selection, count); }
        if followed { paths(bench, index, selection, count, tried); }
    }
    if !agreed { exit(1); }
    guard counted == 0 else { return; }
    if surveyed {
        compare(bench, index, selection, 13000, Scene.Standing);
        survey(bench, index, selection, 26000);
    }
    if followed { paths(bench, index, selection, 26000, tried); }
}
