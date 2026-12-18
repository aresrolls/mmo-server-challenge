namespace transport;
import std;

let KIND_HELLO = 1;
let KIND_CHALLENGE = 2;
let KIND_CONNECT = 3;
let KIND_ACCEPT = 4;
let KIND_DATA = 5;
let KIND_BYE = 6;

let DATAGRAM_MAX = 1400;
let HELLO_MIN = 32;
let CHALLENGE_BYTES = 17;
let CONNECT_BYTES = 17;
let ACCEPT_BYTES = 13;
let BYE_BYTES = 5;
let DATA_HEADER = 21;
let DATA_SEGMENT_AT = 17;
let DATA_SEGMENTS_AT = 18;
let DATA_RELIABLE_COUNT_AT = 19;
let RELIABLE_HEADER = 6;
let RELIABLE_MAX = 1300;

let STATE_OPCODE = 0x82;
let STATE_HEADER = 9;
let STATE_RECORD = 13;
let SEGMENT_HEAD = DATA_HEADER + STATE_HEADER;
let SEGMENT_RECORDS = 105;
let SEGMENT_BYTES = SEGMENT_HEAD + SEGMENT_RECORDS * STATE_RECORD;
let SEGMENT_LIMIT = 255;
let TRAIN_BYTES_MAX = SEGMENT_LIMIT * SEGMENT_BYTES;
let TICK_END_MAX = 1300;
let MESSAGE_SEGMENTS = 40;

let SLOT_BITS = 14;
let SESSION_CAPACITY = 1 << SLOT_BITS;
let SLOT_MASK = SESSION_CAPACITY - 1;
let TAG_MASK = (1 << (32 - SLOT_BITS)) - 1;
let ADDRESS_BITS = SLOT_BITS + 1;
let ADDRESS_TABLE = 1 << ADDRESS_BITS;
let ADDRESS_MASK = ADDRESS_TABLE - 1;

let RESEND_TICKS = 5;
let RESEND_BYTES_PER_TICK = 2 * (RELIABLE_HEADER + RELIABLE_MAX);
let IDLE_TICKS = 100;
let COOKIE_EPOCH_TICKS = 200;
let INBOUND_BYTES_PER_TICK = 262144;

let RELIABLE_WINDOW = 128;
let WINDOW_MASK = RELIABLE_WINDOW - 1;
let NEVER_SENT = 0xFFFFFFFF;

let CHUNK_BYTES = 1024;
let CHUNK_LIMIT = 1 << 18;
let NO_CHUNK = 0xFFFFFFFF;

let HELD_SLOTS = 256;
let HELD_BYTES = 128;
let HELD_SPAN = 64;

struct Session {
    id: u32,
    address: u32,
    port: u16,
    live: bool,
    receive_next: u32,
    send_first: u32,
    unacked: u16,
    open_bytes: u16,
    last_heard: u32,
    inbound_tick: u32,
    inbound_bytes: u32,
    held: u16,
    nonce: u64,
}

struct Outbox {
    head_chunk: u32,
    head_at: u32,
    tail_chunk: u32,
    tail_at: u32,
    length: u16[RELIABLE_WINDOW],
    sent: u32[RELIABLE_WINDOW],
}

struct Cursor { chunk: u32, at: i64 }

struct Farewell { address: u32, port: u16, datagram: u8[BYE_BYTES] }

enum Received {
    Ignored,
    Answered,
    Opened { slot: i64 },
    Replaced { slot: i64 },
    Closed { slot: i64 },
    Heard { slot: i64 },
}

struct Train {
    fits: bool,
    address: u32,
    port: u16,
    start: i64,
    segment_bytes: i64,
    segments: i64,
    records: i64,
    tick_end_bytes: i64,
    segment: i64,
    segment_start: i64,
    cursor: i64,
    room: i64,
    pending: i64,
    total: i64,
    head: u8[SEGMENT_HEAD],
}

root struct Transport {
    sessions: Session[>..] = [],
    outboxes: Outbox[>..] = [],
    free_slots: u32[>..<] = [],
    address_slots: u32[>..] = [],
    chunks: u8[>..] = [],
    chunk_next: u32[>..] = [],
    held_owner: u32[>..] = [],
    held_sequence: u32[>..] = [],
    held_length: u16[>..] = [],
    held_bytes: u8[>..] = [],
    chunk_free: u32 = NO_CHUNK,
    live: i64 = 0,
    held: i64 = 0,
    key0: u64 = 0,
    key1: u64 = 0,
    generation: u64 = 0,
    reply: u8[..CHALLENGE_BYTES] = [],
}

inline fn read_u16(bytes: const u8[:], at: i64) -> u16 { bytes[at] | (bytes[at + 1] as u16 << 8) }

inline fn read_u32(bytes: const u8[:], at: i64) -> u32 {
    bytes[at] | (bytes[at + 1] as u32 << 8) | (bytes[at + 2] as u32 << 16) | (bytes[at + 3] as u32 << 24)
}

inline fn read_u64(bytes: const u8[:], at: i64) -> u64 { read_u32(bytes, at) | (read_u32(bytes, at + 4) as u64 << 32) }

inline fn write_u16(bytes: u8[:], at: i64, value: u16) {
    bytes[at] = value as! u8;
    bytes[at + 1] = (value >> 8) as! u8;
}

inline fn write_u32(bytes: u8[:], at: i64, value: u32) {
    bytes[at] = value as! u8;
    bytes[at + 1] = (value >> 8) as! u8;
    bytes[at + 2] = (value >> 16) as! u8;
    bytes[at + 3] = (value >> 24) as! u8;
}

fn push_u32(bytes: u8[..CHALLENGE_BYTES]&, value: u32) {
    bytes.push(value as! u8);
    bytes.push((value >> 8) as! u8);
    bytes.push((value >> 16) as! u8);
    bytes.push((value >> 24) as! u8);
}

fn push_u64(bytes: u8[..CHALLENGE_BYTES]&, value: u64) {
    push_u32(bytes, value as! u32);
    push_u32(bytes, (value >> 32) as! u32);
}

fn keyed_hash(key0: u64, key1: u64, word0: u64, word1: u64) -> u64 {
    var a: u64 = key0 ^ 0x736f6d6570736575;
    var b: u64 = key1 ^ 0x646f72616e646f6d;
    var c: u64 = key0 ^ 0x6c7967656e657261;
    var d: u64 = key1 ^ 0x7465646279746573;
    fn round() {
        a += b;
        b = rotl(b, 13) ^ a;
        a = rotl(a, 32);
        c += d;
        d = rotl(d, 16) ^ c;
        a += d;
        d = rotl(d, 21) ^ a;
        c += b;
        b = rotl(b, 17) ^ c;
        c = rotl(c, 32);
    }
    fn absorb(word: u64) {
        d ^= word;
        round();
        round();
        a ^= word;
    }
    absorb(word0);
    absorb(word1);
    absorb(16 << 56);
    c ^= 0xff;
    round();
    round();
    round();
    round();
    return a ^ b ^ c ^ d;
}

fn peer_word(address: u32, port: u16, epoch: u32) -> u64 {
    address | (port as u64 << 32) | ((epoch & 0xFFFF) as u64 << 48)
}

fn cookie(t: Transport&, address: u32, port: u16, nonce: u64, epoch: u32) -> u64 {
    keyed_hash(t.key0, t.key1, peer_word(address, port, epoch), nonce)
}

fn cookie_epoch(tick: u32) -> u32 { tick / COOKIE_EPOCH_TICKS }

fn init(t: Transport&, key0: u64, key1: u64) {
    t.key0 = key0;
    t.key1 = key1;
    if t.address_slots.len == 0 {
        push_n(t.address_slots, 0, ADDRESS_TABLE);
        push_n(t.held_owner, 0, HELD_SLOTS);
        push_n(t.held_sequence, 0, HELD_SLOTS);
        push_n(t.held_length, 0, HELD_SLOTS);
        push_n(t.held_bytes, 0, HELD_SLOTS * HELD_BYTES);
    }
}

fn slot_count(t: Transport&) -> i64 { t.sessions.len }

fn live_count(t: Transport&) -> i64 { t.live }

fn is_live(t: Transport&, slot: i64) -> bool { slot >= 0 && slot < t.sessions.len && t.sessions[slot].live }

fn session_id(t: Transport&, slot: i64) -> u32 { t.sessions[slot].id }

fn peer(t: Transport&, slot: i64) -> u32, u16 {
    let s .= t.sessions[slot];
    return s.address, s.port;
}

fn unacked_messages(t: Transport&, slot: i64) -> i64 { t.sessions[slot].unacked }

fn chunks_in_use(t: Transport&) -> i64 {
    var free = 0;
    var chunk = t.chunk_free;
    while chunk != NO_CHUNK {
        free += 1;
        chunk = t.chunk_next[chunk];
    }
    return t.chunk_next.len - free;
}

fn each_session<F>(t: Transport&) {
    for slot in t.sessions.len {
        if t.sessions[slot].live { F(slot); }
    }
}

fn timed_out(t: Transport&, slot: i64, tick: u32) -> bool { tick - t.sessions[slot].last_heard > IDLE_TICKS }

fn expire<F>(t: Transport&, tick: u32) {
    for slot in t.sessions.len {
        if t.sessions[slot].live && timed_out(t, slot, tick) {
            let farewell, closed = close(t, slot);
            if closed { F(slot, farewell); }
        }
    }
}

fn address_home(address: u32, port: u16) -> i64 {
    let mixed = (address | (port as u64 << 32)) * 0x9E3779B97F4A7C15;
    return (mixed >> (64 - ADDRESS_BITS)) as i64;
}

fn address_find(t: Transport&, address: u32, port: u16) -> i64 {
    var probe = address_home(address, port);
    loop {
        let entry = t.address_slots[probe];
        guard entry != 0 else { return -1; }
        let s .= t.sessions[entry - 1];
        if s.address == address && s.port == port { return entry - 1; }
        probe = (probe + 1) & ADDRESS_MASK;
    }
}

fn address_insert(t: Transport&, slot: i64) {
    let s .= t.sessions[slot];
    var probe = address_home(s.address, s.port);
    while t.address_slots[probe] != 0 { probe = (probe + 1) & ADDRESS_MASK; }
    t.address_slots[probe] = (slot + 1) as u32;
}

fn address_remove(t: Transport&, slot: i64) {
    let s .= t.sessions[slot];
    var hole = address_home(s.address, s.port);
    loop {
        let entry = t.address_slots[hole];
        guard entry != 0 else { return; }
        if entry == slot + 1 { break; }
        hole = (hole + 1) & ADDRESS_MASK;
    }
    var probe = (hole + 1) & ADDRESS_MASK;
    loop {
        let entry = t.address_slots[probe];
        guard entry != 0 else { break; }
        let other .= t.sessions[entry - 1];
        let home = address_home(other.address, other.port);
        if ((probe - home) & ADDRESS_MASK) >= ((probe - hole) & ADDRESS_MASK) {
            t.address_slots[hole] = entry;
            hole = probe;
        }
        probe = (probe + 1) & ADDRESS_MASK;
    }
    t.address_slots[hole] = 0;
}

fn chunk_take(t: Transport&) -> u32, bool {
    let free = t.chunk_free;
    if free != NO_CHUNK {
        t.chunk_free = t.chunk_next[free];
        t.chunk_next[free] = NO_CHUNK;
        return free, true;
    }
    let fresh = t.chunk_next.len;
    guard fresh < CHUNK_LIMIT else { return NO_CHUNK, false; }
    t.chunk_next.push(NO_CHUNK);
    push_n(t.chunks, 0, CHUNK_BYTES);
    return fresh as u32, true;
}

fn chunk_give(t: Transport&, chunk: u32) {
    t.chunk_next[chunk] = t.chunk_free;
    t.chunk_free = chunk;
}

fn outbox_write(t: Transport&, slot: i64, bytes: const u8[:]) -> bool {
    let box .= t.outboxes[slot];
    var done = 0;
    while done < bytes.len {
        if box.tail_chunk == NO_CHUNK || box.tail_at == CHUNK_BYTES {
            let fresh, taken = chunk_take(t);
            guard taken else { return false; }
            if box.tail_chunk == NO_CHUNK {
                box.head_chunk = fresh;
                box.head_at = 0;
            } else {
                t.chunk_next[box.tail_chunk] = fresh;
            }
            box.tail_chunk = fresh;
            box.tail_at = 0;
        }
        let at: i64 = box.tail_at;
        let take = min(bytes.len - done, CHUNK_BYTES - at);
        let base = box.tail_chunk * CHUNK_BYTES + at;
        t.chunks[base..base + take].move_from(bytes[done..done + take]);
        box.tail_at = (at + take) as u32;
        done += take;
    }
    return true;
}

fn outbox_skip(t: Transport&, slot: i64, count: i64) {
    let box .= t.outboxes[slot];
    var left = count;
    loop {
        let at: i64 = box.head_at;
        let room = CHUNK_BYTES - at;
        if left < room || box.head_chunk == box.tail_chunk {
            box.head_at = (at + left) as u32;
            break;
        }
        left -= room;
        let passed = box.head_chunk;
        box.head_chunk = t.chunk_next[passed];
        box.head_at = 0;
        chunk_give(t, passed);
    }
}

fn outbox_release(t: Transport&, slot: i64) {
    let box .= t.outboxes[slot];
    var chunk = box.head_chunk;
    while chunk != NO_CHUNK {
        let next = t.chunk_next[chunk];
        chunk_give(t, chunk);
        chunk = next;
    }
    box.head_chunk = NO_CHUNK;
    box.tail_chunk = NO_CHUNK;
    box.head_at = 0;
    box.tail_at = 0;
}

fn cursor_skip(t: Transport&, cursor: Cursor&, count: i64) {
    var left = count;
    while left > 0 {
        if cursor.at == CHUNK_BYTES {
            cursor.chunk = t.chunk_next[cursor.chunk];
            cursor.at = 0;
        }
        let take = min(left, CHUNK_BYTES - cursor.at);
        cursor.at += take;
        left -= take;
    }
}

fn cursor_copy(t: Transport&, cursor: Cursor&, out: u8[:], at: i64, count: i64) {
    var done = 0;
    while done < count {
        if cursor.at == CHUNK_BYTES {
            cursor.chunk = t.chunk_next[cursor.chunk];
            cursor.at = 0;
        }
        let take = min(count - done, CHUNK_BYTES - cursor.at);
        let base = cursor.chunk * CHUNK_BYTES + cursor.at;
        out[at + done..at + done + take].move_from(t.chunks[base..base + take]);
        cursor.at += take;
        done += take;
    }
}

fn seal(t: Transport&, slot: i64) {
    let s .= t.sessions[slot];
    let box .= t.outboxes[slot];
    let index = (s.send_first + s.unacked) & WINDOW_MASK;
    box.length[index] = s.open_bytes;
    box.sent[index] = NEVER_SENT;
    s.unacked += 1;
    s.open_bytes = 0;
}

fn rel_append(t: Transport&, slot: i64, frames: const u8[:]) -> bool {
    let s .= t.sessions[slot];
    guard s.live else { return false; }
    var from = 0;
    while from < frames.len {
        let room = RELIABLE_MAX - s.open_bytes;
        var end = from;
        loop {
            guard end + 2 <= frames.len else { break; }
            let size = 2 + read_u16(frames, end) as i64;
            guard size > 2 && end + size <= frames.len else { return false; }
            guard end - from + size <= room else { break; }
            end += size;
        }
        if end == from {
            guard s.open_bytes > 0 else { return false; }
            seal(t, slot);
            continue;
        }
        if s.open_bytes == 0 {
            guard s.unacked < RELIABLE_WINDOW else { return false; }
        }
        guard outbox_write(t, slot, frames[from..end]) else { return false; }
        s.open_bytes += (end - from) as u16;
        from = end;
    }
    return true;
}

fn acknowledge(t: Transport&, slot: i64, ack: u32) {
    let s .= t.sessions[slot];
    guard s.unacked > 0 && ack > s.send_first else { return; }
    let box .= t.outboxes[slot];
    let upto = min(ack, s.send_first + s.unacked);
    while s.send_first < upto {
        outbox_skip(t, slot, box.length[s.send_first & WINDOW_MASK]);
        s.send_first += 1;
        s.unacked -= 1;
    }
    if s.unacked == 0 && s.open_bytes == 0 { outbox_release(t, slot); }
}

fn held_drop(t: Transport&, slot: i64) {
    let s .= t.sessions[slot];
    for index in HELD_SLOTS {
        guard s.held > 0 else { break; }
        if t.held_owner[index] == slot + 1 {
            t.held_owner[index] = 0;
            t.held -= 1;
            s.held -= 1;
        }
    }
}

fn held_find(t: Transport&, slot: i64, sequence: u32) -> i64 {
    for index in HELD_SLOTS {
        if t.held_owner[index] == slot + 1 && t.held_sequence[index] == sequence { return index; }
    }
    return -1;
}

fn held_keep(t: Transport&, slot: i64, sequence: u32, body: const u8[:]) {
    let s .= t.sessions[slot];
    guard body.len <= HELD_BYTES && sequence - s.receive_next <= HELD_SPAN && t.held < HELD_SLOTS else { return; }
    var spare = -1;
    for index in HELD_SLOTS {
        let owner = t.held_owner[index];
        if owner == 0 {
            if spare < 0 { spare = index; }
        } else if owner == slot + 1 && t.held_sequence[index] == sequence {
            return;
        }
    }
    guard spare >= 0 else { return; }
    t.held_owner[spare] = (slot + 1) as u32;
    t.held_sequence[spare] = sequence;
    t.held_length[spare] = body.len as u16;
    let base = spare * HELD_BYTES;
    t.held_bytes[base..base + body.len].move_from(body);
    t.held += 1;
    s.held += 1;
}

fn session_open(t: Transport&, tick: u32, address: u32, port: u16, nonce: u64) -> i64 {
    var slot = -1;
    if t.free_slots.len > 0 {
        slot = t.free_slots.pop();
    } else {
        guard t.sessions.len < SESSION_CAPACITY else { return -1; }
        slot = t.sessions.len;
        t.sessions.push(Session { .. });
        t.outboxes.push(Outbox { head_chunk: NO_CHUNK, tail_chunk: NO_CHUNK, .. });
    }
    t.generation += 1;
    let mixed = keyed_hash(t.key0, t.key1, peer_word(address, port, 0xFFFF), nonce ^ (t.generation << 1 | 1));
    var tag = ((mixed >> 40) as! u32) & TAG_MASK;
    if tag == 0 { tag = 1; }
    let s .= t.sessions[slot];
    s.id = (tag << SLOT_BITS) | slot as u32;
    s.address = address;
    s.port = port;
    s.live = true;
    s.receive_next = 1;
    s.send_first = 1;
    s.unacked = 0;
    s.open_bytes = 0;
    s.last_heard = tick;
    s.inbound_tick = tick;
    s.inbound_bytes = 0;
    s.held = 0;
    s.nonce = nonce;
    t.live += 1;
    address_insert(t, slot);
    return slot;
}

fn close(t: Transport&, slot: i64) -> Farewell, bool {
    guard is_live(t, slot) else { return Farewell { .. }, false; }
    let s .= t.sessions[slot];
    address_remove(t, slot);
    outbox_release(t, slot);
    if s.held > 0 { held_drop(t, slot); }
    s.live = false;
    s.unacked = 0;
    s.open_bytes = 0;
    t.live -= 1;
    t.free_slots.push(slot as u32);
    var farewell = Farewell { address: s.address, port: s.port, .. };
    farewell.datagram[0] = KIND_BYE;
    write_u32(farewell.datagram, 1, s.id);
    return farewell, true;
}

fn reject(t: Transport&, slot: i64) -> Received {
    let farewell, closed = close(t, slot);
    if closed { t.reply.append(farewell.datagram); }
    return Received.Closed { slot: slot };
}

fn session_of(t: Transport&, id: u32, address: u32, port: u16) -> i64 {
    let slot: i64 = id & SLOT_MASK;
    guard slot < t.sessions.len else { return -1; }
    let s .= t.sessions[slot];
    guard s.live && s.id == id && s.address == address && s.port == port else { return -1; }
    return slot;
}

fn frames_whole(body: const u8[:]) -> bool {
    var at = 0;
    while at < body.len {
        guard at + 2 <= body.len else { return false; }
        let length: i64 = read_u16(body, at);
        guard length > 0 && at + 2 + length <= body.len else { return false; }
        at += 2 + length;
    }
    return true;
}

fn unreliable_end(datagram: const u8[:], from: i64) -> i64 {
    var end = from;
    while end + 2 <= datagram.len {
        let length: i64 = read_u16(datagram, end);
        guard length > 0 && end + 2 + length <= datagram.len else { break; }
        end += 2 + length;
    }
    return end;
}

fn answer_accept(t: Transport&, nonce: u64, id: u32) {
    t.reply.push(KIND_ACCEPT);
    push_u64(t.reply, nonce);
    push_u32(t.reply, id);
}

fn on_hello(t: Transport&, tick: u32, address: u32, port: u16, datagram: const u8[:]) -> Received {
    guard datagram.len >= HELLO_MIN else { return Received.Ignored; }
    let nonce = read_u64(datagram, 1);
    t.reply.push(KIND_CHALLENGE);
    push_u64(t.reply, nonce);
    push_u64(t.reply, cookie(t, address, port, nonce, cookie_epoch(tick)));
    return Received.Answered;
}

fn on_connect(t: Transport&, tick: u32, address: u32, port: u16, datagram: const u8[:]) -> Received {
    guard datagram.len >= CONNECT_BYTES else { return Received.Ignored; }
    let nonce = read_u64(datagram, 1);
    let offered = read_u64(datagram, 9);
    let epoch = cookie_epoch(tick);
    guard offered == cookie(t, address, port, nonce, epoch) || offered == cookie(t, address, port, nonce, epoch - 1) else {
        return Received.Ignored;
    }
    let known = address_find(t, address, port);
    if known >= 0 && t.sessions[known].nonce == nonce {
        t.sessions[known].last_heard = tick;
        answer_accept(t, nonce, t.sessions[known].id);
        return Received.Answered;
    }
    if known >= 0 { close(t, known); }
    let slot = session_open(t, tick, address, port, nonce);
    guard slot >= 0 else { return Received.Ignored; }
    answer_accept(t, nonce, t.sessions[slot].id);
    if known >= 0 {
        assert(slot == known);
        return Received.Replaced { slot: slot };
    }
    return Received.Opened { slot: slot };
}

fn on_bye(t: Transport&, address: u32, port: u16, datagram: const u8[:]) -> Received {
    guard datagram.len >= BYE_BYTES else { return Received.Ignored; }
    let slot = session_of(t, read_u32(datagram, 1), address, port);
    guard slot >= 0 else { return Received.Ignored; }
    close(t, slot);
    return Received.Closed { slot: slot };
}

fn on_data<F>(t: Transport&, tick: u32, address: u32, port: u16, datagram: const u8[:]) -> Received {
    guard datagram.len >= DATA_HEADER else { return Received.Ignored; }
    let slot = session_of(t, read_u32(datagram, 1), address, port);
    guard slot >= 0 else { return Received.Ignored; }
    let messages: i64 = read_u16(datagram, DATA_RELIABLE_COUNT_AT);
    var at = DATA_HEADER;
    for message in messages {
        guard at + RELIABLE_HEADER <= datagram.len else { return Received.Ignored; }
        at += RELIABLE_HEADER + read_u16(datagram, at + 4);
        guard at <= datagram.len else { return Received.Ignored; }
    }
    let s .= t.sessions[slot];
    s.last_heard = tick;
    if s.inbound_tick != tick {
        s.inbound_tick = tick;
        s.inbound_bytes = 0;
    }
    s.inbound_bytes += datagram.len as u32;
    guard s.inbound_bytes <= INBOUND_BYTES_PER_TICK else { return reject(t, slot); }
    acknowledge(t, slot, read_u32(datagram, 5));
    at = DATA_HEADER;
    for message in messages {
        let sequence = read_u32(datagram, at);
        let length: i64 = read_u16(datagram, at + 4);
        let body = datagram[at + RELIABLE_HEADER..at + RELIABLE_HEADER + length];
        at += RELIABLE_HEADER + length;
        if sequence == s.receive_next {
            guard frames_whole(body) else { return reject(t, slot); }
            s.receive_next += 1;
            guard F(slot, body, true) else { return reject(t, slot); }
            guard s.live else { return Received.Closed { slot: slot }; }
            while s.held > 0 {
                let index = held_find(t, slot, s.receive_next);
                guard index >= 0 else { break; }
                let base = index * HELD_BYTES;
                let kept = t.held_bytes[base..base + t.held_length[index]];
                t.held_owner[index] = 0;
                t.held -= 1;
                s.held -= 1;
                s.receive_next += 1;
                guard F(slot, kept, true) else { return reject(t, slot); }
                guard s.live else { return Received.Closed { slot: slot }; }
            }
        } else if sequence > s.receive_next {
            if frames_whole(body) { held_keep(t, slot, sequence, body); }
        }
    }
    let end = unreliable_end(datagram, at);
    if end > at {
        guard F(slot, datagram[at..end], false) else { return reject(t, slot); }
        guard s.live else { return Received.Closed { slot: slot }; }
    }
    return Received.Heard { slot: slot };
}

fn on_datagram<F>(t: Transport&, tick: u32, address: u32, port: u16, datagram: const u8[:]) -> Received {
    t.reply.clear();
    guard datagram.len > 0 else { return Received.Ignored; }
    match datagram[0] {
        KIND_DATA => on_data(t, tick, address, port, datagram, F),
        KIND_HELLO => on_hello(t, tick, address, port, datagram),
        KIND_CONNECT => on_connect(t, tick, address, port, datagram),
        KIND_BYE => on_bye(t, address, port, datagram),
        _ => Received.Ignored,
    }
}

fn each_unacked<F>(t: Transport&, slot: i64, tick: u32, mark: bool) {
    let s .= t.sessions[slot];
    let box .= t.outboxes[slot];
    var budget = RESEND_BYTES_PER_TICK;
    for offset in s.unacked {
        let sequence = s.send_first + offset as u32;
        let index = sequence & WINDOW_MASK;
        let length: i64 = box.length[index];
        let sent = box.sent[index];
        let cost = RELIABLE_HEADER + length;
        var due = sent == NEVER_SENT;
        if !due && tick - sent >= RESEND_TICKS && cost <= budget {
            budget -= cost;
            due = true;
        }
        if due && mark { box.sent[index] = tick; }
        F(sequence, length, due);
    }
}

fn state_bytes(records: i64) -> i64 { if records > 0 { STATE_HEADER + records * STATE_RECORD } else { 0 } }

fn zero_fill(out: u8[:], from: i64, upto: i64) {
    guard from < upto else { return; }
    assert(from >= 0 && upto <= out.len);
    let gap = out[from..upto];
    for index in gap.len { gap[index] = 0; }
}

fn open_segment(w: Train&, out: u8[:]) {
    let next = w.segment_start + w.segment_bytes;
    zero_fill(out, w.cursor, next);
    w.segment += 1;
    w.segment_start = next;
    assert(next >= 0 && next <= out.len && next + DATA_HEADER <= out.len);
    let head = out[next..next + DATA_HEADER];
    head.move_from(w.head[..DATA_HEADER]);
    head[DATA_SEGMENT_AT] = w.segment as! u8;
    w.cursor = next + DATA_HEADER;
}

fn open_state(w: Train&, out: u8[:], records: i64) {
    let from = w.cursor;
    assert(from >= 0 && from <= out.len && from + STATE_HEADER <= out.len);
    let head = out[from..from + STATE_HEADER];
    head.move_from(w.head[DATA_HEADER..]);
    if records != SEGMENT_RECORDS {
        write_u16(head, 0, (STATE_HEADER - 2 + records * STATE_RECORD) as u16);
        write_u16(head, 7, records as u16);
    }
    w.cursor = from + STATE_HEADER;
    w.room = records * STATE_RECORD;
    w.pending -= records;
}

fn next_state(w: Train&, out: u8[:]) {
    assert(w.pending > 0);
    open_segment(w, out);
    open_state(w, out, min(SEGMENT_RECORDS, w.pending));
}

fn train_begin(t: Transport&, slot: i64, tick: u32, records: i64, tick_end_bytes: i64, out: u8[:], at: i64) -> Train {
    let s .= t.sessions[slot];
    assert(s.live && records >= 0 && at >= 0 && tick_end_bytes > 0 && tick_end_bytes <= TICK_END_MAX);
    if s.open_bytes > 0 { seal(t, slot); }
    var carried = 0;
    var used = DATA_HEADER;
    if s.unacked > 0 {
        each_unacked(t, slot, tick, false) { sequence, length, due =>
            if due {
                let cost = RELIABLE_HEADER + length;
                if used + cost > SEGMENT_BYTES {
                    carried += 1;
                    used = DATA_HEADER;
                }
                used += cost;
            }
        };
    }
    var w = Train {
        address: s.address,
        port: s.port,
        start: at,
        segment_bytes: SEGMENT_BYTES,
        segments: 1,
        records: records,
        tick_end_bytes: tick_end_bytes,
        segment_start: at,
        cursor: at,
        pending: records,
        ..
    };
    var first = records;
    if carried == 0 && used + state_bytes(records) + tick_end_bytes <= DATAGRAM_MAX {
        w.segment_bytes = DATAGRAM_MAX;
    } else {
        let first_room = max(0, (SEGMENT_BYTES - used - STATE_HEADER) / STATE_RECORD);
        let most = first_room + SEGMENT_RECORDS * (SEGMENT_LIMIT - 2 - carried);
        if records > most {
            w.records = most;
            w.pending = most;
        }
        first = min(w.records, first_room);
        let rest = w.records - first;
        if rest == 0 {
            w.segments = carried + 1;
            if used + state_bytes(first) + tick_end_bytes > SEGMENT_BYTES { w.segments += 1; }
        } else {
            let tail = rest % SEGMENT_RECORDS;
            w.segments = carried + 1 + rest / SEGMENT_RECORDS;
            if tail > 0 { w.segments += 1; }
            if tail == 0 || DATA_HEADER + state_bytes(tail) + tick_end_bytes > SEGMENT_BYTES { w.segments += 1; }
        }
    }
    guard at + w.segments * w.segment_bytes <= out.len else { return w; }
    w.fits = true;
    w.head[0] = KIND_DATA;
    write_u32(w.head, 1, s.id);
    write_u32(w.head, 5, s.receive_next);
    write_u32(w.head, 9, tick);
    write_u32(w.head, 13, s.send_first + s.unacked);
    w.head[DATA_SEGMENTS_AT] = w.segments as! u8;
    write_u16(w.head, DATA_HEADER, STATE_HEADER - 2 + SEGMENT_RECORDS * STATE_RECORD);
    w.head[DATA_HEADER + 2] = STATE_OPCODE;
    write_u32(w.head, DATA_HEADER + 3, tick);
    write_u16(w.head, DATA_HEADER + 7, SEGMENT_RECORDS);
    w.segment = -1;
    w.segment_start = at - w.segment_bytes;
    open_segment(w, out);
    if s.unacked > 0 {
        let box .= t.outboxes[slot];
        var cursor = Cursor { chunk: box.head_chunk, at: box.head_at };
        var count: u16 = 0;
        each_unacked(t, slot, tick, true) { sequence, length, due =>
            if due {
                let cost = RELIABLE_HEADER + length;
                if w.cursor - w.segment_start + cost > SEGMENT_BYTES {
                    write_u16(out, w.segment_start + DATA_RELIABLE_COUNT_AT, count);
                    count = 0;
                    open_segment(w, out);
                }
                write_u32(out, w.cursor, sequence);
                write_u16(out, w.cursor + 4, length as u16);
                cursor_copy(t, cursor, out, w.cursor + RELIABLE_HEADER, length);
                w.cursor += cost;
                count += 1;
            } else {
                cursor_skip(t, cursor, length);
            }
        };
        write_u16(out, w.segment_start + DATA_RELIABLE_COUNT_AT, count);
    }
    if first > 0 { open_state(w, out, first); }
    return w;
}

checkfree fn train_rows(w: Train&, out: u8[:], rows: const u8[:]) {
    var from = 0;
    loop {
        let take = min(rows.len - from, w.room);
        let low = w.cursor;
        let high = low + take;
        let upto = from + take;
        assert(low >= 0 && low <= high && high <= out.len && from >= 0 && from <= upto && upto <= rows.len);
        out[low..high].move_from(rows[from..upto]);
        w.cursor = high;
        w.room -= take;
        from = upto;
        if from == rows.len { break; }
        next_state(w, out);
    }
}

checkfree fn train_end(w: Train&, out: u8[:], tick_end: const u8[:]) -> i64 {
    assert(w.fits && w.room == 0 && w.pending == 0 && tick_end.len == w.tick_end_bytes);
    if w.cursor - w.segment_start + tick_end.len > w.segment_bytes { open_segment(w, out); }
    let low = w.cursor;
    let high = low + tick_end.len;
    assert(low >= 0 && low <= high && high <= out.len);
    out[low..high].move_from(tick_end);
    w.cursor = high;
    assert(w.segment + 1 == w.segments);
    w.total = w.cursor - w.start;
    return w.total;
}

fn train_messages(w: Train&) -> i64 { (w.segments + MESSAGE_SEGMENTS - 1) / MESSAGE_SEGMENTS }

fn train_message(w: Train&, index: i64) -> i64, i64 {
    let stride = MESSAGE_SEGMENTS * w.segment_bytes;
    let from = index * stride;
    return w.start + from, min(stride, w.total - from);
}
