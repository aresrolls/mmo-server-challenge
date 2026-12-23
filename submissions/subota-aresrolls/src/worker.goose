namespace worker;
import std;
import os;
import row;
import shim;
import wire;
import rules;
import transport;
import vis;
import game_rules;
import game;

let SOCKET_COUNT = 16;
let WORKER_LIMIT = 16;
let SLOT_SPACE = 65536;
let SLOT_MASK = 0xFFFF;
let GENERATION_LAST = 65534;
let HELLO_DEADLINE_TICKS = 100;
let REJECT_BAD_STATE = 1;
let NAME_PREFIX = "Guest";

let RECV_BATCH = 256;
let RECV_ROUNDS = 64;
let MESSAGE_ROOM = 512;
let TRAIN_MESSAGES_MAX = 8;
let FLUSH_BYTES = 65536;
let FLUSH_BYTES_MIN = 1024;
let FLUSH_BYTES_MAX = 1048576;
let OUT_BYTES = transport::TRAIN_BYTES_MAX + 2 * FLUSH_BYTES_MAX;
let LEAVE_IDS_PER_FRAME = 320;
let LEAVE_IDS_MAX = vis::DEPARTED_CAPACITY + vis::ROW_CAPACITY;
let FRAMES_BYTES = vis::ROW_CAPACITY * (wire::INFO_FIXED_SIZE + wire::NAME_MAX) + LEAVE_IDS_MAX * wire::LEAVE_ID_SIZE + (LEAVE_IDS_MAX / LEAVE_IDS_PER_FRAME + 1) * wire::LEAVE_HEADER_SIZE;

let REPORT_TICKS = 100;
let PHASE_RECEIVE = 0;
let PHASE_SIMULATE = 1;
let PHASE_BARRIER = 2;
let PHASE_REBUILD = 3;
let PHASE_BUILD = 4;
let PHASE_SEND = 5;
let PHASE_COUNT = 6;
let PHASE_NAMES = ["recv", "simulate", "barrier", "rebuild", "build", "send"];
let BUSY_STEPS = 4;
let BUSY_FIRST_NS = 35000000;
let BUSY_STEP_NS = 5000000;
let CPU_MASK_BITS = 64;

struct Settings {
    workers: i64,
    seed: u64,
    pin: bool,
    report: bool,
    kernel: i64,
    flush_bytes: i64,
    by_slot: bool,
    cards: bool,
}

struct Ready { worker: i64 }

struct Start { workers: i64 }

var settings: Settings;
var terrain: rules::Terrain;

struct Player {
    id: u32,
    generation: u32,
    present: bool,
    joined: bool,
    socket: u8,
    layer: u8,
    unlocked: u8,
    flags: u8,
    x: f32,
    y: f32,
    ux: f32,
    uy: f32,
    move_seq: u32,
    use_ready: u32,
    opened: u32,
    balance: u64,
    name: u8[..16],
    sheet: play::Sheet,
}

root struct World {
    worker: i64 = 0,
    workers: i64 = 1,
    sockets: i64 = 0,
    first_slot: i64 = 0,
    slot_room: i64 = 0,
    tick: u32 = 0,
    present: i64 = 0,
    joined: i64 = 0,
    board_count: i64 = 0,
    out_used: i64 = 0,
    lap_start: i64 = 0,
    tick_start: i64 = 0,
    ticks_timed: i64 = 0,
    worst_tick_ns: i64 = 0,
    worst_late_ns: i64 = 0,
    records_sent: i64 = 0,
    bytes_built: i64 = 0,
    bytes_reported: u64 = 0,
    send_before: i64 = 0,
    build_before: i64 = 0,
    worst_send_ns: i64 = 0,
    worst_build_ns: i64 = 0,
    cpus_seen: u64 = 0,
    busy_over: i64[BUSY_STEPS] = [0; BUSY_STEPS],
    usage: shim::Usage = shim::Usage { 0, 0, 0, 0, 0 },
    generator: rules::SplitMix = rules::SplitMix { 0 },
    spot: rules::Hotspot = rules::Hotspot { generator: rules::SplitMix { 0 }, period: 0, x: 0.0, y: 0.0 },
    phase_ns: i64[PHASE_COUNT] = [0; PHASE_COUNT],
    players: Player[>..] = [],
    mine: board::Row[..transport::SESSION_CAPACITY] = [],
    everyone: board::Row[vis::ROW_CAPACITY] = [board::Row { 0, 0.0, 0.0, 0 }; vis::ROW_CAPACITY],
    bus_out: u8[shim::BUS_BYTES_PER_WORKER] = [0; shim::BUS_BYTES_PER_WORKER],
    bus_in: u8[>..] = [],
    received: u8[RECV_BATCH * shim::RECV_SLOT_BYTES] = [0; RECV_BATCH * shim::RECV_SLOT_BYTES],
    received_meta: shim::RecvMeta[RECV_BATCH] = [shim::RecvMeta { 0, 0, 0 }; RECV_BATCH],
    out: u8[OUT_BYTES] = [0; OUT_BYTES],
    outgoing: shim::SendMsg[..MESSAGE_ROOM][SOCKET_COUNT] = [[]; SOCKET_COUNT],
    frames: u8[FRAMES_BYTES] = [0; FRAMES_BYTES],
}

struct Ctx {
    world: World&,
    net: transport::Transport&,
    index: vis::Index&,
    selection: vis::Selection&,
    game: game::State&,
}

fn prepare(w: World&, index: i64) {
    w.worker = index;
    w.workers = settings.workers;
    w.sockets = (SOCKET_COUNT - index + w.workers - 1) / w.workers;
    let share = SLOT_SPACE / w.workers;
    w.first_slot = index * share;
    w.slot_room = min(share, transport::SESSION_CAPACITY);
    w.generator = rules::worker_generator(random_seed(), index as u64);
    w.spot = rules::hotspot_start(settings.seed, terrain);
    w.bus_in.resize(w.workers * shim::BUS_BYTES_PER_WORKER, 0);
}

inline fn lap(w: World&, phase: i64) {
    let now = shim::clock_now_ns();
    w.phase_ns[phase] += now - w.lap_start;
    w.lap_start = now;
}

fn flush(w: World&) {
    guard w.out_used > 0 else { return; }
    let began = shim::clock_now_ns();
    for place in w.sockets {
        let queued .= w.outgoing[place];
        guard queued.len > 0 else { continue; }
        shim::net_send(w.worker + place * w.workers, w.out, queued);
        queued.clear();
    }
    w.bytes_built += w.out_used;
    w.out_used = 0;
    let spent = shim::clock_now_ns() - began;
    w.phase_ns[PHASE_SEND] += spent;
    w.lap_start += spent;
}

inline fn post(w: World&, place: i64, address: u32, port: u16, segment: i64, from: i64, size: i64) {
    w.outgoing[place].push(shim::SendMsg { addr: address, port: port, seg: segment as! u16, off: from as! u32, len: size as! u32 });
}

fn post_datagram(w: World&, place: i64, address: u32, port: u16, datagram: const u8[:]) {
    if w.out_used + datagram.len > OUT_BYTES || w.outgoing[place].len == MESSAGE_ROOM { flush(w); }
    let from = w.out_used;
    w.out[from..from + datagram.len].move_from(datagram);
    w.out_used = from + datagram.len;
    post(w, place, address, port, 0, from, datagram.len);
}

fn leave(c: Ctx, slot: i64) {
    let w .= c.world;
    let p .= w.players[slot];
    guard p.present else { return; }
    if p.joined {
        shim::dir_remove(p.id);
        w.joined -= 1;
    }
    p.id = 0;
    p.joined = false;
    p.present = false;
    w.present -= 1;
}

fn drop_session(c: Ctx, slot: i64) {
    let w .= c.world;
    let farewell, closed = transport::close(c.net, slot);
    if closed && slot < w.players.len {
        post_datagram(w, w.players[slot].socket, farewell.address, farewell.port, farewell.datagram);
    }
    if slot < w.players.len { leave(c, slot); }
}

fn admit(c: Ctx, slot: i64, place: i64) {
    let w .= c.world;
    while w.players.len <= slot { w.players.push(Player { .. }); }
    leave(c, slot);
    let p .= w.players[slot];
    p.id = 0;
    p.present = true;
    p.joined = false;
    p.socket = place as! u8;
    p.opened = w.tick;
    w.present += 1;
    if slot >= w.slot_room { drop_session(c, slot); }
}

fn join(c: Ctx, slot: i64, raw_name: const u8[:]) -> bool {
    let w .= c.world;
    let p .= w.players[slot];
    p.generation = p.generation % GENERATION_LAST + 1;
    p.id = (p.generation << 16) | (w.first_slot + slot) as u32;
    p.name = wire::player_name(raw_name, NAME_PREFIX, p.id);
    p.x, p.y = rules::spawn_point(terrain, w.generator, w.spot.x, w.spot.y);
    p.ux = 0.0;
    p.uy = 0.0;
    p.layer = rules::SPAWN_LAYER;
    p.unlocked = 0;
    p.flags = 0;
    p.move_seq = 0;
    p.use_ready = 0;
    p.balance = 0;
    p.joined = true;
    w.joined += 1;
    shim::dir_put(p.id, p.name);
    var card: u8[shim::DIR_CARD_BYTES] = [0; shim::DIR_CARD_BYTES];
    shim::dir_card(p.id, card[..wire::write_info(card, 0, p.id, p.name)]);
    var greeting: u8[wire::WELCOME_FIXED_SIZE + wire::NAME_MAX + wire::HOTSPOT_FRAME_SIZE] = [0; wire::WELCOME_FIXED_SIZE + wire::NAME_MAX + wire::HOTSPOT_FRAME_SIZE];
    let welcomed = wire::write_welcome(greeting, 0, p.id, w.tick, p.x, p.y, p.name);
    let end = wire::write_hotspot(greeting, welcomed, w.tick, w.spot.x as f32, w.spot.y as f32, rules::HOTSPOT_RADIUS);
    return transport::rel_append(c.net, slot, greeting[..end]) && game::enroll(c, slot);
}

fn refuse(c: Ctx, slot: i64, opcode: u8, reason: u8) -> bool {
    var frame: u8[wire::REJECT_FRAME_SIZE] = [0; wire::REJECT_FRAME_SIZE];
    wire::write_reject(frame, 0, opcode, reason);
    return transport::rel_append(c.net, slot, frame);
}

fn apply_use(c: Ctx, slot: i64, seq: u32) -> bool {
    let w .= c.world;
    let p .= w.players[slot];
    let outcome, rolled = rules::use_action(w.generator, w.tick, p.use_ready, p.balance);
    guard rolled else { return refuse(c, slot, wire::OP_USE, rules::REJECT_USE_TOO_SOON); }
    var frame: u8[wire::RESULT_FRAME_SIZE] = [0; wire::RESULT_FRAME_SIZE];
    wire::write_result(frame, 0, seq, outcome, p.balance);
    return transport::rel_append(c.net, slot, frame) && game::sample(c, slot, seq, outcome);
}

fn apply_layer(c: Ctx, slot: i64, layer: u8) -> bool {
    let p .= c.world.players[slot];
    let reason = rules::layer_request(terrain, p.x, p.y, layer, p.unlocked);
    guard reason == rules::REJECT_NONE else { return refuse(c, slot, wire::OP_LAYER, reason); }
    p.layer = layer;
    return true;
}

fn apply_frame(c: Ctx, slot: i64, frame: wire::ClientFrame) -> bool {
    let p .= c.world.players[slot];
    match frame {
        Hello hello => {
            if p.joined { return refuse(c, slot, wire::OP_HELLO, REJECT_BAD_STATE); }
            return join(c, slot, hello.name);
        },
        Move move => {
            guard p.joined else { return false; }
            p.ux, p.uy = rules::unit_direction(move.dx, move.dy);
            p.move_seq = move.seq;
            return true;
        },
        Use action => {
            guard p.joined else { return false; }
            return apply_use(c, slot, action.seq);
        },
        Layer switch => {
            guard p.joined else { return false; }
            return apply_layer(c, slot, switch.layer);
        },
        Extension extension => {
            guard p.joined else { return false; }
            return game::extension(c, slot, extension.opcode, extension.payload);
        },
        Malformed => { return false; },
    }
}

fn apply_frames(c: Ctx, slot: i64, frames: const u8[:]) -> bool {
    guard slot < c.world.players.len && c.world.players[slot].present else { return false; }
    var kept = true;
    let whole = wire::each_client_frame(frames) { frame =>
        if kept { kept = apply_frame(c, slot, frame); }
    };
    return whole && kept;
}

fn hear(c: Ctx, place: i64, address: u32, port: u16, datagram: const u8[:]) {
    let w .= c.world;
    let received = transport::on_datagram(c.net, w.tick, address, port, datagram) { slot, frames, reliable =>
        apply_frames(c, slot, frames)
    };
    if c.net.reply.len > 0 { post_datagram(w, place, address, port, c.net.reply); }
    match received {
        Opened opened => admit(c, opened.slot, place),
        Replaced replaced => admit(c, replaced.slot, place),
        Closed closed => { if closed.slot < w.players.len { leave(c, closed.slot); } },
        _ => {},
    }
}

fn receive(c: Ctx) {
    let w .= c.world;
    for place in w.sockets {
        let socket = w.worker + place * w.workers;
        for round in RECV_ROUNDS {
            let count = shim::net_recv(socket, w.received, w.received_meta);
            for i in count {
                let meta = w.received_meta[i];
                let from = i * shim::RECV_SLOT_BYTES;
                hear(c, place, meta.addr, meta.port, w.received[from..from + meta.len]);
            }
            if count < RECV_BATCH { break; }
        }
    }
    transport::expire(c.net, w.tick) { slot, farewell =>
        if slot < w.players.len {
            post_datagram(w, w.players[slot].socket, farewell.address, farewell.port, farewell.datagram);
            leave(c, slot);
        }
    };
}

fn follow_hotspot(c: Ctx) {
    let w .= c.world;
    guard rules::hotspot_follow(w.spot, terrain, w.tick) else { return; }
    game::period_end(c);
    var frame: u8[wire::HOTSPOT_FRAME_SIZE] = [0; wire::HOTSPOT_FRAME_SIZE];
    wire::write_hotspot(frame, 0, w.tick, w.spot.x as f32, w.spot.y as f32, rules::HOTSPOT_RADIUS);
    for slot in w.players.len {
        if w.players[slot].joined && !transport::rel_append(c.net, slot, frame) { drop_session(c, slot); }
    }
}

fn advance(c: Ctx) {
    let w .= c.world;
    for slot in w.players.len {
        let p .= w.players[slot];
        guard p.present else { continue; }
        if !p.joined {
            if w.tick - p.opened > HELLO_DEADLINE_TICKS { drop_session(c, slot); }
            continue;
        }
        if p.ux != 0.0 || p.uy != 0.0 { p.x, p.y = rules::step(terrain, p.x, p.y, p.ux, p.uy, p.layer); }
    }
}

fn publish(c: Ctx, tick: i64) {
    let w .= c.world;
    w.mine.clear();
    for &p in w.players {
        guard p.joined else { continue; }
        w.mine.push(board::Row { p.id, p.x, p.y, p.flags });
    }
    let events = game::publish(c, w.bus_out);
    shim::bus_publish(w.worker, tick, w.bus_out[..events]);
    shim::board_publish(w.worker, tick, w.mine);
}

fn collect(c: Ctx, tick: i64) -> i64 {
    let w .= c.world;
    w.board_count = shim::board_collect(w.worker, tick, w.everyone);
    return shim::bus_collect(w.worker, tick, w.bus_in);
}

fn announce(c: Ctx, slot: i64) -> bool {
    let w .= c.world;
    let s .= c.selection;
    var at = 0;
    var name: u8[shim::DIR_NAME_BYTES] = [0; shim::DIR_NAME_BYTES];
    var named = 0;
    while named < s.enter_ids.len {
        if settings.cards {
            let copied = shim::dir_cards(s.enter_ids[named..], w.frames[at..]);
            named += copied >> shim::DIR_CARDS_SHIFT;
            at += copied & shim::DIR_CARDS_BYTES;
            guard named < s.enter_ids.len else { break; }
        }
        let id = s.enter_ids[named];
        let length = max(shim::dir_get(id, name), 0);
        at = wire::write_info(w.frames, at, id, name[..length]);
        named += 1;
    }
    var done = 0;
    while done < s.leave_ids.len {
        let take = min(s.leave_ids.len - done, LEAVE_IDS_PER_FRAME);
        at = wire::write_leave_header(w.frames, at, w.tick, take);
        for id in s.leave_ids[done..done + take] { at = wire::write_leave_id(w.frames, at, id); }
        done += take;
    }
    return transport::rel_append(c.net, slot, w.frames[..at]);
}

fn serve(c: Ctx, position: i64, slot: i64) {
    let w .= c.world;
    let s .= c.selection;
    vis::select(c.index, position, s);
    if s.enter_ids.len + s.leave_ids.len > 0 {
        guard announce(c, slot) else {
            drop_session(c, slot);
            return;
        }
    }
    let p .= w.players[slot];
    var tick_end: u8[wire::TICK_END_FRAME_SIZE] = [0; wire::TICK_END_FRAME_SIZE];
    wire::write_tick_end(tick_end, 0, w.tick, p.move_seq, p.x, p.y, p.flags, p.layer);
    let place: i64 = p.socket;
    if w.outgoing[place].len + TRAIN_MESSAGES_MAX > MESSAGE_ROOM { flush(w); }
    var train = transport::train_begin(c.net, slot, w.tick, s.record_total, tick_end.len, w.out, w.out_used);
    if !train.fits {
        flush(w);
        train = transport::train_begin(c.net, slot, w.tick, s.record_total, tick_end.len, w.out, w.out_used);
        guard train.fits else { return; }
    }
    var left = train.records * vis::RECORD_SIZE;
    for run in s.runs {
        guard left > 0 else { break; }
        let bytes = vis::run_bytes(c.index, run);
        let take = min(bytes.len, left);
        transport::train_rows(train, w.out, bytes[..take]);
        left -= take;
    }
    if left > 0 { transport::train_rows(train, w.out, vis::loose_bytes(s)[..left]); }
    w.out_used += transport::train_end(train, w.out, tick_end);
    w.records_sent += train.records;
    for index in transport::train_messages(train) {
        let from, size = transport::train_message(train, index);
        post(w, place, train.address, train.port, train.segment_bytes, from, size);
    }
}

fn fan_out(c: Ctx) {
    let w .= c.world;
    if settings.by_slot {
        for slot in w.players.len {
            guard w.players[slot].joined else { continue; }
            let position = vis::position_of(c.index, w.players[slot].id);
            guard position >= 0 else { continue; }
            serve(c, position, slot);
            if w.out_used >= settings.flush_bytes { flush(w); }
        }
    } else {
        for position in c.index.row_count {
            let id = vis::id_at(c.index, position);
            let slot = (id & SLOT_MASK) - w.first_slot;
            guard slot >= 0 && slot < w.players.len && w.players[slot].id == id else { continue; }
            serve(c, position, slot);
            if w.out_used >= settings.flush_bytes { flush(w); }
        }
    }
    flush(w);
}

fn report(c: Ctx) {
    let w .= c.world;
    var line: u8[>..] = [];
    format(line, "subota worker ", w.worker, " tick ", w.tick, " sessions ", w.present, " players ", w.joined, " board ", w.board_count, " | us/tick");
    var total = 0;
    for phase in PHASE_COUNT {
        format(line, " ", PHASE_NAMES[phase], " ", w.phase_ns[phase] / (w.ticks_timed * 1000));
        total += w.phase_ns[phase];
        w.phase_ns[phase] = 0;
    }
    format(line, " | busy avg ", total / (w.ticks_timed * 1000), " worst ", w.worst_tick_ns / 1000, " late worst ", w.worst_late_ns / 1000,
        " | records/tick ", w.records_sent / w.ticks_timed, " built KB/s ", w.bytes_built * rules::TICKS_PER_SECOND / (w.ticks_timed * 1024));
    var usage = shim::Usage { 0, 0, 0, 0, 0 };
    shim::thread_usage(usage);
    var moved = 0;
    while w.cpus_seen != 0 {
        w.cpus_seen &= w.cpus_seen - 1;
        moved += 1;
    }
    format(line, " | cpu u ", (usage.user_us - w.usage.user_us) / w.ticks_timed, " s ", (usage.system_us - w.usage.system_us) / w.ticks_timed,
        " csw v ", usage.voluntary - w.usage.voluntary, " i ", usage.involuntary - w.usage.involuntary, " on ", usage.cpu, " moved ", moved,
        " | busy35 ", w.busy_over[0], " 40 ", w.busy_over[1], " 45 ", w.busy_over[2], " 50 ", w.busy_over[3],
        " | send worst ", w.worst_send_ns / 1000, " build worst ", w.worst_build_ns / 1000);
    w.usage = usage;
    w.busy_over = [0; BUSY_STEPS];
    w.worst_send_ns = 0;
    w.worst_build_ns = 0;
    if w.worker == 0 {
        var stats = shim::Stats { .. };
        shim::stats_read(stats);
        format(line, " | all workers: sent KB/s ", (stats.bytes_sent - w.bytes_reported) * rules::TICKS_PER_SECOND / (w.ticks_timed as u64 * 1024),
            " datagrams ", stats.datagrams_sent, " dropped ", stats.datagrams_dropped, " send errors ", stats.send_errors,
            " gso ", stats.gso_active, " gso fallbacks ", stats.gso_fallbacks, " received ", stats.datagrams_received,
            " ticks skipped ", stats.ticks_skipped, " barrier timeouts ", stats.barrier_timeouts, " barrier worst us ", stats.worst_barrier_wait_ns / 1000,
            " rows dropped ", stats.board_rows_dropped, " rows missing ", stats.board_rows_missing, " bus dropped ", stats.bus_bytes_dropped);
        w.bytes_reported = stats.bytes_sent;
    }
    line.push('\n');
    if w.worker == 0 {
        var sys: u8[shim::SYS_LINE_BYTES] = [0; shim::SYS_LINE_BYTES];
        let length = shim::sys_line(shim::LIVE_ROOT, sys);
        format(line, "subota sys tick ", w.tick, " | ", sys[..length], "\n");
    }
    write_stderr(line);
    w.ticks_timed = 0;
    w.worst_tick_ns = 0;
    w.worst_late_ns = 0;
    w.records_sent = 0;
    w.bytes_built = 0;
}

fn tick(c: Ctx) {
    let w .= c.world;
    let now = shim::tick_wait(w.worker);
    w.tick = now as! u32;
    w.lap_start = shim::clock_now_ns();
    w.tick_start = w.lap_start;
    w.worst_late_ns = max(w.worst_late_ns, shim::tick_lateness_ns(w.worker));
    w.send_before = w.phase_ns[PHASE_SEND];
    w.build_before = w.phase_ns[PHASE_BUILD];
    let cpu = shim::cpu_now();
    if cpu >= 0 { w.cpus_seen |= 1 as u64 << (cpu % CPU_MASK_BITS) as u64; }
    follow_hotspot(c);
    receive(c);
    flush(w);
    lap(w, PHASE_RECEIVE);
    advance(c);
    game::tick(c);
    publish(c, now);
    lap(w, PHASE_SIMULATE);
    let heard = collect(c, now);
    lap(w, PHASE_BARRIER);
    game::receive(c, w.bus_in[..heard]);
    vis::rebuild(c.index, w.everyone[..w.board_count]);
    lap(w, PHASE_REBUILD);
    fan_out(c);
    lap(w, PHASE_BUILD);
    let busy = w.lap_start - w.tick_start;
    w.worst_tick_ns = max(w.worst_tick_ns, busy);
    w.worst_send_ns = max(w.worst_send_ns, w.phase_ns[PHASE_SEND] - w.send_before);
    w.worst_build_ns = max(w.worst_build_ns, w.phase_ns[PHASE_BUILD] - w.build_before);
    for step in BUSY_STEPS {
        if busy >= BUSY_FIRST_NS + step * BUSY_STEP_NS { w.busy_over[step] += 1; }
    }
    w.ticks_timed += 1;
    if settings.report && w.ticks_timed >= REPORT_TICKS { report(c); }
}

thread_fn run(index: i64) {
    var world = World { .. };
    var net = transport::Transport { .. };
    var index_of_everyone = vis::Index { .. };
    var selection = vis::Selection { .. };
    var game_state = game::State { .. };
    prepare(world, index);
    transport::init(net, random_seed(), random_seed());
    index_of_everyone.vector = settings.kernel > shim::SIMD_NONE;
    game::prepare(game_state, index);
    if settings.pin { shim::worker_pin(index % max(hardware_threads(), 1)); }
    let c = Ctx { world: world, net: net, index: index_of_everyone, selection: selection, game: game_state };
    qput(Ready { worker: index });
    qget<Start>();
    shim::thread_usage(world.usage);
    if index == 0 && settings.report {
        var unused: u8[shim::SYS_LINE_BYTES] = [0; shim::SYS_LINE_BYTES];
        shim::sys_line(shim::LIVE_ROOT, unused);
    }
    loop { tick(c); }
}
