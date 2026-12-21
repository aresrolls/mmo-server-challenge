namespace game;
import std;
import os;
import shim;
import wire;
import rules;
import transport;
import game_rules;
import worker;

let OUTBOX_BYTES = shim::BUS_BYTES_PER_WORKER - play::BUS_ROUND_MAX;
let GENERATOR_STREAM = 0x53554254;
let BRIGADE_STRIDE = 3;

root struct State {
    generator: rules::SplitMix = rules::SplitMix { 0 },
    first_brigade: u8 = 0,
    staged: i64 = 0,
    events_dropped: i64 = 0,
    round_closed: bool = false,
    announce_ready: u32 = 0,
    round: play::Tally = play::Tally { .. },
    members: u32[play::BRIGADE_COUNT] = [0; play::BRIGADE_COUNT],
    outbox: u8[>..] = [],
}

fn prepare(g: State&, index: i64) {
    g.generator = rules::worker_generator(random_seed() ^ GENERATOR_STREAM, index as u64);
    g.first_brigade = ((index * BRIGADE_STRIDE) % play::BRIGADE_COUNT) as! u8;
    g.outbox.resize(OUTBOX_BYTES, 0);
}

fn deliver(c: worker::Ctx, slot: i64, frame: const u8[:]) {
    if !transport::rel_append(c.net, slot, frame) { worker::drop_session(c, slot); }
}

fn send_profile(c: worker::Ctx, slot: i64, dose: u16) -> bool {
    var frame: u8[play::PROFILE_FRAME_SIZE] = [0; play::PROFILE_FRAME_SIZE];
    play::write_profile(frame, 0, c.world.players[slot].sheet, dose);
    return transport::rel_append(c.net, slot, frame);
}

fn send_notice(c: worker::Ctx, slot: i64, code: u8) -> bool {
    var frame: u8[play::NOTICE_FRAME_SIZE] = [0; play::NOTICE_FRAME_SIZE];
    play::write_notice(frame, 0, code);
    return transport::rel_append(c.net, slot, frame);
}

fn settle(c: worker::Ctx, slot: i64, code: u8) -> bool {
    guard code == play::NOTICE_NONE else { return send_notice(c, slot, code); }
    let p .= c.world.players[slot];
    p.flags = play::flags(p.sheet);
    return send_profile(c, slot, p.sheet.dose);
}

fn stage_room(g: State&, size: i64) -> bool {
    guard g.staged + size <= OUTBOX_BYTES else {
        g.events_dropped += 1;
        return false;
    }
    return true;
}

fn enroll(c: worker::Ctx, slot: i64) -> bool {
    let g .= c.game;
    let p .= c.world.players[slot];
    p.sheet = play::enroll(play::smallest_brigade(g.members, g.first_brigade));
    g.members[p.sheet.brigade & play::BRIGADE_MASK] += 1;
    p.flags = play::flags(p.sheet);
    return send_profile(c, slot, p.sheet.dose);
}

fn sample(c: worker::Ctx, slot: i64, seq: u32, outcome: u16) -> bool {
    let g .= c.game;
    let p .= c.world.players[slot];
    let centre_x = c.world.spot.x as f32;
    let centre_y = c.world.spot.y as f32;
    let range = play::range_to(p.x, p.y, centre_x, centre_y);
    let inside = play::in_radius(p.x, p.y, centre_x, centre_y, play::MUTANT_RADIUS);
    let specimen, gained, kept = play::collect(p.sheet, outcome, range, inside, rules::next_u64(g.generator));
    if kept && outcome == play::ANNOUNCE_TIER && stage_room(g, play::BUS_FIND_MAX) {
        g.staged = play::write_bus_find(g.outbox, g.staged, p.id, outcome as! u8, specimen, p.name);
    }
    let mark: u8 = if kept { 0 } else { play::SAMPLE_DEGRADED };
    var frame: u8[play::SAMPLE_FRAME_SIZE] = [0; play::SAMPLE_FRAME_SIZE];
    play::write_sample(frame, 0, seq, outcome as! u8 | mark, specimen, gained, p.sheet.wallet, p.sheet.book);
    return transport::rel_append(c.net, slot, frame);
}

fn chat(c: worker::Ctx, slot: i64, payload: const u8[:]) -> bool {
    let g .= c.game;
    let p .= c.world.players[slot];
    let text, valid = play::chat_text(payload);
    guard valid else { return true; }
    guard play::chat_allowed(p.sheet, c.world.tick) else { return send_notice(c, slot, play::NOTICE_CHATTING_TOO_FAST); }
    if stage_room(g, play::BUS_CHAT_MAX) { g.staged = play::write_bus_chat(g.outbox, g.staged, p.id, p.x, p.y, text); }
    return true;
}

fn buy_gear(c: worker::Ctx, slot: i64, payload: const u8[:]) -> bool {
    guard payload.len == 1 else { return true; }
    return settle(c, slot, play::buy_gear(c.world.players[slot].sheet, payload[0]));
}

fn cure(c: worker::Ctx, slot: i64, payload: const u8[:]) -> bool {
    guard payload.len == 0 else { return true; }
    return settle(c, slot, play::cure(c.world.players[slot].sheet));
}

fn extension(c: worker::Ctx, slot: i64, opcode: u8, payload: const u8[:]) -> bool {
    match opcode {
        play::OP_CHAT => chat(c, slot, payload),
        play::OP_BUY_GEAR => buy_gear(c, slot, payload),
        play::OP_CURE => cure(c, slot, payload),
        _ => true,
    }
}

fn period_end(c: worker::Ctx) {
    let w .= c.world;
    let g .= c.game;
    g.round = play::tally_start((w.spot.period - 1) as! u32);
    for &p in w.players {
        guard p.joined else { continue; }
        play::tally_member(g.round, p.sheet.brigade, p.sheet.round_score);
        play::tally_best(g.round, p.id, p.sheet.round_score, p.name);
        p.sheet.round_last = p.sheet.round_score;
        p.sheet.round_score = 0;
    }
    g.round_closed = true;
}

fn tick(c: worker::Ctx) {
    let w .= c.world;
    let centre_x = w.spot.x as f32;
    let centre_y = w.spot.y as f32;
    var members: u32[play::BRIGADE_COUNT] = [0; play::BRIGADE_COUNT];
    for slot in w.players.len {
        let p .= w.players[slot];
        guard p.joined else { continue; }
        let dose_before = p.sheet.dose;
        let turned = play::expose(p.sheet, play::in_radius(p.x, p.y, centre_x, centre_y, play::MUTANT_RADIUS));
        p.flags = play::flags(p.sheet);
        members[p.sheet.brigade & play::BRIGADE_MASK] += 1;
        if turned && !send_profile(c, slot, dose_before) { worker::drop_session(c, slot); }
    }
    c.game.members = members;
}

fn publish(c: worker::Ctx, events: u8[:]) -> i64 {
    let g .= c.game;
    var at = 0;
    if g.round_closed {
        at = play::write_bus_round(events, 0, g.round);
        g.round_closed = false;
    }
    events[at..at + g.staged].move_from(g.outbox[..g.staged]);
    at += g.staged;
    g.staged = 0;
    return at;
}

fn hear_chat(c: worker::Ctx, id: u32, x: f32, y: f32, text: const u8[:]) {
    let w .= c.world;
    var frame: u8[play::HEARD_FRAME_MAX] = [0; play::HEARD_FRAME_MAX];
    let end = play::write_heard(frame, 0, id, text);
    for slot in w.players.len {
        let p .= w.players[slot];
        if p.joined && play::in_radius(p.x, p.y, x, y, play::CHAT_RANGE) { deliver(c, slot, frame[..end]); }
    }
}

fn broadcast(c: worker::Ctx, frame: const u8[:]) {
    let w .= c.world;
    for slot in w.players.len {
        if w.players[slot].joined { deliver(c, slot, frame); }
    }
}

fn hear_find(c: worker::Ctx, id: u32, name: const u8[:], tier: u8, specimen: u8) {
    guard c.world.tick >= c.game.announce_ready else { return; }
    c.game.announce_ready = c.world.tick + play::ANNOUNCE_COOLDOWN_TICKS;
    var frame: u8[play::ANNOUNCE_FRAME_MAX] = [0; play::ANNOUNCE_FRAME_MAX];
    let end = play::write_announce(frame, 0, id, name, tier, specimen);
    broadcast(c, frame[..end]);
}

fn send_round(c: worker::Ctx, board: play::Tally&) {
    let w .= c.world;
    var frame: u8[play::ROUND_FRAME_MAX] = [0; play::ROUND_FRAME_MAX];
    let end = play::write_round(frame, 0, board, 0);
    for slot in w.players.len {
        let p .= w.players[slot];
        guard p.joined else { continue; }
        wire::put_u32(frame, play::ROUND_YOURS_AT, p.sheet.round_last);
        p.sheet.round_last = 0;
        deliver(c, slot, frame[..end]);
    }
}

fn receive(c: worker::Ctx, events: const u8[:]) {
    guard events.len > 0 else { return; }
    var board = play::tally_start(0);
    var shares = 0;
    play::each_bus_record(events) { record =>
        match record {
            Chat said => hear_chat(c, said.id, said.x, said.y, said.text),
            Find found => hear_find(c, found.id, found.name, found.tier, found.specimen),
            Round share => {
                if shares == 0 { board.period = share.period; }
                if share.period == board.period {
                    play::tally_merge(board, share.totals, share.members, share.best_id, share.best_score, share.best_name);
                    shares += 1;
                }
            },
            _ => {},
        }
    };
    if shares > 0 { send_round(c, board); }
}
