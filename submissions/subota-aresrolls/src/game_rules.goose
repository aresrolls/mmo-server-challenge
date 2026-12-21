namespace play;
import std;
import wire;
import rules;

let OP_CHAT = 0xA0;
let OP_BUY_GEAR = 0xA1;
let OP_CURE = 0xA2;

let OP_PROFILE = 0xB0;
let OP_SAMPLE = 0xB1;
let OP_HEARD = 0xB2;
let OP_ANNOUNCE = 0xB3;
let OP_ROUND = 0xB4;
let OP_NOTICE = 0xB5;

let NOTICE_NONE = 0;
let NOTICE_NOT_ENOUGH_STAMPS = 1;
let NOTICE_GEAR_NOT_AVAILABLE = 2;
let NOTICE_NOT_SICK = 3;
let NOTICE_CHATTING_TOO_FAST = 4;

let BRIGADE_COUNT = 8;
let BRIGADE_MASK = 7;

let GEAR_TIER_MAX = 3;
let GEAR_MASK = 3;
let GEAR_PRICES: u64[4] = [0, 1000, 4000, 15000];

let DOSE_MAX = 10000;
let DOSE_GAIN: u16[4] = [6, 5, 4, 3];
let DOSE_DRAIN = 2;
let DOSE_DRAIN_SICK = 6;
let DOSE_GLOW_FAINT = 2500;
let DOSE_GLOW_BRIGHT = 5000;
let DOSE_SICK = 8000;
let DOSE_RECOVER = DOSE_GLOW_FAINT;
let SICK_TICKS = 300;
let CURE_PRICE = 150;
let CURE_DOSE = 2000;
let MUTANT_RADIUS = rules::HOTSPOT_RADIUS;

let TIER_COUNT = rules::OUTCOME_COUNT;
let SPECIMEN_COUNTS: u8[6] = [8, 6, 5, 4, 3, 2];
let SPECIMEN_FIRST: u8[6] = [0, 8, 14, 19, 23, 26];
let SPECIMEN_TOTAL = 28;
let ANNOUNCE_TIER = 5;
let TOP_TIER = 3;
let ZONE_TIER = 5;
let DEGRADED_TIER = 2;
let FRESH_RANGE = 200;
let STALE_RANGE = 1400;
let PAYOUT_STEP = 20;
let KEEP_STEP = 24;
let PAYOUT_FLOOR = 40;
let KEEP_OUTSIDE = 70;
let KEEP_FLOOR = 20;
let SAMPLE_DEGRADED = 0x80;
let ANNOUNCE_COOLDOWN_TICKS = 100;

let CHAT_BYTES_MAX = 80;
let CHAT_COOLDOWN_TICKS = 40;
let CHAT_RANGE = 150.0;

let FLAG_GEAR_SHIFT = 3;
let FLAG_GLOW_SHIFT = 5;
let FLAG_SICK = 0x80;

let PROFILE_FRAME_SIZE = 22;
let SAMPLE_FRAME_SIZE = 25;
let NOTICE_FRAME_SIZE = 4;
let HEARD_FIXED_SIZE = 8;
let ANNOUNCE_FIXED_SIZE = 10;
let ROUND_FIXED_SIZE = 53;
let ROUND_YOURS_AT = 40;
let HEARD_FRAME_MAX = HEARD_FIXED_SIZE + CHAT_BYTES_MAX;
let ANNOUNCE_FRAME_MAX = ANNOUNCE_FIXED_SIZE + wire::NAME_MAX;
let ROUND_FRAME_MAX = ROUND_FIXED_SIZE + wire::NAME_MAX;
let SCORE_MAX = 0xFFFFFFFF;

let BUS_CHAT = 1;
let BUS_FIND = 2;
let BUS_ROUND = 3;
let BUS_HEADER_SIZE = 3;
let BUS_CHAT_FIXED_SIZE = BUS_HEADER_SIZE + 13;
let BUS_FIND_FIXED_SIZE = BUS_HEADER_SIZE + 7;
let BUS_ROUND_FIXED_SIZE = BUS_HEADER_SIZE + 13 + 12 * BRIGADE_COUNT;
let BUS_CHAT_MAX = BUS_CHAT_FIXED_SIZE + CHAT_BYTES_MAX;
let BUS_FIND_MAX = BUS_FIND_FIXED_SIZE + wire::NAME_MAX;
let BUS_ROUND_MAX = BUS_ROUND_FIXED_SIZE + wire::NAME_MAX;

struct Sheet {
    wallet: u64,
    book: u32,
    round_score: u32,
    round_last: u32,
    chat_ready: u32,
    dose: u16,
    hot_ticks: u16,
    gear: u8,
    brigade: u8,
    sick: bool,
}

struct Tally {
    period: u32,
    totals: u64[BRIGADE_COUNT],
    members: u32[BRIGADE_COUNT],
    best_id: u32,
    best_score: u32,
    best_name: u8[..16],
}

fn enroll(brigade: u8) -> Sheet {
    Sheet { brigade: brigade & BRIGADE_MASK, .. }
}

fn smallest_brigade(members: u32[BRIGADE_COUNT], first: u8) -> u8 {
    var best = first & BRIGADE_MASK;
    for step: u8 in 1..BRIGADE_COUNT {
        let brigade = (first + step) & BRIGADE_MASK;
        if members[brigade] < members[best] { best = brigade; }
    }
    return best;
}

inline fn glow(dose: u16) -> u8 {
    if dose < DOSE_GLOW_FAINT { 0 } else if dose < DOSE_GLOW_BRIGHT { 1 } else if dose < DOSE_SICK { 2 } else { 3 }
}

inline fn flags(s: Sheet&) -> u8 {
    let sick: u8 = if s.sick { FLAG_SICK } else { 0 };
    return (s.brigade & BRIGADE_MASK) | ((s.gear & GEAR_MASK) << FLAG_GEAR_SHIFT) | (glow(s.dose) << FLAG_GLOW_SHIFT) | sick;
}

inline fn in_radius(x: f32, y: f32, centre_x: f32, centre_y: f32, radius: f32) -> bool {
    let dx = x - centre_x;
    let dy = y - centre_y;
    return dx * dx + dy * dy <= radius * radius;
}

inline fn expose(s: Sheet&, inside: bool) -> bool {
    if inside {
        s.dose = min(s.dose + DOSE_GAIN[s.gear & GEAR_MASK], DOSE_MAX);
    } else {
        let drain: u16 = if s.sick { DOSE_DRAIN_SICK } else { DOSE_DRAIN };
        s.dose = if s.dose > drain { s.dose - drain } else { 0 };
    }
    if s.sick {
        guard s.dose < DOSE_RECOVER else { return false; }
        s.sick = false;
        return true;
    }
    guard s.dose >= DOSE_SICK else {
        s.hot_ticks = 0;
        return false;
    }
    s.hot_ticks += 1;
    guard s.hot_ticks >= SICK_TICKS else { return false; }
    s.sick = true;
    s.hot_ticks = 0;
    return true;
}

fn sick_countdown(s: Sheet&) -> u16 {
    if s.sick || s.dose < DOSE_SICK { 0 } else { SICK_TICKS - s.hot_ticks }
}

fn wallet_gain(reward: u64, sick: bool) -> u64 {
    if sick { (reward + 1) / 2 } else { reward }
}

inline fn range_to(x: f32, y: f32, centre_x: f32, centre_y: f32) -> i64 {
    let dx = x - centre_x;
    let dy = y - centre_y;
    return sqrt(dx * dx + dy * dy) as! i64;
}

fn payout_percent(range: i64) -> u64 {
    (100 - (clamp(range, FRESH_RANGE, STALE_RANGE) - FRESH_RANGE) / PAYOUT_STEP) as! u64
}

fn keep_percent(range: i64, inside: bool) -> u64 {
    if inside { 100 } else { (KEEP_OUTSIDE - (clamp(range, FRESH_RANGE, STALE_RANGE) - FRESH_RANGE) / KEEP_STEP) as! u64 }
}

fn field_value(reward: u64, percent: u64) -> u64 {
    max((reward * percent + 50) / 100, 1)
}

fn luck_of(draw: u64) -> u64 {
    ((draw & 0xFFFFFFFF) * 100) >> 32
}

fn keeps(tier: u16, range: i64, inside: bool, draw: u64) -> bool {
    tier < TOP_TIER || inside || (tier < ZONE_TIER && luck_of(draw) < keep_percent(range, false))
}

fn specimen_of(tier: u16, draw: u64) -> u8 {
    mul_hi(draw, SPECIMEN_COUNTS[tier % TIER_COUNT]) as! u8
}

fn book_bit(tier: u16, specimen: u8) -> u8 {
    SPECIMEN_FIRST[tier % TIER_COUNT] + specimen
}

fn collect(s: Sheet&, tier: u16, range: i64, inside: bool, draw: u64) -> u8, u32, bool {
    let kept = keeps(tier, range, inside, draw);
    let paid_tier: u16 = if kept { tier } else { DEGRADED_TIER };
    let value = field_value(rules::outcome_reward(paid_tier), payout_percent(range));
    let specimen = specimen_of(tier, draw);
    let gained = wallet_gain(value, s.sick);
    let one: u32 = 1;
    s.wallet += gained;
    if kept { s.book |= one << book_bit(tier, specimen); }
    s.round_score += value as! u32;
    return specimen, gained as! u32, kept;
}

fn buy_gear(s: Sheet&, tier: u8) -> u8 {
    guard tier <= GEAR_TIER_MAX && tier == s.gear + 1 else { return NOTICE_GEAR_NOT_AVAILABLE; }
    let price = GEAR_PRICES[tier & GEAR_MASK];
    guard s.wallet >= price else { return NOTICE_NOT_ENOUGH_STAMPS; }
    s.wallet -= price;
    s.gear = tier;
    return NOTICE_NONE;
}

fn cure(s: Sheet&) -> u8 {
    guard s.sick else { return NOTICE_NOT_SICK; }
    guard s.wallet >= CURE_PRICE else { return NOTICE_NOT_ENOUGH_STAMPS; }
    s.wallet -= CURE_PRICE;
    s.sick = false;
    s.dose = CURE_DOSE;
    s.hot_ticks = 0;
    return NOTICE_NONE;
}

fn chat_allowed(s: Sheet&, tick: u32) -> bool {
    guard tick >= s.chat_ready else { return false; }
    s.chat_ready = tick + CHAT_COOLDOWN_TICKS;
    return true;
}

fn chat_text(payload: const u8[:]) -> const u8[:], bool {
    guard payload.len >= 2 && payload.len == 1 + payload[0] && payload[0] <= CHAT_BYTES_MAX else { return payload[..0], false; }
    let text = payload[1..];
    return text, wire::valid_utf8(text);
}

fn tally_start(period: u32) -> Tally {
    Tally { period: period, .. }
}

fn leads(score: u32, id: u32, best_score: u32, best_id: u32) -> bool {
    score > best_score || (score > 0 && score == best_score && id < best_id)
}

fn tally_best(t: Tally&, id: u32, score: u32, name: const u8[:]) {
    guard leads(score, id, t.best_score, t.best_id) else { return; }
    t.best_id = id;
    t.best_score = score;
    t.best_name.clear();
    t.best_name.append(name[..min(name.len, wire::NAME_MAX)]);
}

fn tally_member(t: Tally&, brigade: u8, score: u32) {
    t.totals[brigade & BRIGADE_MASK] += score;
    t.members[brigade & BRIGADE_MASK] += 1;
}

fn tally_merge(t: Tally&, totals: u64[BRIGADE_COUNT], members: u32[BRIGADE_COUNT], best_id: u32, best_score: u32, best_name: const u8[:]) {
    for brigade in BRIGADE_COUNT {
        t.totals[brigade] += totals[brigade];
        t.members[brigade] += members[brigade];
    }
    tally_best(t, best_id, best_score, best_name);
}

fn average(t: Tally&, brigade: i64) -> u32 {
    guard t.members[brigade] > 0 else { return 0; }
    return min(t.totals[brigade] / t.members[brigade], SCORE_MAX) as! u32;
}

fn winner(t: Tally&) -> u8 {
    var best: u8 = 0;
    for brigade: u8 in 1..BRIGADE_COUNT {
        if average(t, brigade) > average(t, best) { best = brigade; }
    }
    return best;
}

fn write_profile(out: u8[:], at: i64, s: Sheet&, dose: u16) -> i64 {
    let room = out[at..at + PROFILE_FRAME_SIZE];
    wire::put_u16(room, 0, PROFILE_FRAME_SIZE - wire::LENGTH_PREFIX_SIZE);
    wire::put_u8(room, 2, OP_PROFILE);
    wire::put_u64(room, 3, s.wallet);
    wire::put_u32(room, 11, s.book);
    wire::put_u16(room, 15, dose);
    wire::put_u16(room, 17, sick_countdown(s));
    wire::put_u8(room, 19, s.gear);
    wire::put_u8(room, 20, s.brigade);
    wire::put_u8(room, 21, if s.sick { 1 } else { 0 });
    return at + PROFILE_FRAME_SIZE;
}

fn write_sample(out: u8[:], at: i64, seq: u32, tier: u8, specimen: u8, gained: u32, wallet: u64, book: u32) -> i64 {
    let room = out[at..at + SAMPLE_FRAME_SIZE];
    wire::put_u16(room, 0, SAMPLE_FRAME_SIZE - wire::LENGTH_PREFIX_SIZE);
    wire::put_u8(room, 2, OP_SAMPLE);
    wire::put_u32(room, 3, seq);
    wire::put_u8(room, 7, tier);
    wire::put_u8(room, 8, specimen);
    wire::put_u32(room, 9, gained);
    wire::put_u64(room, 13, wallet);
    wire::put_u32(room, 21, book);
    return at + SAMPLE_FRAME_SIZE;
}

fn write_notice(out: u8[:], at: i64, code: u8) -> i64 {
    let room = out[at..at + NOTICE_FRAME_SIZE];
    wire::put_u16(room, 0, NOTICE_FRAME_SIZE - wire::LENGTH_PREFIX_SIZE);
    wire::put_u8(room, 2, OP_NOTICE);
    wire::put_u8(room, 3, code);
    return at + NOTICE_FRAME_SIZE;
}

fn write_heard(out: u8[:], at: i64, id: u32, text: const u8[:]) -> i64 {
    assert(text.len <= CHAT_BYTES_MAX);
    let size = HEARD_FIXED_SIZE + text.len;
    let room = out[at..at + size];
    wire::put_u16(room, 0, (size - wire::LENGTH_PREFIX_SIZE) as! u16);
    wire::put_u8(room, 2, OP_HEARD);
    wire::put_u32(room, 3, id);
    wire::write_text(room, 7, text);
    return at + size;
}

fn write_announce(out: u8[:], at: i64, id: u32, name: const u8[:], tier: u8, specimen: u8) -> i64 {
    assert(name.len <= wire::NAME_MAX);
    let size = ANNOUNCE_FIXED_SIZE + name.len;
    let room = out[at..at + size];
    wire::put_u16(room, 0, (size - wire::LENGTH_PREFIX_SIZE) as! u16);
    wire::put_u8(room, 2, OP_ANNOUNCE);
    wire::put_u32(room, 3, id);
    let after = wire::write_text(room, 7, name);
    wire::put_u8(room, after, tier);
    wire::put_u8(room, after + 1, specimen);
    return at + size;
}

fn write_round(out: u8[:], at: i64, t: Tally&, yours: u32) -> i64 {
    let size = ROUND_FIXED_SIZE + t.best_name.len;
    let room = out[at..at + size];
    wire::put_u16(room, 0, (size - wire::LENGTH_PREFIX_SIZE) as! u16);
    wire::put_u8(room, 2, OP_ROUND);
    wire::put_u32(room, 3, t.period);
    for brigade in BRIGADE_COUNT { wire::put_u32(room, 7 + 4 * brigade, average(t, brigade)); }
    wire::put_u8(room, 39, winner(t));
    wire::put_u32(room, ROUND_YOURS_AT, yours);
    wire::put_u32(room, 44, t.best_id);
    wire::put_u32(room, 48, t.best_score);
    wire::write_text(room, 52, t.best_name);
    return at + size;
}

fn write_bus_header(out: u8[:], at: i64, kind: u8, payload_size: i64) -> i64 {
    wire::put_u8(out, at, kind);
    return wire::put_u16(out, at + 1, payload_size as! u16);
}

fn write_bus_chat(out: u8[:], at: i64, id: u32, x: f32, y: f32, text: const u8[:]) -> i64 {
    assert(text.len <= CHAT_BYTES_MAX);
    let size = BUS_CHAT_FIXED_SIZE + text.len;
    let room = out[at..at + size];
    write_bus_header(room, 0, BUS_CHAT, size - BUS_HEADER_SIZE);
    wire::put_u32(room, 3, id);
    wire::put_f32(room, 7, x);
    wire::put_f32(room, 11, y);
    wire::write_text(room, 15, text);
    return at + size;
}

fn write_bus_find(out: u8[:], at: i64, id: u32, tier: u8, specimen: u8, name: const u8[:]) -> i64 {
    assert(name.len <= wire::NAME_MAX);
    let size = BUS_FIND_FIXED_SIZE + name.len;
    let room = out[at..at + size];
    write_bus_header(room, 0, BUS_FIND, size - BUS_HEADER_SIZE);
    wire::put_u32(room, 3, id);
    wire::put_u8(room, 7, tier);
    wire::put_u8(room, 8, specimen);
    wire::write_text(room, 9, name);
    return at + size;
}

fn write_bus_round(out: u8[:], at: i64, t: Tally&) -> i64 {
    let size = BUS_ROUND_FIXED_SIZE + t.best_name.len;
    let room = out[at..at + size];
    write_bus_header(room, 0, BUS_ROUND, size - BUS_HEADER_SIZE);
    wire::put_u32(room, 3, t.period);
    for brigade in BRIGADE_COUNT {
        wire::put_u64(room, 7 + 8 * brigade, t.totals[brigade]);
        wire::put_u32(room, 71 + 4 * brigade, t.members[brigade]);
    }
    wire::put_u32(room, 103, t.best_id);
    wire::put_u32(room, 107, t.best_score);
    wire::write_text(room, 111, t.best_name);
    return at + size;
}

enum BusRecord {
    Chat { id: u32, x: f32, y: f32, text: const u8[:] },
    Find { id: u32, tier: u8, specimen: u8, name: const u8[:] },
    Round { period: u32, totals: u64[BRIGADE_COUNT], members: u32[BRIGADE_COUNT], best_id: u32, best_score: u32, best_name: const u8[:] },
    Unknown,
    Broken,
}

fn text_fits(record: const u8[:], at: i64, limit: i64) -> bool {
    at < record.len && record[at] <= limit && record.len == at + 1 + record[at]
}

fn parse_bus_record(data: const u8[:], at: i64) -> BusRecord, i64 {
    guard at >= 0 && at + BUS_HEADER_SIZE <= data.len else { return BusRecord.Broken, at; }
    let kind = data[at];
    let end = at + BUS_HEADER_SIZE + wire::get_u16(data, at + 1);
    guard end <= data.len else { return BusRecord.Broken, at; }
    let record = data[at..end];
    match kind {
        BUS_CHAT => {
            guard text_fits(record, BUS_CHAT_FIXED_SIZE - 1, CHAT_BYTES_MAX) else { return BusRecord.Broken, at; }
            return BusRecord.Chat {
                id: wire::get_u32(record, 3),
                x: wire::get_f32(record, 7),
                y: wire::get_f32(record, 11),
                text: record[BUS_CHAT_FIXED_SIZE..],
            }, end;
        },
        BUS_FIND => {
            guard text_fits(record, BUS_FIND_FIXED_SIZE - 1, wire::NAME_MAX) else { return BusRecord.Broken, at; }
            return BusRecord.Find {
                id: wire::get_u32(record, 3),
                tier: record[7],
                specimen: record[8],
                name: record[BUS_FIND_FIXED_SIZE..],
            }, end;
        },
        BUS_ROUND => {
            guard text_fits(record, BUS_ROUND_FIXED_SIZE - 1, wire::NAME_MAX) else { return BusRecord.Broken, at; }
            var totals: u64[BRIGADE_COUNT] = [0; BRIGADE_COUNT];
            var members: u32[BRIGADE_COUNT] = [0; BRIGADE_COUNT];
            for brigade in BRIGADE_COUNT {
                totals[brigade] = wire::get_u64(record, 7 + 8 * brigade);
                members[brigade] = wire::get_u32(record, 71 + 4 * brigade);
            }
            return BusRecord.Round {
                period: wire::get_u32(record, 3),
                totals: totals,
                members: members,
                best_id: wire::get_u32(record, 103),
                best_score: wire::get_u32(record, 107),
                best_name: record[BUS_ROUND_FIXED_SIZE..],
            }, end;
        },
        _ => { return BusRecord.Unknown, end; },
    }
}

fn each_bus_record<F>(data: const u8[:]) -> bool {
    var at = 0;
    while at < data.len {
        let record, next = parse_bus_record(data, at);
        match record {
            Broken => { return false; },
            _ => {},
        }
        F(record);
        at = next;
    }
    return true;
}
