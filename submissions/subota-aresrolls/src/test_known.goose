import std;
import known;

let VIEWERS = 48;
let SLOTS = 600;
let SLOT_STRIDE = 109;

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

fn id_of(generation: u32, slot: i64) -> u32 { (generation << 16) | slot as u32 }

fn forgets(book: known::Book&, viewer: i64, id: u32) -> bool {
    let last = book.ids[id & known::SLOT_MASK];
    let logged = if last != id && last != known::NO_ID { 1 } else { 0 };
    return book.reuses + logged - book.cursors[viewer] > known::LOG_SIZE;
}

fn enter(book: known::Book&, viewer: i64, id: u32) -> bool { known::learn(book, viewer, id) }

fn test_first_and_repeat() {
    var book = known::Book { .. };
    known::prepare(book);
    known::open(book, 0);
    let ada = id_of(1, 40000);
    let bob = id_of(1, 40001);
    check(enter(book, 0, ada), "the first entry of a player is announced");
    check(!enter(book, 0, ada), "a second entry of the same id is not announced");
    check(enter(book, 0, bob), "a neighbouring slot is announced on its own first entry");
    check(!enter(book, 0, ada) && !enter(book, 0, bob), "both stay known afterwards");
    check(enter(book, 0, id_of(1, 0)) && enter(book, 0, id_of(1, 65535)), "the first and last slot are announced");
    check(!enter(book, 0, id_of(1, 0)) && !enter(book, 0, id_of(1, 65535)), "the first and last slot are remembered");
    check(enter(book, 0, id_of(1, 63)) && enter(book, 0, id_of(1, 64)) && !enter(book, 0, id_of(1, 63)),
          "slots on either side of a word boundary do not disturb each other");
}

fn test_viewers_are_separate() {
    var book = known::Book { .. };
    known::prepare(book);
    known::open(book, 0);
    known::open(book, 5);
    let ada = id_of(3, 1234);
    check(enter(book, 0, ada), "the first viewer is told");
    check(enter(book, 5, ada), "another viewer is told separately");
    check(!enter(book, 0, ada) && !enter(book, 5, ada), "neither is told twice");
    check(book.cursors.len == 6 && book.bits.len == 6 * known::WORDS, "storage grows to the highest viewer opened");
}

fn test_slot_reuse() {
    var book = known::Book { .. };
    known::prepare(book);
    known::open(book, 0);
    known::open(book, 1);
    known::open(book, 2);
    let old = id_of(7, 900);
    let new = id_of(8, 900);
    let other = id_of(2, 901);
    check(enter(book, 0, old) && enter(book, 1, old), "two viewers learn the first occupant of a slot");
    check(enter(book, 0, other) && enter(book, 1, other), "and a player in the next slot");
    check(enter(book, 2, new), "a viewer who never saw the slot is told about the new occupant");
    check(enter(book, 0, new), "a viewer who knew the old occupant is told about the new one");
    check(!enter(book, 0, new), "and is told once");
    check(!enter(book, 0, other), "the reuse of one slot leaves the next slot known");
    check(!enter(book, 1, other), "a viewer that lags behind still knows the untouched slot");
    check(enter(book, 1, new), "a viewer that lags behind is told about the new occupant when it enters");
    check(!enter(book, 1, new) && !enter(book, 2, new), "nobody is told twice after the reuse");
    check(book.reuses == 1, "only a change of occupant is logged, not the first occupant of a slot");
}

fn test_viewer_reuse() {
    var book = known::Book { .. };
    known::prepare(book);
    known::open(book, 3);
    let ada = id_of(1, 77);
    let bob = id_of(1, 30077);
    check(enter(book, 3, ada) && enter(book, 3, bob), "a session learns two players");
    known::open(book, 3);
    check(enter(book, 3, ada) && enter(book, 3, bob), "a new session in the same viewer slot starts knowing nobody");
    check(!enter(book, 3, ada), "and then remembers");
    check(book.bits.len == 4 * known::WORDS, "reopening a viewer slot allocates nothing");
}

fn test_crowds() {
    var book = known::Book { .. };
    known::prepare(book);
    known::open(book, 0);
    known::open(book, 1);
    let crowd: u32[6] = [id_of(1, 10), id_of(1, 11), id_of(1, 70), id_of(4, 30000), id_of(2, 65535), id_of(9, 0)];
    var told = 0;
    for id in crowd { if enter(book, 0, id) { told += 1; } }
    check(told == 6, "a viewer meeting six strangers is told six names");
    told = 0;
    for id in crowd { if enter(book, 0, id) { told += 1; } }
    check(told == 0, "the same crowd coming back is not announced");
    let mixed: u32[4] = [id_of(1, 11), id_of(5, 30000), id_of(1, 12), id_of(9, 0)];
    check(!enter(book, 0, mixed[0]) && enter(book, 0, mixed[1]) && enter(book, 0, mixed[2]) && !enter(book, 0, mixed[3]),
          "in a crowd with one reused slot and one new slot only those two are announced");
    told = 0;
    for id in crowd { if enter(book, 1, id) { told += 1; } }
    check(told == 6, "the other viewer is told all six, the old occupant of the reused slot included");
    check(enter(book, 0, id_of(4, 30000)), "an old id that shows up again in a reused slot is announced rather than assumed");
    check(enter(book, 0, id_of(5, 30000)) && !enter(book, 0, id_of(5, 30000)), "two ids taking turns in one slot are announced at every change");
}

fn test_log_edge() {
    var book = known::Book { .. };
    known::prepare(book);
    known::open(book, 0);
    known::open(book, 1);
    let kept = id_of(1, 50000);
    check(enter(book, 0, kept), "the lagging viewer learns a player in a quiet slot");
    check(enter(book, 0, id_of(1, 0)), "and the occupant of a slot about to be reused");
    for slot in 1..known::LOG_SIZE + 1 { enter(book, 1, id_of(1, slot)); }
    check(book.reuses == 0, "first occupants of slots are not logged");
    let start = book.reuses;
    for slot in known::LOG_SIZE { enter(book, 1, id_of(2, slot)); }
    check(book.reuses - start == known::LOG_SIZE, "a full log of reuses seen by another viewer");
    check(enter(book, 0, id_of(2, 0)), "a viewer exactly one log behind is told about the reused slot");
    check(!enter(book, 0, kept), "a viewer exactly one log behind keeps what the log did not touch");
    for slot in known::LOG_SIZE + 1 { enter(book, 1, id_of(3, slot)); }
    check(enter(book, 0, id_of(3, 5)), "a viewer more than one log behind is told about a reused slot");
    check(enter(book, 0, kept), "a viewer more than one log behind forgets and is told again");
    check(!enter(book, 0, kept) && !enter(book, 0, id_of(3, 5)), "and remembers from then on");
    check(book.cursors[0] == book.reuses && book.cursors[1] == book.reuses, "both viewers end caught up");
}

fn churn(label: const u8[:], seed: u64, rounds: i64, rebirths: i64, settled: i64, glance: i64, storm: bool) {
    var book = known::Book { .. };
    known::prepare(book);
    var r = rng { seed };
    var current: u32[>..] = [];
    var told: u32[>..] = [];
    current.resize(SLOTS, 0);
    told.resize(VIEWERS * SLOTS, known::NO_ID);
    for which in SLOTS { current[which] = id_of(1, which * SLOT_STRIDE); }
    for viewer in VIEWERS { known::open(book, viewer); }
    var sends = 0;
    var repeats = 0;
    var silences = 0;
    var missed = 0;
    var forgotten = 0;
    for round in rounds {
        for n in rebirths {
            let which = settled + r.rand_int(SLOTS - settled);
            current[which] = id_of((current[which] >> 16) % 65534 + 1, which * SLOT_STRIDE);
        }
        if r.rand_int(4) == 0 {
            let viewer = r.rand_int(VIEWERS);
            known::open(book, viewer);
            for which in SLOTS { told[viewer * SLOTS + which] = known::NO_ID; }
        }
        for n in 1 + r.rand_int(6) {
            let viewer = r.rand_int(VIEWERS);
            for m in r.rand_int(glance) {
                let which = r.rand_int(SLOTS);
                let id = current[which];
                if forgets(book, viewer, id) {
                    forgotten += 1;
                    for other in SLOTS { told[viewer * SLOTS + other] = known::NO_ID; }
                }
                let knew = told[viewer * SLOTS + which] == id;
                if enter(book, viewer, id) {
                    sends += 1;
                    if knew { repeats += 1; }
                } else {
                    silences += 1;
                    if !knew { missed += 1; }
                }
                told[viewer * SLOTS + which] = id;
            }
        }
    }
    print(label, ": ", sends, " announced, ", silences, " skipped, ", repeats, " repeated, ", book.reuses, " reuses logged, ", forgotten, " viewers forgot");
    check(missed == 0, str(label, ": no entry of an unknown id goes unannounced"));
    check(sends > 0 && silences > 0, str(label, ": both outcomes occur"));
    check(repeats == 0, str(label, ": no id is announced twice unless the viewer fell off the log"));
    if storm { check(forgotten * 10 > rounds, str(label, ": viewers fall off the log again and again")); }
}

fn main() {
    test_first_and_repeat();
    test_viewers_are_separate();
    test_slot_reuse();
    test_viewer_reuse();
    test_crowds();
    test_log_edge();
    churn("light reuse", 7, 20000, 1, 0, 40, false);
    churn("steady reuse", 19, 6000, 4, 0, 40, false);
    churn("join storm", 31, 1500, 400, 200, 600, true);
    print(checks - failures, " of ", checks, " checks passed");
    if failures > 0 { exit(1); }
}
