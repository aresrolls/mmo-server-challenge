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

fn follow(s: play::Sheet&, inside: i64, outside: i64, visits: i64) -> i64, i64 {
    for visit in visits {
        for tick in inside + outside {
            if play::expose(s, tick < inside) { return visit, tick + 1; }
        }
    }
    return -1, 0;
}

fn test_constants() {
    check(play::OP_CHAT == 0xA0 && play::OP_BUY_GEAR == 0xA1 && play::OP_CURE == 0xA2, "client opcodes");
    check(play::OP_PROFILE == 0xB0 && play::OP_SAMPLE == 0xB1 && play::OP_HEARD == 0xB2 && play::OP_ANNOUNCE == 0xB3 &&
          play::OP_ROUND == 0xB4 && play::OP_NOTICE == 0xB5, "server opcodes");
    check(play::OP_CHAT >= wire::EXTENSION_FIRST && play::OP_NOTICE <= wire::EXTENSION_LAST, "opcodes are extensions");
    check(play::DOSE_GAIN[0] == 6 && play::DOSE_GAIN[1] == 5 && play::DOSE_GAIN[2] == 4 && play::DOSE_GAIN[3] == 3, "dose gain per gear tier");
    check(play::DOSE_DRAIN == 2 && play::DOSE_DRAIN_SICK == 6 && play::DOSE_DRAIN_SICK >= play::DOSE_GAIN[0], "dose drains 2 per tick, 6 while sick, and the sick drain is no slower than the fastest gain");
    check(play::DOSE_MAX == 10000 && play::DOSE_SICK == 8000 && play::SICK_TICKS == 300, "dose limits");
    check(play::DOSE_RECOVER == 2500 && play::DOSE_RECOVER == play::DOSE_GLOW_FAINT && play::CURE_DOSE < play::DOSE_RECOVER, "sickness passes where the glow ends, and a cure leaves the dose below that");
    check(play::GEAR_PRICES[1] == 1000 && play::GEAR_PRICES[2] == 4000 && play::GEAR_PRICES[3] == 15000, "gear prices");
    check(play::CURE_PRICE == 150 && play::CURE_DOSE == 2000, "cure price and dose");
    check(play::CHAT_BYTES_MAX == 80 && play::CHAT_COOLDOWN_TICKS == 40 && play::CHAT_RANGE == 150.0, "chat limits");
    check(play::MUTANT_RADIUS == 200.0, "mutant radius is the hotspot radius");
    var first = 0;
    var consistent = true;
    for tier in play::TIER_COUNT {
        if play::SPECIMEN_FIRST[tier] != first { consistent = false; }
        first += play::SPECIMEN_COUNTS[tier];
    }
    check(consistent && first == play::SPECIMEN_TOTAL && first == 28 && play::TIER_COUNT == 6, "specimen offsets are the prefix sums of 8 6 5 4 3 2");
    check(play::BUS_ROUND_MAX == 128 && play::BUS_CHAT_MAX == 96 && play::BUS_FIND_MAX == 26, "bus record size limits");
}

fn test_dose() {
    var s = play::enroll(3);
    check(s.brigade == 3 && s.dose == 0 && s.wallet == 0 && s.book == 0 && s.gear == 0 && !s.sick, "enrolled sheet starts empty");
    check(play::enroll(11).brigade == 3, "brigade wraps into 0..7");
    stand(s, false, 10);
    check(s.dose == 0, "dose does not fall below zero");
    stand(s, true, 1);
    check(s.dose == 6, "tier 0 gains 6 per tick inside");
    stand(s, false, 1);
    check(s.dose == 4, "dose drains 2 per tick outside");
    stand(s, false, 2);
    stand(s, false, 1);
    check(s.dose == 0, "drain stops at zero from 2");
    s.dose = 1;
    stand(s, false, 1);
    check(s.dose == 0, "drain clamps a dose below the drain step");
    var ill = play::enroll(0);
    ill.sick = true;
    ill.dose = 9000;
    stand(ill, false, 1);
    check(ill.dose == 8994 && ill.sick, "a sick player's dose drains 6 per tick outside");
    stand(ill, true, 1);
    check(ill.dose == 9000, "a sick player gains like anyone else inside");
    ill.dose = 4;
    check(stand(ill, false, 1) == 1 && ill.dose == 0 && !ill.sick, "the sick drain clamps at zero too");
    for tier: u8 in 0..4 {
        var t = play::enroll(0);
        t.gear = tier;
        stand(t, true, 100);
        check(t.dose == 100 * play::DOSE_GAIN[tier], str("gear tier ", tier, " gain over 100 ticks"));
    }
    var full = play::enroll(0);
    full.sick = true;
    stand(full, true, 2000);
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
    check(sick_at == 1633, "tier 0 falls sick on tick 1633: 1334 ticks to 8004 then the 300th tick at or above 8000");
    check(s.sick && s.hot_ticks == 0, "sick flag set and counter cleared");
    check(play::sick_countdown(s) == 0, "no countdown while sick");

    var t = play::enroll(0);
    stand(t, true, 1333);
    check(t.dose == 7998 && play::sick_countdown(t) == 0, "no countdown below 8000");
    stand(t, true, 1);
    check(t.dose == 8004 && t.hot_ticks == 1 && play::sick_countdown(t) == 299, "countdown starts at 299 on reaching 8000");
    stand(t, true, 298);
    check(!t.sick && play::sick_countdown(t) == 1, "one tick left after 299 ticks at or above 8000");
    check(stand(t, false, 1) == 1 && t.dose == 9790, "the 300th tick counts outside the radius too, and still drains at the healthy rate");
    stand(t, false, 1);
    check(t.dose == 9784, "from the next tick on the dose drains at the sick rate");

    var u = play::enroll(0);
    stand(u, true, 1334);
    stand(u, false, 2);
    check(u.dose == 8000 && u.hot_ticks == 3 && play::sick_countdown(u) == 297, "draining at or above 8000 keeps counting");
    stand(u, false, 1);
    check(!u.sick && u.dose == 7998 && u.hot_ticks == 0 && play::sick_countdown(u) == 0, "dropping below 8000 resets the countdown");
    check(stand(u, true, 400) == 300, "the countdown starts over: back at 8004 on the first tick, sick on the 300th");

    var leaver = play::enroll(0);
    stand(leaver, true, 1408);
    check(leaver.dose == 8448 && leaver.hot_ticks == 75, "75 ticks into the countdown at dose 8448");
    check(stand(leaver, false, 225) < 0 && !leaver.sick && leaver.dose == 7998 && leaver.hot_ticks == 0, "stepping out within 75 ticks of reaching 8000 drains below it one tick before the countdown ends");
    var lingerer = play::enroll(0);
    stand(lingerer, true, 1409);
    check(stand(lingerer, false, 225) == 224 && lingerer.sick, "one tick later is too late: sick on the walk out");

    var geared = play::enroll(0);
    geared.gear = 3;
    check(stand(geared, true, 4000) == 2966, "tier 3 gear: 2667 ticks to 8001 then 299 more");

    var edge = play::enroll(0);
    edge.dose = 9990;
    stand(edge, true, 100);
    stand(edge, false, 199);
    check(edge.hot_ticks == 299 && !edge.sick && edge.dose == 9602, "draining above 8000 keeps counting");
    check(stand(edge, false, 1) == 1, "sick outside the radius while the dose stays at or above 8000");
}

fn test_recovery() {
    var camper = play::enroll(0);
    stand(camper, true, 1633);
    check(camper.sick && camper.dose == 9798, "camper is sick after 1633 ticks inside");
    var turns = 0;
    for tick in 5000 {
        if play::expose(camper, true) { turns += 1; }
    }
    check(camper.sick && turns == 0 && camper.dose == 10000, "sickness never passes inside the radius");

    var recovered_at = -1;
    for tick in 1250 {
        if play::expose(camper, false) && recovered_at < 0 { recovered_at = tick + 1; }
    }
    check(recovered_at < 0 && camper.sick && camper.dose == 2500, "still sick after 1250 ticks outside, at exactly 2500");
    check(play::flags(camper) & play::FLAG_SICK != 0 && (play::flags(camper) >> 5) & 3 == 1, "a sick player always glows");
    check(play::expose(camper, false) && !camper.sick && camper.dose == 2494, "sickness passes on the first tick below 2500, the 1251st outside from a full dose");
    check(play::flags(camper) == 0 && camper.hot_ticks == 0 && play::sick_countdown(camper) == 0, "a recovered player shows neither sickness nor glow");
    check(!play::expose(camper, false) && !camper.sick, "recovery is reported once");
    check(play::cure(camper) == play::NOTICE_NOT_SICK, "nothing to cure after recovering");

    stand(camper, false, 1);
    check(camper.dose == 2490, "once recovered the dose drains 2 per tick again");
    camper.dose = 2494;
    check(stand(camper, true, 2000) == 1217, "falls sick again: 918 ticks back to 8002 then 299 more");

    var visitor = play::enroll(0);
    stand(visitor, true, 1633);
    stand(visitor, false, 1000);
    check(visitor.sick && visitor.dose == 3798, "1000 ticks outside are not enough");
    turns = 0;
    for tick in 300 {
        if play::expose(visitor, true) { turns += 1; }
    }
    check(visitor.sick && turns == 0 && visitor.dose == 5598, "coming back early keeps the sickness and reports nothing");

    var patient = play::enroll(0);
    stand(patient, true, 1633);
    patient.wallet = 60;
    let before, halved, first_kept = play::collect(patient, 3, 0, true, 0);
    check(halved == 50, "sick pay is halved");
    stand(patient, false, 1216);
    let waiting, still_halved, second_kept = play::collect(patient, 3, 0, true, 0);
    check(patient.sick && still_halved == 50, "pay stays halved until the sickness passes");
    stand(patient, false, 1);
    let after, full, third_kept = play::collect(patient, 3, 0, true, 0);
    check(!patient.sick && full == 100 && patient.wallet == 260, "pay is whole again after recovering without treatment, and the wallet was never charged");

    var buyer = play::enroll(0);
    stand(buyer, true, 1633);
    buyer.wallet = 150;
    check(play::cure(buyer) == play::NOTICE_NONE && !buyer.sick && buyer.dose == 2000 && buyer.wallet == 0, "treatment still works at once");
    check(play::flags(buyer) == 0, "a treated player shows neither sickness nor glow");
    check(!play::expose(buyer, false) && !buyer.sick && buyer.dose == 1998, "a treated player is not reported as recovering and drains at the healthy rate");

    var darter = play::enroll(0);
    var darter_sick = false;
    var darter_peak: u16 = 0;
    for visit in 40 {
        if stand(darter, true, 300) >= 0 { darter_sick = true; }
        darter_peak = max(darter_peak, darter.dose);
        if stand(darter, false, 900) >= 0 { darter_sick = true; }
    }
    check(!darter_sick && darter_peak == 1800 && darter.dose == 0, "15 s of every round inside, 40 rounds: never sick, peak dose 1800");

    var regular = play::enroll(0);
    let regular_visit, regular_tick = follow(regular, 640, 560, 12);
    check(regular_visit == 2 && regular_tick == 726 && regular.sick, "32 s in and 28 s out every round: sick in the third round, on the walk to the fourth");
    stand(regular, false, 474);
    var regular_recoveries = 0;
    for visit in 12 {
        if stand(regular, true, 640) >= 0 { regular_recoveries += 1; }
        if stand(regular, false, 560) >= 0 { regular_recoveries += 1; }
    }
    check(regular.sick && regular_recoveries == 0 && regular.dose == 6640, "following on while sick never recovers: the dose swings between 6640 and 10000");
    check(stand(regular, false, 600) < 0 && regular.sick && regular.dose == 3040, "arriving 30 s late is not quite break enough");
    check(stand(regular, false, 600) == 91 && !regular.sick, "arriving 35 s late is: recovered 691 ticks into the break");

    var punctual = play::enroll(0);
    let ordinary_visit, ordinary_tick = follow(punctual, 600, 600, 60);
    check(ordinary_visit == 3 && ordinary_tick == 433, "30 s in and 30 s out every round: sick in the fourth round");
    var tardy = play::enroll(0);
    let late_visit, late_tick = follow(tardy, 560, 640, 60);
    check(late_visit == 3 && late_tick == 593, "28 s in and 32 s out every round: sick after the fourth round");
    var cautious = play::enroll(0);
    let careful_visit, careful_tick = follow(cautious, 450, 750, 60);
    check(careful_visit == 5 && careful_tick == 633, "leaving 9 s early every round: sick after the sixth round, twice as long as never leaving");
    var brief = play::enroll(0);
    let brief_visit, brief_tick = follow(brief, 400, 800, 60);
    check(brief_visit == 8, "20 s in and 40 s out: sick after the ninth round");

    let ladder_tight: i64[4] = [2, 3, 5, 9];
    let ladder_ordinary: i64[4] = [3, 4, 5, 11];
    let ladder_careful: i64[4] = [5, 9, 22, -1];
    for tier: u8 in 0..4 {
        var tight = play::enroll(0);
        var ordinary = play::enroll(0);
        var careful = play::enroll(0);
        tight.gear = tier;
        ordinary.gear = tier;
        careful.gear = tier;
        let tight_visit, tight_tick = follow(tight, 640, 560, 60);
        let wide_visit, wide_tick = follow(ordinary, 600, 600, 60);
        let early_visit, early_tick = follow(careful, 450, 750, 60);
        check(tight_visit == ladder_tight[tier] && wide_visit == ladder_ordinary[tier] && early_visit == ladder_careful[tier],
              str("gear tier ", tier, " follower first falls sick in visits ", tight_visit, " / ", wide_visit, " / ", early_visit, " (32, 30 and 22.5 s inside per round, counted from 0)"));
    }

    var treated = play::enroll(0);
    treated.wallet = 600;
    var cured_in: i64[..8] = [];
    for visit in 12 {
        for tick in 1200 {
            if play::expose(treated, tick < 640) && play::cure(treated) == play::NOTICE_NONE { cured_in.push(visit); }
        }
    }
    check(cured_in.len == 4 && cured_in[0] == 2 && cured_in[1] == 5 && cured_in[2] == 8 && cured_in[3] == 11 && treated.wallet == 0,
          "a follower who pays for treatment at once is sick again three rounds later, every time");

    var geared = play::enroll(0);
    geared.gear = 3;
    stand(geared, true, 3366);
    check(geared.sick && geared.dose == 10000, "tier 3 gear falls sick too in the end");
    check(stand(geared, false, 1251) == 1251 && !geared.sick, "gear does not change the recovery");
}

fn spread(members: u32[8]) -> u32 {
    var low = members[0];
    var high = members[0];
    for count in members {
        low = min(low, count);
        high = max(high, count);
    }
    return high - low;
}

fn test_brigades() {
    let empty: u32[8] = [0; 8];
    check(play::smallest_brigade(empty, 0) == 0 && play::smallest_brigade(empty, 3) == 3 && play::smallest_brigade(empty, 7) == 7, "empty brigades: the worker's first brigade");
    check(play::smallest_brigade(empty, 11) == 3, "first brigade wraps into 0..7");
    let one_low: u32[8] = [5, 5, 4, 5, 5, 5, 5, 5];
    check(play::smallest_brigade(one_low, 0) == 2 && play::smallest_brigade(one_low, 3) == 2 && play::smallest_brigade(one_low, 2) == 2, "the single smallest brigade from any start");
    let two_low: u32[8] = [5, 4, 5, 5, 5, 5, 4, 5];
    check(play::smallest_brigade(two_low, 0) == 1 && play::smallest_brigade(two_low, 2) == 6 && play::smallest_brigade(two_low, 6) == 6 && play::smallest_brigade(two_low, 7) == 1,
          "ties go to the first one at or after the worker's first brigade, wrapping");

    var members: u32[8] = [0; 8];
    var order: u8[..8] = [];
    for join in 8 {
        let brigade = play::smallest_brigade(members, 3);
        members[brigade] += 1;
        order.push('0' + brigade);
    }
    check(order == "34567012", "eight joins fill eight brigades in order from the first");
    for join in 792 { members[play::smallest_brigade(members, 3)] += 1; }
    var level = true;
    for count in members {
        if count != 100 { level = false; }
    }
    check(level, "800 joins give 100 members each");

    members[5] -= 40;
    members[1] -= 7;
    var into_five = 0;
    for join in 33 {
        let brigade = play::smallest_brigade(members, 3);
        if brigade == 5 { into_five += 1; }
        members[brigade] += 1;
    }
    check(into_five == 33 && members[5] == 93 && members[1] == 93, "after 40 leave one brigade and 7 another, the next 33 joins all go to the smallest");
    for join in 14 { members[play::smallest_brigade(members, 3)] += 1; }
    level = true;
    for count in members {
        if count != 100 { level = false; }
    }
    check(level, "14 more joins level every brigade again");

    var dealt: u32[8] = [100; 8];
    var dealt_next = 0;
    var worst: u32 = 0;
    var dealt_worst: u32 = 0;
    var generator = rules::SplitMix { 2026 };
    for step in 20000 {
        let leaver = mul_hi(rules::next_u64(generator), 8);
        if members[leaver] > 0 { members[leaver] -= 1; }
        members[play::smallest_brigade(members, 3)] += 1;
        if dealt[leaver] > 0 { dealt[leaver] -= 1; }
        dealt[dealt_next % 8] += 1;
        dealt_next += 1;
        worst = max(worst, spread(members));
        dealt_worst = max(dealt_worst, spread(dealt));
    }
    check(worst == 0 && dealt_worst >= 20, str("20000 leave-then-join steps keep the sizes level, where dealing in turn spread them by ", dealt_worst));

    var always_smallest = true;
    var final_spread: u32 = 0;
    for step in 20000 {
        let draw = rules::next_u64(generator);
        let pick = mul_hi(draw, 8);
        if draw & 1 == 0 {
            if members[pick] > 0 { members[pick] -= 1; }
        } else {
            let brigade = play::smallest_brigade(members, 3);
            for count in members {
                if count < members[brigade] { always_smallest = false; }
            }
            members[brigade] += 1;
        }
    }
    for join in 800 { members[play::smallest_brigade(members, 3)] += 1; }
    final_spread = spread(members);
    check(always_smallest && final_spread <= 1, "random leaves and joins: every join goes to a smallest brigade, and joins alone level the sizes again");
}

fn test_purchases() {
    var s = play::enroll(0);
    check(play::buy_gear(s, 1) == play::NOTICE_NOT_ENOUGH_STAMPS && s.gear == 0, "tier 1 with an empty wallet");
    s.wallet = 999;
    check(play::buy_gear(s, 1) == play::NOTICE_NOT_ENOUGH_STAMPS && s.wallet == 999, "tier 1 with 999 stamps");
    s.wallet = 1000;
    check(play::buy_gear(s, 2) == play::NOTICE_GEAR_NOT_AVAILABLE, "tier 2 before tier 1");
    check(play::buy_gear(s, 0) == play::NOTICE_GEAR_NOT_AVAILABLE, "tier 0 is not for sale");
    check(play::buy_gear(s, 4) == play::NOTICE_GEAR_NOT_AVAILABLE && play::buy_gear(s, 255) == play::NOTICE_GEAR_NOT_AVAILABLE, "unknown tiers");
    check(play::buy_gear(s, 1) == play::NOTICE_NONE && s.gear == 1 && s.wallet == 0, "tier 1 costs 1000");
    s.wallet = 3999;
    check(play::buy_gear(s, 1) == play::NOTICE_GEAR_NOT_AVAILABLE && s.wallet == 3999, "tier 1 twice");
    check(play::buy_gear(s, 3) == play::NOTICE_GEAR_NOT_AVAILABLE, "tier 3 before tier 2");
    check(play::buy_gear(s, 2) == play::NOTICE_NOT_ENOUGH_STAMPS && s.gear == 1 && s.wallet == 3999, "tier 2 with 3999 stamps");
    s.wallet = 20000;
    check(play::buy_gear(s, 2) == play::NOTICE_NONE && s.gear == 2 && s.wallet == 16000, "tier 2 costs 4000");
    s.wallet = 14999;
    check(play::buy_gear(s, 3) == play::NOTICE_NOT_ENOUGH_STAMPS && s.gear == 2 && s.wallet == 14999, "tier 3 with 14999 stamps");
    s.wallet = 16000;
    check(play::buy_gear(s, 3) == play::NOTICE_NONE && s.gear == 3 && s.wallet == 1000, "tier 3 costs 15000");
    check(rules::OUTCOME_REWARDS[5] < play::GEAR_PRICES[1] + play::GEAR_PRICES[2] + play::GEAR_PRICES[3], "the largest single find does not pay for the whole ladder");
    check(play::buy_gear(s, 3) == play::NOTICE_GEAR_NOT_AVAILABLE && play::buy_gear(s, 4) == play::NOTICE_GEAR_NOT_AVAILABLE, "nothing past tier 3");

    var p = play::enroll(0);
    p.wallet = 500;
    check(play::cure(p) == play::NOTICE_NOT_SICK && p.wallet == 500, "cure while healthy");
    p.sick = true;
    p.dose = 9000;
    p.wallet = 149;
    check(play::cure(p) == play::NOTICE_NOT_ENOUGH_STAMPS && p.sick && p.dose == 9000 && p.wallet == 149, "cure with 149 stamps");
    p.wallet = 150;
    check(play::cure(p) == play::NOTICE_NONE && !p.sick && p.dose == 2000 && p.wallet == 0 && p.hot_ticks == 0, "cure costs 150 and sets the dose to 2000");
    check(play::cure(p) == play::NOTICE_NOT_SICK, "cure twice");
}

fn test_wallet() {
    check(play::wallet_gain(1, false) == 1 && play::wallet_gain(10000, false) == 10000, "healthy gain is the reward");
    check(play::wallet_gain(1, true) == 1 && play::wallet_gain(5, true) == 3 && play::wallet_gain(25, true) == 13 &&
          play::wallet_gain(100, true) == 50 && play::wallet_gain(1000, true) == 500 && play::wallet_gain(10000, true) == 5000, "sick gain is (reward + 1) / 2");
    var s = play::enroll(5);
    let specimen, gained, kept = play::collect(s, 2, 0, true, 0);
    check(specimen == 0 && gained == 25 && s.wallet == 25 && s.round_score == 25 && s.book == 1 << 14, "healthy tier 2 sample");
    s.sick = true;
    let second, halved, also_kept = play::collect(s, 1, 0, true, 0xFFFFFFFFFFFFFFFF);
    check(second == 5 && halved == 3 && s.wallet == 28 && s.round_score == 30, "sick sample halves the wallet gain, not the round score");
    check(s.book == (1 << 14) | (1 << 13), "book keeps both specimens");
    play::collect(s, 2, 0, true, 0);
    check(s.book == (1 << 14) | (1 << 13) && s.wallet == 41, "a repeated specimen sets no new bit");
}

fn test_distance() {
    check(play::TOP_TIER == 3 && play::DEGRADED_TIER == 2 && play::FRESH_RANGE == 200 && play::STALE_RANGE == 1400 &&
          play::PAYOUT_FLOOR == 40 && play::KEEP_OUTSIDE == 70 && play::KEEP_FLOOR == 20 && play::ZONE_TIER == 5 && play::SAMPLE_DEGRADED == 0x80, "distance rule constants");
    check(play::FRESH_RANGE == play::MUTANT_RADIUS as! i64, "samples are fresh exactly inside the mutant radius");
    check(play::range_to(0.0, 0.0, 300.0, 400.0) == 500 && play::range_to(9500.0, 500.0, 9500.0, 500.0) == 0 &&
          play::range_to(100.0, 100.0, 100.0, 299.9) == 199 && play::range_to(100.0, 100.0, 100.0, 300.0) == 200, "range is the distance in whole units, rounded down");
    check(play::payout_percent(0) == 100 && play::payout_percent(200) == 100 && play::payout_percent(219) == 100 && play::payout_percent(220) == 99 &&
          play::payout_percent(800) == 70 && play::payout_percent(1399) == 41 && play::payout_percent(1400) == 40 && play::payout_percent(14000) == 40,
          "payout is 100 percent inside the radius and loses a point every 20 units down to 40 at 1400");
    check(play::keep_percent(0, true) == 100 && play::keep_percent(199, true) == 100 && play::keep_percent(200, true) == 100, "keep chance is 100 percent inside the radius");
    check(play::keep_percent(200, false) == 70 && play::keep_percent(223, false) == 70 && play::keep_percent(224, false) == 69 && play::keep_percent(230, false) == 69 &&
          play::keep_percent(800, false) == 45 && play::keep_percent(1399, false) == 21 && play::keep_percent(1400, false) == 20 && play::keep_percent(14000, false) == 20,
          "outside the radius the keep chance starts at 70 percent and loses a point every 24 units down to 20 at 1400");
    check(play::KEEP_OUTSIDE - (play::STALE_RANGE - play::FRESH_RANGE) / play::KEEP_STEP == play::KEEP_FLOOR && (play::STALE_RANGE - play::FRESH_RANGE) % play::KEEP_STEP == 0,
          "the slope outside runs from 70 at the ring to exactly 20 at 1400");
    check(play::payout_percent(1400) == play::PAYOUT_FLOOR && play::keep_percent(1400, false) == play::KEEP_FLOOR, "both floors are reached at the same range");
    var falling = true;
    for range in 1..3000 {
        if play::payout_percent(range) > play::payout_percent(range - 1) || play::keep_percent(range, false) > play::keep_percent(range - 1, false) ||
           play::keep_percent(range, false) > play::keep_percent(range, true) { falling = false; }
    }
    check(falling, "neither percentage ever rises with range, and outside is never better than inside");
    let ring_at = play::in_radius(100.0, 100.0, 300.0, 100.0, play::MUTANT_RADIUS);
    let ring_in = play::in_radius(100.0, 100.0, 299.9, 100.0, play::MUTANT_RADIUS);
    let ring_step = play::in_radius(100.0, 100.0, 300.00003, 100.0, play::MUTANT_RADIUS);
    let ring_out = play::in_radius(100.0, 100.0, 300.5, 100.0, play::MUTANT_RADIUS);
    check(ring_at && play::keep_percent(play::range_to(100.0, 100.0, 300.0, 100.0), ring_at) == 100 && play::payout_percent(play::range_to(100.0, 100.0, 300.0, 100.0)) == 100,
          "exactly on the ring is inside: the dose rises and every top find is kept");
    check(ring_in && play::range_to(100.0, 100.0, 299.9, 100.0) == 199 && play::keep_percent(199, ring_in) == 100, "just inside the ring every top find is kept");
    check(!ring_step && play::range_to(100.0, 100.0, 300.00003, 100.0) == 200 && play::keep_percent(200, ring_step) == 70 && play::payout_percent(200) == 100,
          "one float step outside the ring the dose stops and the keep chance is 70 percent at full pay");
    check(!ring_out && play::range_to(100.0, 100.0, 300.5, 100.0) == 200 && play::keep_percent(200, ring_out) == 70, "half a unit outside the ring the keep chance is 70 percent");
    var same_test = true;
    var walker = rules::SplitMix { 4242 };
    var inside_count = 0;
    for draw in 50000 {
        let x = 1100.0 + (mul_hi(rules::next_u64(walker), 5000) as f32) * 0.02;
        let y = 1100.0 + (mul_hi(rules::next_u64(walker), 5000) as f32) * 0.02;
        let inside = play::in_radius(x, y, 1000.0, 1000.0, play::MUTANT_RADIUS);
        let range = play::range_to(x, y, 1000.0, 1000.0);
        var probe = play::enroll(0);
        play::expose(probe, inside);
        let dosed = probe.dose > 0;
        if inside { inside_count += 1; }
        if dosed != (play::keep_percent(range, inside) == 100) || dosed != play::keeps(5, range, inside, 0) || (inside && range > 200) || (!inside && range < 200) { same_test = false; }
    }
    check(same_test && inside_count > 10000 && inside_count < 40000,
          str("over 50000 positions around the ring, ", inside_count, " of them inside, a player takes dose exactly when top finds are safe and a tier 5 find can be kept"));
    check(play::field_value(1, 100) == 1 && play::field_value(5, 100) == 5 && play::field_value(25, 100) == 25 && play::field_value(100, 100) == 100 &&
          play::field_value(1000, 100) == 1000 && play::field_value(10000, 100) == 10000, "full value at 100 percent");
    check(play::field_value(1, 40) == 1 && play::field_value(5, 40) == 2 && play::field_value(25, 40) == 10 && play::field_value(100, 40) == 40 &&
          play::field_value(1000, 40) == 400 && play::field_value(10000, 40) == 4000, "values at the 40 percent floor");
    check(play::field_value(5, 70) == 4 && play::field_value(5, 69) == 3 && play::field_value(25, 70) == 18 && play::field_value(25, 61) == 15 &&
          play::field_value(1, 49) == 1 && play::field_value(1, 99) == 1, "value rounds half up and never below one stamp");
    check(play::luck_of(0) == 0 && play::luck_of(0xFFFFFFFFFFFFFFFF) == 99 && play::luck_of(0xFFFFFFFF00000000) == 0 && play::luck_of(0x80000000) == 50, "luck is 0..99 from the low half of the draw");
    var ordinary_kept = true;
    for tier: u16 in 0..3 {
        if !play::keeps(tier, 5000, false, 0xFFFFFFFFFFFFFFFF) { ordinary_kept = false; }
    }
    check(ordinary_kept, "tiers 0 to 2 are never degraded");
    var near_kept = true;
    var generator = rules::SplitMix { 2024 };
    for draw in 20000 {
        if !play::keeps(3 + (draw % 3) as! u16, draw % 201, true, rules::next_u64(generator)) { near_kept = false; }
    }
    check(near_kept, "inside the radius every top find is kept, over 20000 draws");
    let ranges: i64[5] = [230, 500, 800, 1100, 4000];
    let expected: i64[5] = [69, 58, 45, 33, 20];
    for at in 5 {
        var counter = rules::SplitMix { 77 + at as u64 };
        var kept = 0;
        var kept_lower = 0;
        var kept_highest = 0;
        for draw in 100000 {
            let value = rules::next_u64(counter);
            if play::keeps(4, ranges[at], false, value) { kept += 1; }
            if play::keeps(3, ranges[at], false, value) { kept_lower += 1; }
            if play::keeps(5, ranges[at], false, value) { kept_highest += 1; }
        }
        let wanted = expected[at] * 1000;
        check(play::keep_percent(ranges[at], false) == expected[at] as! u64 && kept > wanted - 800 && kept < wanted + 800 && kept_lower == kept && kept_highest == 0,
              str("outside at range ", ranges[at], " a tier 3 or 4 find is kept ", kept, " times in 100000, expected ", wanted, " within 800, and a tier 5 find ", kept_highest, " times"));
    }
    var tiers_apart = rules::SplitMix { 31 };
    var by_specimen: i64[4] = [0; 4];
    var kept_by_specimen: i64[4] = [0; 4];
    for draw in 80000 {
        let value = rules::next_u64(tiers_apart);
        let specimen = play::specimen_of(3, value);
        by_specimen[specimen & 3] += 1;
        if play::keeps(3, 800, false, value) { kept_by_specimen[specimen & 3] += 1; }
    }
    var independent = true;
    for specimen in 4 {
        let share = kept_by_specimen[specimen] * 1000 / by_specimen[specimen];
        if share < 430 || share > 470 { independent = false; }
    }
    check(independent, "the keep roll does not depend on which specimen was drawn");

    var near = play::enroll(0);
    let near_specimen, near_gained, near_keeps = play::collect(near, 5, 150, true, 0xFFFFFFFFFFFFFFFF);
    check(near_keeps && near_specimen == 1 && near_gained == 10000 && near.wallet == 10000 && near.round_score == 10000 && near.book == 1 << 27,
          "a tier 5 find inside the radius pays in full and enters the book whatever the draw");
    var far = play::enroll(0);
    let far_specimen, far_gained, far_keeps = play::collect(far, 5, 3000, false, 0xFFFFFFFFFFFFFFFF);
    check(!far_keeps && far_specimen == 1 && far_gained == 10 && far.wallet == 10 && far.round_score == 10 && far.book == 0,
          "a degraded tier 5 find far away pays 40 percent of a tier 2 sample and stays out of the book");
    let lucky_specimen, lucky_gained, lucky_keeps = play::collect(far, 4, 3000, false, 0);
    check(lucky_keeps && lucky_gained == 400 && far.wallet == 410 && far.round_score == 410 && far.book == 1 << 23,
          "a kept tier 4 find far away pays 40 percent of 1000 and enters the book");
    var rim = play::enroll(0);
    let rim_specimen, rim_gained, rim_keeps = play::collect(rim, 5, 200, true, 0xFFFFFFFFFFFFFFFF);
    check(rim_keeps && rim_gained == 10000 && rim.book == 1 << 27, "a tier 5 find exactly on the ring is kept whatever the draw");
    var beyond = play::enroll(0);
    let beyond_specimen, beyond_gained, beyond_keeps = play::collect(beyond, 5, 200, false, 0);
    check(!beyond_keeps && beyond_specimen == 0 && beyond_gained == 25 && beyond.wallet == 25 && beyond.round_score == 25 && beyond.book == 0,
          "a tier 5 find just outside the ring degrades even on the luckiest draw: a tier 2 sample at full pay, out of the book");
    let unlucky_specimen, unlucky_gained, unlucky_keeps = play::collect(beyond, 5, 3000, false, 0);
    check(!unlucky_keeps && unlucky_gained == 10 && beyond.book == 0, "and far away on the luckiest draw as well");
    let close_specimen, close_gained, close_keeps = play::collect(beyond, 4, 200, false, 0xB3333333);
    check(close_keeps && close_gained == 1000 && beyond.book == 1 << 23, "just outside the ring a tier 4 find is kept on luck 69 and pays in full");
    let lost_specimen, lost_gained, lost_keeps = play::collect(beyond, 4, 200, false, 0xB3333334);
    check(!lost_keeps && lost_gained == 25 && beyond.wallet == 1060, "and degraded on luck 70");
    let safe_specimen, safe_gained, safe_keeps = play::collect(beyond, 4, 200, true, 0xFFFFFFFFFFFFFFFF);
    check(safe_keeps && safe_gained == 1000, "the same range inside the ring keeps it on luck 99");
    var highest_lost = true;
    var highest_kept = true;
    var seeker = rules::SplitMix { 555 };
    for draw in 100000 {
        let value = rules::next_u64(seeker);
        if play::keeps(5, 200 + draw % 3000, false, value) { highest_lost = false; }
        if !play::keeps(5, draw % 201, true, value) { highest_kept = false; }
    }
    check(highest_lost && highest_kept, "over 100000 draws a tier 5 find is never kept outside the radius and always kept inside");
    var middle = play::enroll(0);
    let mid_specimen, mid_gained, mid_keeps = play::collect(middle, 3, 800, false, 0x73333333);
    check(mid_keeps && mid_gained == 70 && middle.book == 1 << 19, "at range 800 a tier 3 find is kept on luck 44 and pays 70");
    let edge_specimen, edge_gained, edge_keeps = play::collect(middle, 3, 800, false, 0x73333334);
    check(!edge_keeps && edge_gained == 18 && middle.wallet == 88 && middle.round_score == 88, "and degraded on luck 45, paying 70 percent of 25 rounded half up");
    let common_specimen, common_gained, common_keeps = play::collect(middle, 1, 800, false, 0xFFFFFFFFFFFFFFFF);
    check(common_keeps && common_gained == 4 && middle.book == (1 << 19) | (1 << 13), "an ordinary sample at range 800 pays 70 percent and always enters the book");

    var ill = play::enroll(0);
    ill.sick = true;
    let ill_specimen, ill_gained, ill_keeps = play::collect(ill, 4, 800, false, 0);
    check(ill_keeps && ill_gained == 350 && ill.wallet == 350 && ill.round_score == 700, "sickness halves the distance value: 1000 at 70 percent, halved, with the round score unhalved");
    let worse_specimen, worse_gained, worse_keeps = play::collect(ill, 4, 800, false, 0xFFFFFFFFFFFFFFFF);
    check(!worse_keeps && worse_gained == 9 && ill.wallet == 359 && ill.round_score == 718, "a degraded find while sick: 25 at 70 percent is 18, halved to 9");
    let low_specimen, low_gained, low_keeps = play::collect(ill, 1, 3000, false, 0);
    check(low_gained == 1 && ill.wallet == 360 && ill.round_score == 720, "5 at 40 percent is 2, halved to 1");
    let least_specimen, least_gained, least_keeps = play::collect(ill, 0, 3000, false, 0);
    check(least_gained == 1 && ill.wallet == 361, "no sample ever pays nothing");

    var near_total: u64 = 0;
    var far_total: u64 = 0;
    var far_kept = 0;
    var far_lost = 0;
    var rolls = rules::SplitMix { 1986 };
    var visitor = play::enroll(0);
    var absentee = play::enroll(0);
    for draw in 200000 {
        let roll = mul_hi(rules::next_u64(rolls), 1000);
        var tier: u16 = 0;
        var edge: u64 = 0;
        for weight in rules::OUTCOME_WEIGHTS {
            edge += weight;
            if roll < edge { break; }
            tier += 1;
        }
        let value = rules::next_u64(rolls);
        let a, here, here_kept = play::collect(visitor, tier, 100, true, value);
        let b, there, there_kept = play::collect(absentee, tier, 2500, false, value);
        near_total += here;
        far_total += there;
        if tier >= 3 {
            if there_kept { far_kept += 1; } else { far_lost += 1; }
        }
    }
    check(near_total > 5000000 && far_total * 5 < near_total && far_total * 9 > near_total,
          str("200000 samples pay ", near_total, " inside the radius and ", far_total, " far away, between a ninth and a fifth"));
    check(far_kept * 4 > far_lost * 9 / 10 && far_kept * 4 < far_lost * 11 / 10 && visitor.book == (1 << 28) - 1,
          str("far away ", far_kept, " top finds kept and ", far_lost, " degraded, just under one in five; the near book is full"));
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
    for draw in 4000 { play::collect(s, (draw % 6) as! u16, 0, true, rules::next_u64(all)); }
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
    let profile: u8[22] = [20, 0, 0xB0, 8, 7, 6, 5, 4, 3, 2, 1, 0x0D, 0x0C, 0x0B, 0x0A, 0xA4, 0x1F, 14, 1, 2, 6, 0];
    check(play::write_profile(out, 5, s, s.dose) == 27 && out[5..27] == profile && out[4] == 0xEE && out[27] == 0xEE, "PROFILE bytes");
    s.sick = true;
    play::write_profile(out, 0, s, 7990);
    check(out[17] == 0 && out[18] == 0 && out[21] == 1 && wire::get_u16(out, 15) == 7990, "PROFILE of a sick player has no countdown and carries the dose it is given");

    let sample: u8[25] = [23, 0, 0xB1, 0x78, 0x56, 0x34, 0x12, 4, 2, 0xE8, 3, 0, 0, 9, 8, 7, 6, 5, 4, 3, 2, 0, 0, 0, 2];
    check(play::write_sample(out, 0, 0x12345678, 4, 2, 1000, 0x0203040506070809, 1 << 25) == 25 && out[..25] == sample, "SAMPLE bytes");
    play::write_sample(out, 0, 0x12345678, 4 | play::SAMPLE_DEGRADED, 2, 18, 0x0203040506070809, 0);
    check(out[7] == 0x84 && out[8] == 2 && out[9] == 18 && out[1] == 0 && out[0] == 23, "a degraded SAMPLE keeps its layout and sets the top bit of the tier byte");

    let notice: u8[4] = [2, 0, 0xB5, 3];
    check(play::write_notice(out, 0, 3) == 4 && out[..4] == notice, "NOTICE bytes");

    let heard: u8[10] = [8, 0, 0xB2, 4, 3, 2, 1, 2, 'h', 'i'];
    check(play::write_heard(out, 0, 0x01020304, "hi") == 10 && out[..10] == heard, "CHAT bytes");

    let announce: u8[13] = [11, 0, 0xB3, 4, 3, 2, 1, 3, 'A', 'n', 'a', 5, 1];
    check(play::write_announce(out, 0, 0x01020304, "Ana", 5, 1) == 13 && out[..13] == announce, "ANNOUNCE bytes");

    var board = play::tally_start(7);
    for brigade: u64 in 0..play::BRIGADE_COUNT {
        board.totals[brigade] = 30 * brigade;
        board.members[brigade] = 3;
    }
    board.totals[2] = 0x2FFFFFFFF;
    board.members[2] = 2;
    play::tally_best(board, 0x00050006, 1234, "Olga");
    let end = play::write_round(out, 0, board, 77);
    check(end == 57 && wire::get_u16(out, 0) == 55 && out[2] == 0xB4 && wire::get_u32(out, 3) == 7, "ROUND header and period");
    check(wire::get_u32(out, 7) == 0 && wire::get_u32(out, 11) == 10 && wire::get_u32(out, 15) == 0xFFFFFFFF && wire::get_u32(out, 35) == 70, "ROUND carries each brigade's average per member, saturated at u32");
    check(out[39] == 2 && wire::get_u32(out, play::ROUND_YOURS_AT) == 77, "ROUND winner and own score");
    check(wire::get_u32(out, 44) == 0x00050006 && wire::get_u32(out, 48) == 1234 && out[52] == 4 && out[53..57] == "Olga", "ROUND best contributor");
    let nobody = play::tally_start(3);
    check(play::write_round(out, 0, nobody, 0) == 53 && wire::get_u32(out, 44) == 0 && out[52] == 0 && out[39] == 0, "ROUND with no scores has id 0, no name and winner 0");
}

fn test_rounds() {
    var none = play::tally_start(0);
    check(play::winner(none) == 0 && play::average(none, 0) == 0, "nobody anywhere: brigade 0, average 0");
    none.totals[4] = 500;
    check(play::average(none, 4) == 0 && play::winner(none) == 0, "a total without members averages 0");
    var clear = play::tally_start(0);
    clear.totals = [1, 2, 3, 99, 5, 6, 7, 8];
    clear.members = [1; 8];
    check(play::winner(clear) == 3, "equal sizes: highest total wins");
    var tie = play::tally_start(0);
    tie.totals = [4, 9, 2, 9, 9, 1, 0, 3];
    tie.members = [1; 8];
    check(play::winner(tie) == 1, "lowest index wins a tie");
    var last = play::tally_start(0);
    last.totals[7] = 1;
    last.members[7] = 1;
    check(play::winner(last) == 7, "last brigade can win");
    var crowd = play::tally_start(0);
    crowd.totals = [9000, 4000, 0, 0, 0, 0, 0, 0];
    crowd.members = [30, 10, 5, 0, 0, 0, 0, 0];
    check(play::average(crowd, 0) == 300 && play::average(crowd, 1) == 400 && play::winner(crowd) == 1, "a small brigade with the better average beats a big one with the bigger total");
    crowd.totals[2] = 1999;
    check(play::average(crowd, 2) == 399 && play::winner(crowd) == 1, "averages round down");
    crowd.totals[2] = 2000;
    check(play::average(crowd, 2) == 400 && play::winner(crowd) == 1, "equal averages: lowest index");
    var huge = play::tally_start(0);
    huge.totals[6] = 0x500000000;
    huge.members[6] = 4;
    check(play::average(huge, 6) == 0xFFFFFFFF, "an average saturates at u32");
    var sheet = play::tally_start(0);
    play::tally_member(sheet, 3, 120);
    play::tally_member(sheet, 3, 0);
    play::tally_member(sheet, 11, 7);
    check(sheet.totals[3] == 127 && sheet.members[3] == 3 && play::average(sheet, 3) == 42, "members are counted whether or not they scored");

    check(play::leads(5, 9, 0, 0) && !play::leads(0, 9, 0, 0), "a score beats nobody, zero does not");
    check(play::leads(6, 9, 5, 1) && !play::leads(4, 1, 5, 9), "higher score leads whatever the id");
    check(play::leads(5, 1, 5, 9) && !play::leads(5, 9, 5, 1) && !play::leads(5, 9, 5, 9), "equal scores: lower id leads");

    var first = play::tally_start(4);
    first.totals[0] = 10;
    first.totals[3] = 7;
    first.members = [2, 1, 0, 1, 0, 0, 0, 0];
    play::tally_best(first, 300, 10, "Anna");
    var second = play::tally_start(4);
    second.totals[3] = 5;
    second.totals[7] = 11;
    second.members = [0, 1, 0, 1, 0, 0, 0, 2];
    play::tally_best(second, 200, 10, "Boris");
    play::tally_best(second, 250, 3, "Vera");

    var forward = play::tally_start(4);
    play::tally_merge(forward, first.totals, first.members, first.best_id, first.best_score, first.best_name);
    play::tally_merge(forward, second.totals, second.members, second.best_id, second.best_score, second.best_name);
    var backward = play::tally_start(4);
    play::tally_merge(backward, second.totals, second.members, second.best_id, second.best_score, second.best_name);
    play::tally_merge(backward, first.totals, first.members, first.best_id, first.best_score, first.best_name);
    check(forward.totals[0] == 10 && forward.totals[3] == 12 && forward.totals[7] == 11 && forward.totals[1] == 0, "merged totals add up per brigade");
    check(forward.members[0] == 2 && forward.members[1] == 2 && forward.members[3] == 2 && forward.members[7] == 2 && forward.members[2] == 0, "merged members add up per brigade");
    check(play::average(forward, 0) == 5 && play::average(forward, 3) == 6 && play::average(forward, 7) == 5 && play::winner(forward) == 3, "winner of the merged board by average");
    check(forward.best_id == 200 && forward.best_score == 10 && forward.best_name == "Boris", "best contributor: equal scores go to the lower id");
    check(backward.totals == forward.totals && backward.members == forward.members && backward.best_id == forward.best_id && backward.best_name == forward.best_name, "merge order does not matter");
}

fn test_bus() {
    var bus: u8[512] = [0xEE; 512];
    var share = play::tally_start(12);
    for brigade: u64 in 0..play::BRIGADE_COUNT {
        share.totals[brigade] = 0x100000000 + brigade;
        share.members[brigade] = (0x01000000 + 7 * brigade) as! u32;
    }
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
                    if round.totals[brigade] != 0x100000000 + brigade || round.members[brigade] != 0x01000000 + 7 * brigade { totals_match = false; }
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
    first.members[1] = 3;
    play::tally_best(first, 70, 30, "Lev");
    var second = play::tally_start(2);
    second.totals[1] = 2;
    second.members[1] = 3;
    second.totals[6] = 42;
    second.members[6] = 6;
    play::tally_best(second, 50, 30, "Nina");
    var end = play::write_bus_round(workers, 0, first);
    end = play::write_bus_chat(workers, end, 1, 0.0, 0.0, "x");
    end = play::write_bus_round(workers, end, second);
    var board = play::tally_start(2);
    play::each_bus_record(workers[..end]) { record =>
        match record {
            Round share => play::tally_merge(board, share.totals, share.members, share.best_id, share.best_score, share.best_name),
            _ => {},
        }
    };
    check(board.totals[1] == 42 && board.totals[6] == 42 && board.members[1] == 6 && board.members[6] == 6 && play::winner(board) == 1, "two workers' shares sum to one board, tie to the lower brigade");
    check(board.best_id == 50 && board.best_name == "Nina", "best contributor across workers");
}

fn main() {
    test_constants();
    test_dose();
    test_sickness();
    test_recovery();
    test_brigades();
    test_purchases();
    test_wallet();
    test_distance();
    test_specimens();
    test_flags();
    test_chat_rules();
    test_frames();
    test_rounds();
    test_bus();
    print(checks - failures, " of ", checks, " checks passed");
    if failures > 0 { exit(1); }
}
