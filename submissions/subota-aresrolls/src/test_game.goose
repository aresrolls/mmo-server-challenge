import std;
import wire;
import rules;
import game_rules;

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

fn stand(s: play::Sheet&, inside: bool, ticks: i64) -> i64 {
    var sick_at = -1;
    for tick in ticks {
        if play::expose(s, inside) && sick_at < 0 { sick_at = tick + 1; }
    }
    return sick_at;
}

fn test_constants() {
    check(play::OP_CHAT == 0xA0 && play::OP_BUY_GEAR == 0xA1 && play::OP_CURE == 0xA2, "client opcodes");
    check(play::OP_PROFILE == 0xB0 && play::OP_SAMPLE == 0xB1 && play::OP_HEARD == 0xB2 && play::OP_ANNOUNCE == 0xB3 &&
          play::OP_ROUND == 0xB4 && play::OP_NOTICE == 0xB5, "server opcodes");
    check(play::OP_CHAT >= wire::EXTENSION_FIRST && play::OP_NOTICE <= wire::EXTENSION_LAST, "opcodes are extensions");
    check(play::DOSE_GAIN[0] == 10 && play::DOSE_GAIN[1] == 7 && play::DOSE_GAIN[2] == 5 && play::DOSE_GAIN[3] == 3, "dose gain per gear tier");
    check(play::DOSE_DRAIN == 5 && play::DOSE_MAX == 10000 && play::DOSE_SICK == 8000 && play::SICK_TICKS == 200, "dose limits");
    check(play::GEAR_PRICES[1] == 100 && play::GEAR_PRICES[2] == 500 && play::GEAR_PRICES[3] == 2500, "gear prices");
    check(play::CURE_PRICE == 50 && play::CURE_DOSE == 4000, "cure price and dose");
    check(play::CHAT_BYTES_MAX == 80 && play::CHAT_COOLDOWN_TICKS == 40 && play::CHAT_RANGE == 150.0, "chat limits");
    check(play::MUTANT_RADIUS == 200.0, "mutant radius is the hotspot radius");
    var first = 0;
    var consistent = true;
    for tier in play::TIER_COUNT {
        if play::SPECIMEN_FIRST[tier] != first { consistent = false; }
        first += play::SPECIMEN_COUNTS[tier];
    }
    check(consistent && first == play::SPECIMEN_TOTAL && first == 28 && play::TIER_COUNT == 6, "specimen offsets are the prefix sums of 8 6 5 4 3 2");
    check(play::BUS_ROUND_MAX == 96 && play::BUS_CHAT_MAX == 96 && play::BUS_FIND_MAX == 26, "bus record size limits");
}

fn test_dose() {
    var s = play::enroll(3);
    check(s.brigade == 3 && s.dose == 0 && s.wallet == 0 && s.book == 0 && s.gear == 0 && !s.sick, "enrolled sheet starts empty");
    check(play::enroll(11).brigade == 3, "brigade wraps into 0..7");
    stand(s, false, 10);
    check(s.dose == 0, "dose does not fall below zero");
    stand(s, true, 1);
    check(s.dose == 10, "tier 0 gains 10 per tick inside");
    stand(s, false, 1);
    check(s.dose == 5, "dose drains 5 per tick outside");
    stand(s, false, 1);
    stand(s, false, 1);
    check(s.dose == 0, "drain stops at zero from 5");
    s.dose = 3;
    stand(s, false, 1);
    check(s.dose == 0, "drain clamps a dose below the drain step");
    for tier: u8 in 0..4 {
        var t = play::enroll(0);
        t.gear = tier;
        stand(t, true, 100);
        check(t.dose == 100 * play::DOSE_GAIN[tier], str("gear tier ", tier, " gain over 100 ticks"));
    }
    var full = play::enroll(0);
    full.sick = true;
    stand(full, true, 1500);
    check(full.dose == 10000, "dose clamps at 10000");
    full.gear = 1;
    full.dose = 9996;
    stand(full, true, 1);
    check(full.dose == 10000, "clamp with a gain that overshoots");
    check(play::in_radius(100.0, 100.0, 300.0, 100.0, 200.0), "distance equal to the radius is inside");
    check(!play::in_radius(100.0, 100.0, 300.5, 100.0, 200.0), "just beyond the radius is outside");
    check(play::in_radius(5000.0, 5000.0, 5120.0, 5160.0, 200.0), "diagonal inside");
    check(!play::in_radius(5000.0, 5000.0, 5150.0, 5150.0, 200.0), "diagonal outside");
}

fn test_sickness() {
    var s = play::enroll(0);
    let sick_at = stand(s, true, 2000);
    check(sick_at == 999, "tier 0 falls sick on tick 999: 800 ticks to 8000 then the 200th tick at or above it");
    check(s.sick && s.hot_ticks == 0, "sick flag set and counter cleared");
    check(play::sick_countdown(s) == 0, "no countdown while sick");

    var t = play::enroll(0);
    stand(t, true, 799);
    check(t.dose == 7990 && play::sick_countdown(t) == 0, "no countdown below 8000");
    stand(t, true, 1);
    check(t.dose == 8000 && t.hot_ticks == 1 && play::sick_countdown(t) == 199, "countdown starts at 199 on reaching 8000");
    stand(t, true, 198);
    check(!t.sick && play::sick_countdown(t) == 1, "one tick left after 199 ticks at or above 8000");
    check(stand(t, false, 1) == 1 && t.dose == 9975, "the 200th tick counts outside the radius too");

    var u = play::enroll(0);
    stand(u, true, 801);
    stand(u, false, 2);
    check(u.dose == 8000 && u.hot_ticks == 4 && play::sick_countdown(u) == 196, "draining at or above 8000 keeps counting");
    stand(u, false, 1);
    check(!u.sick && u.dose == 7995 && u.hot_ticks == 0 && play::sick_countdown(u) == 0, "dropping below 8000 resets the countdown");
    check(stand(u, true, 300) == 200, "the countdown starts over: back at 8005 on the first tick, sick on the 200th");

    var geared = play::enroll(0);
    geared.gear = 3;
    check(stand(geared, true, 4000) == 2866, "tier 3 gear: 2667 ticks to 8001 then 199 more");

    var edge = play::enroll(0);
    edge.dose = 9990;
    stand(edge, true, 100);
    stand(edge, false, 99);
    check(edge.hot_ticks == 199 && !edge.sick && edge.dose == 9505, "draining above 8000 keeps counting");
    check(stand(edge, false, 1) == 1, "sick outside the radius while the dose stays at or above 8000");
}

fn test_purchases() {
    var s = play::enroll(0);
    check(play::buy_gear(s, 1) == play::NOTICE_NOT_ENOUGH_STAMPS && s.gear == 0, "tier 1 with an empty wallet");
    s.wallet = 99;
    check(play::buy_gear(s, 1) == play::NOTICE_NOT_ENOUGH_STAMPS && s.wallet == 99, "tier 1 with 99 stamps");
    s.wallet = 100;
    check(play::buy_gear(s, 2) == play::NOTICE_GEAR_NOT_AVAILABLE, "tier 2 before tier 1");
    check(play::buy_gear(s, 0) == play::NOTICE_GEAR_NOT_AVAILABLE, "tier 0 is not for sale");
    check(play::buy_gear(s, 4) == play::NOTICE_GEAR_NOT_AVAILABLE && play::buy_gear(s, 255) == play::NOTICE_GEAR_NOT_AVAILABLE, "unknown tiers");
    check(play::buy_gear(s, 1) == play::NOTICE_NONE && s.gear == 1 && s.wallet == 0, "tier 1 costs 100");
    s.wallet = 4000;
    check(play::buy_gear(s, 1) == play::NOTICE_GEAR_NOT_AVAILABLE && s.wallet == 4000, "tier 1 twice");
    check(play::buy_gear(s, 3) == play::NOTICE_GEAR_NOT_AVAILABLE, "tier 3 before tier 2");
    check(play::buy_gear(s, 2) == play::NOTICE_NONE && s.gear == 2 && s.wallet == 3500, "tier 2 costs 500");
    check(play::buy_gear(s, 3) == play::NOTICE_NONE && s.gear == 3 && s.wallet == 1000, "tier 3 costs 2500");
    check(play::buy_gear(s, 3) == play::NOTICE_GEAR_NOT_AVAILABLE && play::buy_gear(s, 4) == play::NOTICE_GEAR_NOT_AVAILABLE, "nothing past tier 3");

    var p = play::enroll(0);
    p.wallet = 500;
    check(play::cure(p) == play::NOTICE_NOT_SICK && p.wallet == 500, "cure while healthy");
    p.sick = true;
    p.dose = 9000;
    p.wallet = 49;
    check(play::cure(p) == play::NOTICE_NOT_ENOUGH_STAMPS && p.sick && p.dose == 9000, "cure with 49 stamps");
    p.wallet = 50;
    check(play::cure(p) == play::NOTICE_NONE && !p.sick && p.dose == 4000 && p.wallet == 0 && p.hot_ticks == 0, "cure costs 50 and sets the dose to 4000");
    check(play::cure(p) == play::NOTICE_NOT_SICK, "cure twice");
}

fn test_wallet() {
    check(play::wallet_gain(1, false) == 1 && play::wallet_gain(10000, false) == 10000, "healthy gain is the reward");
    check(play::wallet_gain(1, true) == 1 && play::wallet_gain(5, true) == 3 && play::wallet_gain(25, true) == 13 &&
          play::wallet_gain(100, true) == 50 && play::wallet_gain(1000, true) == 500 && play::wallet_gain(10000, true) == 5000, "sick gain is (reward + 1) / 2");
    var s = play::enroll(5);
    let specimen, gained = play::collect(s, 2, 0);
    check(specimen == 0 && gained == 25 && s.wallet == 25 && s.round_score == 25 && s.book == 1 << 14, "healthy tier 2 sample");
    s.sick = true;
    let second, halved = play::collect(s, 1, 0xFFFFFFFFFFFFFFFF);
    check(second == 5 && halved == 3 && s.wallet == 28 && s.round_score == 30, "sick sample halves the wallet gain, not the round score");
    check(s.book == (1 << 14) | (1 << 13), "book keeps both specimens");
    play::collect(s, 2, 0);
    check(s.book == (1 << 14) | (1 << 13) && s.wallet == 41, "a repeated specimen sets no new bit");
}

fn test_specimens() {
    var in_range = true;
    var first_and_last = true;
    for tier: u16 in 0..6 {
        let count = play::SPECIMEN_COUNTS[tier];
        if play::specimen_of(tier, 0) != 0 || play::specimen_of(tier, 0xFFFFFFFFFFFFFFFF) != count - 1 { first_and_last = false; }
        var generator = rules::SplitMix { 7 + tier };
        var seen: u32 = 0;
        for draw in 2000 {
            let specimen = play::specimen_of(tier, rules::next_u64(generator));
            if specimen >= count { in_range = false; }
            seen |= 1 << specimen;
        }
        check(seen == (1 << count) - 1, str("tier ", tier, " reaches every specimen"));
    }
    check(in_range, "specimens stay inside their tier");
    check(first_and_last, "lowest and highest draws map to the first and last specimen");
    check(play::book_bit(0, 0) == 0 && play::book_bit(0, 7) == 7 && play::book_bit(1, 0) == 8 && play::book_bit(1, 5) == 13 &&
          play::book_bit(2, 0) == 14 && play::book_bit(2, 4) == 18 && play::book_bit(3, 0) == 19 && play::book_bit(3, 3) == 22 &&
          play::book_bit(4, 0) == 23 && play::book_bit(4, 2) == 25 && play::book_bit(5, 0) == 26 && play::book_bit(5, 1) == 27, "book bit indexes");
    var counts: i64[8] = [0; 8];
    var generator = rules::SplitMix { 99 };
    for draw in 80000 { counts[play::specimen_of(0, rules::next_u64(generator)) & 7] += 1; }
    var even = true;
    for count in counts {
        if count < 9500 || count > 10500 { even = false; }
    }
    check(even, "tier 0 specimens are uniform within 5 percent over 80000 draws");
    var s = play::enroll(0);
    var all = rules::SplitMix { 5 };
    for draw in 4000 { play::collect(s, (draw % 6) as! u16, rules::next_u64(all)); }
    check(s.book == (1 << 28) - 1, "a full book has exactly 28 bits");
}

fn test_flags() {
    var s = play::enroll(5);
    check(play::flags(s) == 5, "brigade in bits 0-2");
    s.gear = 2;
    check(play::flags(s) == 5 | (2 << 3), "gear in bits 3-4");
    s.dose = 2499;
    check(play::flags(s) >> 5 == 0, "glow 0 below 25 percent");
    s.dose = 2500;
    check((play::flags(s) >> 5) & 3 == 1, "glow 1 from 25 percent");
    s.dose = 4999;
    check((play::flags(s) >> 5) & 3 == 1, "glow 1 below 50 percent");
    s.dose = 5000;
    check((play::flags(s) >> 5) & 3 == 2, "glow 2 from 50 percent");
    s.dose = 7999;
    check((play::flags(s) >> 5) & 3 == 2, "glow 2 below 80 percent");
    s.dose = 8000;
    check((play::flags(s) >> 5) & 3 == 3, "glow 3 from 80 percent");
    s.dose = 10000;
    s.gear = 3;
    s.brigade = 7;
    s.sick = true;
    check(play::flags(s) == 0xFF, "every field at its maximum fills the byte");
    s.sick = false;
    check(play::flags(s) == 0x7F, "sick is bit 7");
    let fresh = play::enroll(0);
    check(play::flags(fresh) == 0, "fresh player in brigade 0 has flags 0");
}

fn test_chat_rules() {
    var s = play::enroll(0);
    check(play::chat_allowed(s, 0), "first message at tick 0");
    check(!play::chat_allowed(s, 39), "second message 39 ticks later is too fast");
    check(play::chat_allowed(s, 40), "second message 40 ticks later");
    check(!play::chat_allowed(s, 41) && play::chat_allowed(s, 80), "a refused message does not extend the wait");
    let good: u8[6] = [5, 'h', 'e', 'l', 'l', 'o'];
    let text, valid = play::chat_text(good);
    check(valid && text == "hello", "chat text");
    let short: u8[6] = [6, 'h', 'e', 'l', 'l', 'o'];
    let long: u8[6] = [4, 'h', 'e', 'l', 'l', 'o'];
    let empty: u8[1] = [0];
    let none: u8[0] = [];
    let broken: u8[3] = [2, 0xC3, 0x28];
    let short_text, short_valid = play::chat_text(short);
    let long_text, long_valid = play::chat_text(long);
    let empty_text, empty_valid = play::chat_text(empty);
    let none_text, none_valid = play::chat_text(none);
    let broken_text, broken_valid = play::chat_text(broken);
    check(!short_valid && !long_valid, "length byte must match the payload");
    check(!empty_valid && !none_valid, "empty text and empty payload are ignored");
    check(!broken_valid, "invalid UTF-8 is ignored");
    var most: u8[81] = ['a'; 81];
    most[0] = 80;
    var over: u8[82] = ['a'; 82];
    over[0] = 81;
    let most_text, most_valid = play::chat_text(most);
    let over_text, over_valid = play::chat_text(over);
    check(most_valid && most_text.len == 80 && !over_valid, "80 bytes pass and 81 do not");
}

fn test_frames() {
    var out: u8[128] = [0xEE; 128];
    var s = play::enroll(6);
    s.wallet = 0x0102030405060708;
    s.book = 0x0A0B0C0D;
    s.dose = 8100;
    s.hot_ticks = 30;
    s.gear = 2;
    let profile: u8[22] = [20, 0, 0xB0, 8, 7, 6, 5, 4, 3, 2, 1, 0x0D, 0x0C, 0x0B, 0x0A, 0xA4, 0x1F, 170, 0, 2, 6, 0];
    check(play::write_profile(out, 5, s, s.dose) == 27 && out[5..27] == profile && out[4] == 0xEE && out[27] == 0xEE, "PROFILE bytes");
    s.sick = true;
    play::write_profile(out, 0, s, 7990);
    check(out[17] == 0 && out[18] == 0 && out[21] == 1 && wire::get_u16(out, 15) == 7990, "PROFILE of a sick player has no countdown and carries the dose it is given");

    let sample: u8[25] = [23, 0, 0xB1, 0x78, 0x56, 0x34, 0x12, 4, 2, 0xE8, 3, 0, 0, 9, 8, 7, 6, 5, 4, 3, 2, 0, 0, 0, 2];
    check(play::write_sample(out, 0, 0x12345678, 4, 2, 1000, 0x0203040506070809, 1 << 25) == 25 && out[..25] == sample, "SAMPLE bytes");

    let notice: u8[4] = [2, 0, 0xB5, 3];
    check(play::write_notice(out, 0, 3) == 4 && out[..4] == notice, "NOTICE bytes");

    let heard: u8[10] = [8, 0, 0xB2, 4, 3, 2, 1, 2, 'h', 'i'];
    check(play::write_heard(out, 0, 0x01020304, "hi") == 10 && out[..10] == heard, "CHAT bytes");

    let announce: u8[13] = [11, 0, 0xB3, 4, 3, 2, 1, 3, 'A', 'n', 'a', 5, 1];
    check(play::write_announce(out, 0, 0x01020304, "Ana", 5, 1) == 13 && out[..13] == announce, "ANNOUNCE bytes");

    var board = play::tally_start(7);
    for brigade: u64 in 0..play::BRIGADE_COUNT { board.totals[brigade] = 10 * brigade; }
    board.totals[2] = 0x1FFFFFFFF;
    play::tally_best(board, 0x00050006, 1234, "Olga");
    let end = play::write_round(out, 0, board, 77);
    check(end == 57 && wire::get_u16(out, 0) == 55 && out[2] == 0xB4 && wire::get_u32(out, 3) == 7, "ROUND header and period");
    check(wire::get_u32(out, 7) == 0 && wire::get_u32(out, 11) == 10 && wire::get_u32(out, 15) == 0xFFFFFFFF && wire::get_u32(out, 35) == 70, "ROUND totals saturate at u32");
    check(out[39] == 2 && wire::get_u32(out, play::ROUND_YOURS_AT) == 77, "ROUND winner and own score");
    check(wire::get_u32(out, 44) == 0x00050006 && wire::get_u32(out, 48) == 1234 && out[52] == 4 && out[53..57] == "Olga", "ROUND best contributor");
    let nobody = play::tally_start(3);
    check(play::write_round(out, 0, nobody, 0) == 53 && wire::get_u32(out, 44) == 0 && out[52] == 0 && out[39] == 0, "ROUND with no scores has id 0, no name and winner 0");
}

fn test_rounds() {
    let none: u64[8] = [0; 8];
    check(play::winner(none) == 0, "all zero totals: brigade 0");
    let clear: u64[8] = [1, 2, 3, 99, 5, 6, 7, 8];
    check(play::winner(clear) == 3, "highest total wins");
    let tie: u64[8] = [4, 9, 2, 9, 9, 1, 0, 3];
    check(play::winner(tie) == 1, "lowest index wins a tie");
    let last: u64[8] = [0, 0, 0, 0, 0, 0, 0, 1];
    check(play::winner(last) == 7, "last brigade can win");

    check(play::leads(5, 9, 0, 0) && !play::leads(0, 9, 0, 0), "a score beats nobody, zero does not");
    check(play::leads(6, 9, 5, 1) && !play::leads(4, 1, 5, 9), "higher score leads whatever the id");
    check(play::leads(5, 1, 5, 9) && !play::leads(5, 9, 5, 1) && !play::leads(5, 9, 5, 9), "equal scores: lower id leads");

    var first = play::tally_start(4);
    first.totals[0] = 10;
    first.totals[3] = 7;
    play::tally_best(first, 300, 10, "Anna");
    var second = play::tally_start(4);
    second.totals[3] = 5;
    second.totals[7] = 11;
    play::tally_best(second, 200, 10, "Boris");
    play::tally_best(second, 250, 3, "Vera");

    var forward = play::tally_start(4);
    play::tally_merge(forward, first.totals, first.best_id, first.best_score, first.best_name);
    play::tally_merge(forward, second.totals, second.best_id, second.best_score, second.best_name);
    var backward = play::tally_start(4);
    play::tally_merge(backward, second.totals, second.best_id, second.best_score, second.best_name);
    play::tally_merge(backward, first.totals, first.best_id, first.best_score, first.best_name);
    check(forward.totals[0] == 10 && forward.totals[3] == 12 && forward.totals[7] == 11 && forward.totals[1] == 0, "merged totals add up per brigade");
    check(play::winner(forward.totals) == 3, "winner of the merged totals");
    check(forward.best_id == 200 && forward.best_score == 10 && forward.best_name == "Boris", "best contributor: equal scores go to the lower id");
    check(backward.totals == forward.totals && backward.best_id == forward.best_id && backward.best_name == forward.best_name, "merge order does not matter");
    check(play::wire_total(5) == 5 && play::wire_total(0xFFFFFFFF) == 0xFFFFFFFF && play::wire_total(0x100000000) == 0xFFFFFFFF, "wire totals saturate");
}

fn test_bus() {
    var bus: u8[512] = [0xEE; 512];
    var share = play::tally_start(12);
    for brigade: u64 in 0..play::BRIGADE_COUNT { share.totals[brigade] = 0x100000000 + brigade; }
    play::tally_best(share, 0x00070003, 10000, "Yuri Gagarin 61");
    var at = play::write_bus_round(bus, 0, share);
    check(at == play::BUS_ROUND_FIXED_SIZE + 15 && bus[0] == play::BUS_ROUND && wire::get_u16(bus, 1) == at - 3, "round share record header");
    let chat_at = at;
    at = play::write_bus_chat(bus, at, 0x00010002, 1234.5, 6789.25, "privet");
    check(at - chat_at == play::BUS_CHAT_FIXED_SIZE + 6 && bus[chat_at] == play::BUS_CHAT, "chat record header");
    let find_at = at;
    at = play::write_bus_find(bus, at, 0x00020009, 5, 1, "Masha");
    check(at - find_at == play::BUS_FIND_FIXED_SIZE + 5 && bus[find_at] == play::BUS_FIND, "find record header");
    let unknown_at = at;
    at = play::write_bus_header(bus, at, 200, 2) + 2;
    let empty_at = at;
    at = play::write_bus_chat(bus, at, 9, 0.0, 0.0, "");
    check(bus[at] == 0xEE, "writers stay inside their record");

    var order: u8[..8] = [];
    var matched = 0;
    let whole = play::each_bus_record(bus[..at]) { record =>
        match record {
            Round round => {
                order.push('R');
                var totals_match = true;
                for brigade: u64 in 0..play::BRIGADE_COUNT {
                    if round.totals[brigade] != 0x100000000 + brigade { totals_match = false; }
                }
                if round.period == 12 && totals_match && round.best_id == 0x00070003 && round.best_score == 10000 && round.best_name == "Yuri Gagarin 61" { matched += 1; }
            },
            Chat chat => {
                order.push('C');
                if chat.id == 0x00010002 && chat.x == 1234.5 && chat.y == 6789.25 && chat.text == "privet" { matched += 1; }
                if chat.id == 9 && chat.text.len == 0 { matched += 1; }
            },
            Find find => {
                order.push('F');
                if find.id == 0x00020009 && find.tier == 5 && find.specimen == 1 && find.name == "Masha" { matched += 1; }
            },
            Unknown => { order.push('U'); },
            Broken => { order.push('B'); },
        }
    };
    check(whole && order == "RCFUC" && matched == 4, "records decode in order with their fields");
    check(unknown_at > find_at && empty_at == unknown_at + 5, "unknown kinds are skipped by their length");

    var seen = 0;
    check(!play::each_bus_record(bus[..at - 1]) { record => seen += 1; } && seen == 4, "a truncated tail stops the walk after the whole records");
    check(!play::each_bus_record(bus[..2]) { record => seen += 1; }, "a truncated header is broken");
    check(play::each_bus_record(bus[..0]) { record => seen += 1; }, "an empty bus is whole");

    var bad: u8[32] = [0; 32];
    let bad_end = play::write_bus_chat(bad, 0, 1, 0.0, 0.0, "abc");
    bad[play::BUS_CHAT_FIXED_SIZE - 1] = 9;
    check(!play::each_bus_record(bad[..bad_end]) { record => seen += 1; }, "a text length that disagrees with the record length is broken");
    bad[play::BUS_CHAT_FIXED_SIZE - 1] = 3;
    wire::put_u16(bad, 1, 5);
    check(!play::each_bus_record(bad[..bad_end]) { record => seen += 1; }, "a record too short for its kind is broken");

    var workers: u8[512] = [0; 512];
    var first = play::tally_start(2);
    first.totals[1] = 40;
    play::tally_best(first, 70, 30, "Lev");
    var second = play::tally_start(2);
    second.totals[1] = 2;
    second.totals[6] = 42;
    play::tally_best(second, 50, 30, "Nina");
    var end = play::write_bus_round(workers, 0, first);
    end = play::write_bus_chat(workers, end, 1, 0.0, 0.0, "x");
    end = play::write_bus_round(workers, end, second);
    var board = play::tally_start(2);
    play::each_bus_record(workers[..end]) { record =>
        match record {
            Round share => play::tally_merge(board, share.totals, share.best_id, share.best_score, share.best_name),
            _ => {},
        }
    };
    check(board.totals[1] == 42 && board.totals[6] == 42 && play::winner(board.totals) == 1, "two workers' shares sum to one board, tie to the lower brigade");
    check(board.best_id == 50 && board.best_name == "Nina", "best contributor across workers");
}

fn main() {
    test_constants();
    test_dose();
    test_sickness();
    test_purchases();
    test_wallet();
    test_specimens();
    test_flags();
    test_chat_rules();
    test_frames();
    test_rounds();
    test_bus();
    print(checks - failures, " of ", checks, " checks passed");
    if failures > 0 { exit(1); }
}
