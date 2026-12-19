namespace known;
import std;

let SLOT_COUNT = 65536;
let SLOT_MASK = 0xFFFF;
let WORD_BITS = 64;
let WORDS = SLOT_COUNT / WORD_BITS;
let LOG_SIZE = 256;
let NO_ID = 0xFFFFFFFF;

root struct Book {
    reuses:  i64      = 0,
    ids:     u32[>..] = [],
    log:     u16[>..] = [],
    cursors: i64[>..] = [],
    bits:    u64[>..] = [],
}

fn prepare(book: Book&) {
    book.ids.resize(SLOT_COUNT, NO_ID);
    book.log.resize(LOG_SIZE, 0);
}

fn forget(book: Book&, viewer: i64) {
    let first = viewer * WORDS;
    for &word in book.bits[first..first + WORDS] { word = 0; }
    book.cursors[viewer] = book.reuses;
}

fn open(book: Book&, viewer: i64) {
    while book.cursors.len <= viewer {
        book.cursors.push(0);
        book.bits.append([0; WORDS]);
    }
    forget(book, viewer);
}

fn catch_up(book: Book&, viewer: i64) {
    guard book.reuses - book.cursors[viewer] <= LOG_SIZE else {
        forget(book, viewer);
        return;
    }
    let first = viewer * WORDS;
    for entry in book.cursors[viewer]..book.reuses {
        let slot: i64 = book.log[entry % LOG_SIZE];
        book.bits[first + slot / WORD_BITS] &= ~(1 as u64 << (slot % WORD_BITS) as u64);
    }
    book.cursors[viewer] = book.reuses;
}

inline fn learn(book: Book&, viewer: i64, id: u32) -> bool {
    let slot: i64 = id & SLOT_MASK;
    let last = book.ids[slot];
    if last != id {
        book.ids[slot] = id;
        if last != NO_ID {
            book.log[book.reuses % LOG_SIZE] = slot as! u16;
            book.reuses += 1;
        }
    }
    if book.cursors[viewer] != book.reuses { catch_up(book, viewer); }
    let at = viewer * WORDS + slot / WORD_BITS;
    let bit = 1 as u64 << (slot % WORD_BITS) as u64;
    let fresh = book.bits[at] & bit == 0;
    book.bits[at] |= bit;
    return fresh;
}
