import std;
import os;
import transport;

let HOME: u32 = 0x0A000001;
let HOME_PORT: u16 = 40000;
let EXTENSION_OPCODE: u8 = 0xA5;
let STATE_OPCODE: u8 = 0x82;
let TICK_END_OPCODE: u8 = 0x87;
let TICK_END_BYTES = 21;
let OUT_BYTES = 1 << 20;

let PHASE_HELLO = 0;
let PHASE_CONNECT = 1;
let PHASE_OPEN = 2;
let PHASE_CLOSED = 3;

let IGNORED = 0;
let ANSWERED = 1;
let OPENED = 2;
let REPLACED = 3;
let CLOSED = 4;
let HEARD = 5;

var checks = 0;
var failures = 0;

fn expect(holds: bool, what: const u8[:]) {
    checks += 1;
    if !holds {
        failures += 1;
        print("FAIL ", what);
    }
}

fn kind_of(received: transport::Received) -> i64 {
    match received {
        Ignored => IGNORED,
        Answered => ANSWERED,
        Opened o => OPENED,
        Replaced r => REPLACED,
        Closed c => CLOSED,
        Heard h => HEARD,
    }
}

fn slot_of(received: transport::Received) -> i64 {
    match received {
        Opened o => o.slot,
        Replaced r => r.slot,
        Closed c => c.slot,
        Heard h => h.slot,
        _ => -1,
    }
}

fn put_u16(out: u8[>..]&, value: u16) {
    out.push(value as! u8);
    out.push((value >> 8) as! u8);
}

fn put_u32(out: u8[>..]&, value: u32) {
    put_u16(out, value as! u16);
    put_u16(out, (value >> 16) as! u16);
}

fn put_u64(out: u8[>..]&, value: u64) {
    put_u32(out, value as! u32);
    put_u32(out, (value >> 32) as! u32);
}

fn get_u16(bytes: const u8[:], at: i64) -> u16 { transport::read_u16(bytes, at) }

fn get_u32(bytes: const u8[:], at: i64) -> u32 { transport::read_u32(bytes, at) }

fn get_u64(bytes: const u8[:], at: i64) -> u64 { transport::read_u64(bytes, at) }

fn put_frame(out: u8[>..]&, opcode: u8, payload: i64, mark: u32) {
    put_u16(out, (payload + 1) as u16);
    out.push(opcode);
    for index in payload { out.push(((mark >> ((index & 3) * 8)) as! u8) ^ (index as! u8)); }
}

fn put_tick_end(out: u8[>..]&, tick: u32) {
    put_u16(out, TICK_END_BYTES - 2);
    out.push(TICK_END_OPCODE);
    put_u32(out, tick);
    put_u32(out, tick ^ 0x5A5A5A5A);
    for index in TICK_END_BYTES - 11 { out.push(index as! u8); }
}

fn put_rows(out: u8[>..]&, first: u32, count: i64) {
    for index in count {
        put_u32(out, first + index as u32);
        for part in transport::STATE_RECORD - 4 { out.push(((index * 7 + part) & 255) as! u8); }
    }
}

fn put_hello(out: u8[>..]&, nonce: u64, bytes: i64) {
    out.push(transport::KIND_HELLO);
    put_u64(out, nonce);
    while out.len < bytes { out.push(0); }
}

fn put_connect(out: u8[>..]&, nonce: u64, cookie: u64) {
    out.push(transport::KIND_CONNECT);
    put_u64(out, nonce);
    put_u64(out, cookie);
}

fn put_bye(out: u8[>..]&, session: u32) {
    out.push(transport::KIND_BYE);
    put_u32(out, session);
}

fn put_data(out: u8[>..]&, session: u32, ack: u32, tick: u32, next: u32, segment: u8, segments: u8, messages: u16) {
    out.push(transport::KIND_DATA);
    put_u32(out, session);
    put_u32(out, ack);
    put_u32(out, tick);
    put_u32(out, next);
    out.push(segment);
    out.push(segments);
    put_u16(out, messages);
}

fn put_reliable(out: u8[>..]&, sequence: u32, body: const u8[:]) {
    put_u32(out, sequence);
    put_u16(out, body.len as u16);
    out.append(body);
}

fn feed(t: transport::Transport&, tick: u32, address: u32, port: u16, datagram: const u8[:], sink: u8[>..]&) -> transport::Received {
    transport::on_datagram(t, tick, address, port, datagram) { slot, frames, reliable =>
        sink.append(frames);
        true
    }
}

fn hush(t: transport::Transport&, tick: u32, address: u32, port: u16, datagram: const u8[:]) -> transport::Received {
    transport::on_datagram(t, tick, address, port, datagram) { slot, frames, reliable => true }
}

fn challenge(t: transport::Transport&, tick: u32, address: u32, port: u16, nonce: u64) -> u64 {
    var hello: u8[>..] = [];
    put_hello(hello, nonce, transport::HELLO_MIN);
    let received = hush(t, tick, address, port, hello);
    guard kind_of(received) == ANSWERED && t.reply.len == transport::CHALLENGE_BYTES else { return 0; }
    return get_u64(t.reply, 9);
}

fn join(t: transport::Transport&, tick: u32, address: u32, port: u16, nonce: u64) -> i64, u32 {
    let cookie = challenge(t, tick, address, port, nonce);
    var connect: u8[>..] = [];
    put_connect(connect, nonce, cookie);
    let received = hush(t, tick, address, port, connect);
    guard kind_of(received) == OPENED || kind_of(received) == REPLACED else { return -1, 0; }
    return slot_of(received), get_u32(t.reply, 9);
}

fn client_ack(t: transport::Transport&, tick: u32, address: u32, port: u16, session: u32, ack: u32) {
    var data: u8[>..] = [];
    put_data(data, session, ack, 0, 1, 0, 1, 0);
    hush(t, tick, address, port, data);
}

struct Parsed {
    valid: bool,
    session: u32,
    ack: u32,
    tick: u32,
    next: u32,
    segment: i64,
    segments: i64,
    messages: i64,
    tail_from: i64,
    tail_end: i64,
}

fn parse(datagram: const u8[:]) -> Parsed {
    var parsed = Parsed { .. };
    guard datagram.len >= transport::DATA_HEADER && datagram[0] == transport::KIND_DATA else { return parsed; }
    parsed.session = get_u32(datagram, 1);
    parsed.ack = get_u32(datagram, 5);
    parsed.tick = get_u32(datagram, 9);
    parsed.next = get_u32(datagram, 13);
    parsed.segment = datagram[17];
    parsed.segments = datagram[18];
    parsed.messages = get_u16(datagram, 19);
    var at = transport::DATA_HEADER;
    for message in parsed.messages {
        guard datagram.len >= at + 6 else { return parsed; }
        let length: i64 = get_u16(datagram, at + 4);
        at += 6;
        guard datagram.len >= at + length else { return parsed; }
        at += length;
    }
    var end = at;
    while end + 2 <= datagram.len {
        let length: i64 = get_u16(datagram, end);
        if length == 0 || end + 2 + length > datagram.len { break; }
        end += 2 + length;
    }
    parsed.tail_from = at;
    parsed.tail_end = end;
    parsed.valid = true;
    return parsed;
}

fn each_reliable<F>(datagram: const u8[:], parsed: Parsed) {
    var at = transport::DATA_HEADER;
    for message in parsed.messages {
        let sequence = get_u32(datagram, at);
        let length: i64 = get_u16(datagram, at + 4);
        F(sequence, datagram[at + 6..at + 6 + length]);
        at += 6 + length;
    }
}

fn each_frame<F>(stream: const u8[:]) -> bool {
    var at = 0;
    while at < stream.len {
        guard at + 2 <= stream.len else { return false; }
        let length: i64 = get_u16(stream, at);
        guard length > 0 && at + 2 + length <= stream.len else { return false; }
        F(stream[at + 2], stream[at..at + 2 + length]);
        at += 2 + length;
    }
    return true;
}

struct Pending { sequence: u32, sent: i64, body: u8[..1300] }

struct Kept { sequence: u32, body: u8[..1300] }

struct Part { present: bool, bytes: u8[..1400] }

root struct Client {
    phase: i64 = PHASE_HELLO,
    nonce: u64 = 0,
    cookie: u64 = 0,
    session: u32 = 0,
    last_handshake: i64 = -1,
    pending: Pending[>..] = [],
    pending_first: i64 = 0,
    next_sequence: u32 = 1,
    receive_next: u32 = 1,
    kept: Kept[>..] = [],
    need_ack: bool = false,
    last_ack: i64 = -1,
    unreliable_tick: u32 = 0,
    holding: bool = false,
    parts_tick: u32 = 0,
    parts_count: i64 = 0,
    parts_have: i64 = 0,
    parts: Part[>..] = [],
    stream: u8[>..] = [],
    partial_ticks: i64 = 0,
    dropped_stale: i64 = 0,
    dropped_gap: i64 = 0,
    duplicate_reliable: i64 = 0,
}

fn due(last: i64, now: i64, every: i64) -> bool { last < 0 || now - last >= every }

fn client_queue(c: Client&, frames: const u8[:]) {
    var start = 0;
    var at = 0;
    while at + 2 <= frames.len {
        let size = 2 + get_u16(frames, at) as i64;
        if at + size > frames.len { break; }
        if at + size - start > transport::RELIABLE_MAX && at > start {
            c.pending.push(Pending { sequence: c.next_sequence, sent: -1, body: frames[start..at] });
            c.next_sequence += 1;
            start = at;
        }
        at += size;
    }
    if at > start {
        c.pending.push(Pending { sequence: c.next_sequence, sent: -1, body: frames[start..at] });
        c.next_sequence += 1;
    }
}

fn client_release(c: Client&) {
    guard c.holding else { return; }
    c.holding = false;
    c.unreliable_tick = c.parts_tick + 1;
    if c.parts_have < c.parts_count { c.partial_ticks += 1; }
    if c.receive_next == 1 {
        c.dropped_gap += 1;
        return;
    }
    for index in c.parts_count {
        if c.parts[index].present { c.stream.append(c.parts[index].bytes); }
    }
}

fn client_kept(c: Client&, sequence: u32) -> i64 {
    for index in c.kept.len {
        if c.kept[index].sequence == sequence { return index; }
    }
    return -1;
}

fn client_on_datagram(c: Client&, datagram: const u8[:]) -> bool {
    guard datagram.len > 0 else { return true; }
    let kind = datagram[0];
    if kind == transport::KIND_CHALLENGE && c.phase == PHASE_HELLO && datagram.len >= 17 {
        if get_u64(datagram, 1) == c.nonce {
            c.cookie = get_u64(datagram, 9);
            c.phase = PHASE_CONNECT;
            c.last_handshake = -1;
        }
    } else if kind == transport::KIND_ACCEPT && c.phase == PHASE_CONNECT && datagram.len >= 13 {
        if get_u64(datagram, 1) == c.nonce {
            c.session = get_u32(datagram, 9);
            c.phase = PHASE_OPEN;
        }
    } else if kind == transport::KIND_BYE && c.phase == PHASE_OPEN && datagram.len >= 5 {
        if get_u32(datagram, 1) == c.session {
            c.phase = PHASE_CLOSED;
            return false;
        }
    } else if kind == transport::KIND_DATA && c.phase == PHASE_OPEN {
        let parsed = parse(datagram);
        guard parsed.valid && parsed.session == c.session else { return true; }
        while c.pending_first < c.pending.len && c.pending[c.pending_first].sequence < parsed.ack { c.pending_first += 1; }
        each_reliable(datagram, parsed) { sequence, body =>
            c.need_ack = true;
            if sequence < c.receive_next {
                c.duplicate_reliable += 1;
            } else if sequence == c.receive_next {
                c.stream.append(body);
                c.receive_next += 1;
                loop {
                    let index = client_kept(c, c.receive_next);
                    guard index >= 0 else { break; }
                    c.stream.append(c.kept[index].body);
                    c.kept[index].sequence = 0;
                    c.receive_next += 1;
                }
            } else if client_kept(c, sequence) < 0 {
                c.kept.push(Kept { sequence: sequence, body: body });
            }
        };
        let tick = parsed.tick;
        if tick < c.unreliable_tick {
            if parsed.tail_end > parsed.tail_from { c.dropped_stale += 1; }
            return true;
        }
        if c.holding && c.parts_tick < tick { client_release(c); }
        if !c.holding {
            c.holding = true;
            c.parts_tick = tick;
            c.parts_count = max(parsed.segments, 1);
            c.parts_have = 0;
            while c.parts.len < c.parts_count { c.parts.push(Part { .. }); }
            for index in c.parts_count { c.parts[index].present = false; }
        }
        let index = parsed.segment;
        if index < c.parts_count && !c.parts[index].present {
            c.parts[index].present = true;
            c.parts[index].bytes.clear();
            c.parts[index].bytes.append(datagram[parsed.tail_from..parsed.tail_end]);
            c.parts_have += 1;
        }
        if c.parts_have == c.parts_count { client_release(c); }
    }
    return true;
}

fn client_poll<F>(c: Client&, now: i64) {
    if c.phase == PHASE_HELLO {
        if due(c.last_handshake, now, 250) {
            c.last_handshake = now;
            var hello: u8[>..] = [];
            put_hello(hello, c.nonce, transport::HELLO_MIN);
            F(hello);
        }
    } else if c.phase == PHASE_CONNECT {
        if due(c.last_handshake, now, 250) {
            c.last_handshake = now;
            var connect: u8[>..] = [];
            put_connect(connect, c.nonce, c.cookie);
            F(connect);
        }
    } else if c.phase == PHASE_OPEN {
        var data: u8[>..] = [];
        var count: u16 = 0;
        var sent_any = false;
        put_data(data, c.session, c.receive_next, 0, c.next_sequence, 0, 1, 0);
        for index in c.pending_first..c.pending.len {
            let p .= c.pending[index];
            if !due(p.sent, now, 250) { continue; }
            if data.len + 6 + p.body.len > transport::DATAGRAM_MAX && count > 0 {
                transport::write_u16(data, 19, count);
                F(data);
                sent_any = true;
                data.clear();
                put_data(data, c.session, c.receive_next, 0, c.next_sequence, 0, 1, 0);
                count = 0;
            }
            put_reliable(data, p.sequence, p.body);
            p.sent = now;
            count += 1;
        }
        let ack_due = (c.need_ack && due(c.last_ack, now, 100)) || due(c.last_ack, now, 1000);
        if count > 0 || (ack_due && !sent_any) {
            transport::write_u16(data, 19, count);
            F(data);
            sent_any = true;
        }
        if sent_any {
            c.need_ack = false;
            c.last_ack = now;
        }
    }
}

fn client_bye<F>(c: Client&) {
    if c.phase == PHASE_OPEN {
        var bye: u8[>..] = [];
        put_bye(bye, c.session);
        F(bye);
    }
    c.phase = PHASE_CLOSED;
}

fn test_keyed_hash() {
    let digest = transport::keyed_hash(0x0706050403020100, 0x0f0e0d0c0b0a0908, 0x0706050403020100, 0x0f0e0d0c0b0a0908);
    expect(digest == 0x3f2acc7f57c29bdb, "siphash-2-4 reference vector for a 16 byte message");
}

fn test_handshake() {
    var t = transport::Transport { .. };
    transport::init(t, 0x1122334455667788, 0x99AABBCCDDEEFF00);
    var short_hello: u8[>..] = [];
    put_hello(short_hello, 7, 31);
    expect(kind_of(hush(t, 0, HOME, HOME_PORT, short_hello)) == IGNORED, "hello shorter than 32 bytes is ignored");
    expect(t.reply.len == 0, "ignored hello has no reply");
    var hello: u8[>..] = [];
    put_hello(hello, 7, 32);
    expect(kind_of(hush(t, 0, HOME, HOME_PORT, hello)) == ANSWERED, "hello is answered");
    expect(t.reply.len == 17 && t.reply.len < hello.len, "challenge is 17 bytes, fewer than hello");
    expect(t.reply[0] == transport::KIND_CHALLENGE && get_u64(t.reply, 1) == 7, "challenge echoes nonce");
    expect(transport::slot_count(t) == 0 && transport::live_count(t) == 0, "hello allocates no session");
    let cookie = get_u64(t.reply, 9);
    expect(challenge(t, 0, HOME, HOME_PORT, 7) == cookie, "cookie is stateless and repeatable");
    expect(challenge(t, 0, HOME, HOME_PORT, 8) != cookie, "cookie depends on nonce");
    expect(challenge(t, 0, HOME + 1, HOME_PORT, 7) != cookie, "cookie depends on address");
    expect(challenge(t, 0, HOME, HOME_PORT + 1, 7) != cookie, "cookie depends on port");
    expect(challenge(t, transport::COOKIE_EPOCH_TICKS, HOME, HOME_PORT, 7) != cookie, "cookie depends on time window");

    var wrong: u8[>..] = [];
    put_connect(wrong, 7, cookie ^ 1);
    expect(kind_of(hush(t, 0, HOME, HOME_PORT, wrong)) == IGNORED, "connect with wrong cookie is ignored");
    var connect: u8[>..] = [];
    put_connect(connect, 7, cookie);
    expect(kind_of(hush(t, 0, HOME + 1, HOME_PORT, connect)) == IGNORED, "connect from another address is ignored");
    expect(kind_of(hush(t, 0, HOME, HOME_PORT + 1, connect)) == IGNORED, "connect from another port is ignored");
    expect(kind_of(hush(t, 0, HOME, HOME_PORT, connect[..16])) == IGNORED, "truncated connect is ignored");
    expect(kind_of(hush(t, 2 * transport::COOKIE_EPOCH_TICKS, HOME, HOME_PORT, connect)) == IGNORED, "cookie two windows old is refused");
    expect(transport::live_count(t) == 0, "no session before a valid connect");

    let opened = hush(t, transport::COOKIE_EPOCH_TICKS + 3, HOME, HOME_PORT, connect);
    expect(kind_of(opened) == OPENED && slot_of(opened) == 0, "cookie from the previous window opens slot 0");
    expect(t.reply.len == 13 && t.reply[0] == transport::KIND_ACCEPT && get_u64(t.reply, 1) == 7, "accept echoes nonce");
    let session = get_u32(t.reply, 9);
    expect(session == transport::session_id(t, 0) && (session & transport::SLOT_MASK) == 0, "session id carries its slot");
    expect(session >> transport::SLOT_BITS != 0, "session id carries a nonzero tag");
    expect(transport::live_count(t) == 1 && transport::is_live(t, 0), "one live session");

    let again = hush(t, transport::COOKIE_EPOCH_TICKS + 4, HOME, HOME_PORT, connect);
    expect(kind_of(again) == ANSWERED && get_u32(t.reply, 9) == session, "duplicate connect re-accepts the same session");
    expect(transport::live_count(t) == 1 && transport::slot_count(t) == 1, "duplicate connect creates nothing");

    var sink: u8[>..] = [];
    var data: u8[>..] = [];
    var body: u8[>..] = [];
    put_frame(body, EXTENSION_OPCODE, 5, 1);
    put_data(data, session, 1, 0, 2, 0, 1, 1);
    put_reliable(data, 1, body);
    expect(kind_of(feed(t, 210, HOME + 1, HOME_PORT, data, sink)) == IGNORED, "data from another address is ignored");
    expect(kind_of(feed(t, 210, HOME, HOME_PORT + 1, data, sink)) == IGNORED, "data from another port is ignored");
    transport::write_u32(data, 1, session ^ (1 << 20));
    expect(kind_of(feed(t, 210, HOME, HOME_PORT, data, sink)) == IGNORED, "data with a wrong session tag is ignored");
    transport::write_u32(data, 1, session);
    expect(sink.len == 0, "ignored data delivers nothing");
    expect(kind_of(feed(t, 210, HOME, HOME_PORT, data, sink)) == HEARD && sink == body, "data from the session address is delivered");

    var bye: u8[>..] = [];
    put_bye(bye, session);
    expect(kind_of(hush(t, 211, HOME + 1, HOME_PORT, bye)) == IGNORED, "bye from another address is ignored");
    let other_cookie = challenge(t, 212, HOME, HOME_PORT, 99);
    var reconnect: u8[>..] = [];
    put_connect(reconnect, 99, other_cookie);
    let replaced = hush(t, 212, HOME, HOME_PORT, reconnect);
    expect(kind_of(replaced) == REPLACED && slot_of(replaced) == 0, "new nonce from the same address replaces the session in place");
    let second = get_u32(t.reply, 9);
    expect(second != session && transport::live_count(t) == 1, "replacement has a fresh session id");
    expect(kind_of(hush(t, 213, HOME, HOME_PORT, bye)) == IGNORED, "bye for the replaced session id is ignored");
    bye.clear();
    put_bye(bye, second);
    let closed = hush(t, 213, HOME, HOME_PORT, bye);
    expect(kind_of(closed) == CLOSED && slot_of(closed) == 0 && t.reply.len == 0, "bye closes the session silently");
    expect(transport::live_count(t) == 0 && !transport::is_live(t, 0), "no live session after bye");
    expect(kind_of(feed(t, 214, HOME, HOME_PORT, data, sink)) == IGNORED, "data after bye is ignored");
    let slot, third = join(t, 215, HOME, HOME_PORT, 100);
    expect(slot == 0 && third != second && third != session, "slot is reused with a new id");
}

fn test_inbound() {
    var t = transport::Transport { .. };
    transport::init(t, 3, 4);
    let slot, session = join(t, 0, HOME, HOME_PORT, 1);
    var bodies: u8[>..] = [];
    var sink: u8[>..] = [];
    var data: u8[>..] = [];
    var one: u8[>..] = [];
    var two: u8[>..] = [];
    var three: u8[>..] = [];
    var four: u8[>..] = [];
    put_frame(one, EXTENSION_OPCODE, 11, 1);
    put_frame(two, EXTENSION_OPCODE, 12, 2);
    put_frame(two, EXTENSION_OPCODE, 0, 22);
    put_frame(three, EXTENSION_OPCODE, 13, 3);
    put_frame(four, EXTENSION_OPCODE, 14, 4);

    put_data(data, session, 1, 0, 4, 0, 1, 1);
    put_reliable(data, 3, three);
    expect(kind_of(feed(t, 1, HOME, HOME_PORT, data, sink)) == HEARD && sink.len == 0, "message 3 before 1 is held back");
    expect(kind_of(feed(t, 1, HOME, HOME_PORT, data, sink)) == HEARD && t.held == 1, "a held message is kept once");

    data.clear();
    put_data(data, session, 1, 0, 4, 0, 1, 1);
    put_reliable(data, 2, two);
    feed(t, 1, HOME, HOME_PORT, data, sink);
    expect(sink.len == 0 && t.held == 2, "message 2 before 1 is held back");

    data.clear();
    put_data(data, session, 1, 0, 4, 0, 1, 1);
    put_reliable(data, 1, one);
    feed(t, 2, HOME, HOME_PORT, data, sink);
    bodies.append(one);
    bodies.append(two);
    bodies.append(three);
    expect(sink == bodies, "messages 1 2 3 are delivered in order once 1 arrives");
    expect(t.held == 0 && t.sessions[slot].receive_next == 4, "held messages are released");

    feed(t, 2, HOME, HOME_PORT, data, sink);
    expect(sink == bodies, "a duplicate of message 1 is not delivered again");

    data.clear();
    put_data(data, session, 1, 0, 5, 0, 1, 3);
    put_reliable(data, 2, two);
    put_reliable(data, 3, three);
    put_reliable(data, 4, four);
    feed(t, 3, HOME, HOME_PORT, data, sink);
    bodies.append(four);
    expect(sink == bodies, "a resend carrying old and new messages delivers only the new one");

    data.clear();
    put_data(data, session, 1, 0, 5, 0, 1, 2);
    put_reliable(data, 5, one);
    expect(kind_of(feed(t, 3, HOME, HOME_PORT, data, sink)) == IGNORED && sink == bodies, "data with a truncated reliable region is ignored");
    expect(transport::is_live(t, slot), "a truncated datagram does not close the session");

    data.clear();
    put_data(data, session, 1, 0, 5, 0, 1, 0);
    var tail: u8[>..] = [];
    put_frame(tail, EXTENSION_OPCODE, 3, 9);
    data.append(tail);
    push_n(data, 0, 7);
    var unreliable: u8[>..] = [];
    let heard = transport::on_datagram(t, 3, HOME, HOME_PORT, data) { from, frames, reliable =>
        if !reliable { unreliable.append(frames); }
        true
    };
    expect(kind_of(heard) == HEARD && unreliable == tail, "unreliable frames are delivered as they are, without padding");

    data.clear();
    put_data(data, session, 1, 0, 5, 0, 1, 0);
    expect(kind_of(feed(t, 4, HOME, HOME_PORT, data, sink)) == HEARD && sink == bodies, "an empty keepalive is heard");

    data.clear();
    put_data(data, session, 1, 0, 6, 0, 1, 1);
    put_reliable(data, 5, one[..one.len - 1]);
    let garbage = feed(t, 5, HOME, HOME_PORT, data, sink);
    expect(kind_of(garbage) == CLOSED && slot_of(garbage) == slot, "a reliable message that is not whole frames closes the session");
    expect(t.reply.len == 5 && t.reply[0] == transport::KIND_BYE && get_u32(t.reply, 1) == session, "the closed client is told bye");
    expect(!transport::is_live(t, slot) && sink == bodies, "nothing is delivered from the malformed message");

    let again, fresh = join(t, 6, HOME, HOME_PORT, 2);
    data.clear();
    put_data(data, fresh, 1, 0, 2, 0, 1, 1);
    put_reliable(data, 1, one);
    let refused = transport::on_datagram(t, 6, HOME, HOME_PORT, data) { from, frames, reliable => false };
    expect(kind_of(refused) == CLOSED && t.reply.len == 5, "a block that refuses frames closes the session with bye");

    let last, newest = join(t, 7, HOME, HOME_PORT, 3);
    data.clear();
    put_data(data, newest, 1, 0, 2, 0, 1, 0);
    push_n(data, 0, 1300);
    var flood = 0;
    var verdict = HEARD;
    while verdict == HEARD && flood < 1000 {
        verdict = kind_of(feed(t, 8, HOME, HOME_PORT, data, sink));
        flood += 1;
    }
    expect(verdict == CLOSED && flood * data.len > transport::INBOUND_BYTES_PER_TICK, "more than 256 KB in one tick closes the session");
}

fn check_train(train: const u8[:], w: transport::Train&, tick: u32, session: u32, ack: u32, next: u32, rows: const u8[:], reliable: const u8[:], tick_end: const u8[:], label: const u8[:]) {
    var got_rows: u8[>..] = [];
    var got_reliable: u8[>..] = [];
    var sound = true;
    var closed = false;
    var last_sequence: u32 = 0;
    let stride = w.segment_bytes;
    sound = sound && (stride <= transport::DATAGRAM_MAX && w.segments >= 1 && w.segments <= 255);
    sound = sound && (train.len == w.total && train.len > (w.segments - 1) * stride && train.len <= w.segments * stride);
    for index in w.segments {
        guard sound else { break; }
        let datagram = train[index * stride..min((index + 1) * stride, train.len)];
        sound = sound && (datagram.len <= transport::DATAGRAM_MAX && (index == w.segments - 1 || datagram.len == stride));
        let parsed = parse(datagram);
        sound = sound && (parsed.valid && parsed.session == session && parsed.ack == ack && parsed.tick == tick && parsed.next == next);
        sound = sound && (parsed.segment == index && parsed.segments == w.segments);
        guard sound else { break; }
        each_reliable(datagram, parsed) { sequence, body =>
            sound = sound && (sequence > last_sequence && sequence < next && body.len <= transport::RELIABLE_MAX);
            sound = sound && (each_frame(body) { opcode, frame => });
            last_sequence = sequence;
            got_reliable.append(body);
        };
        sound = sound && (!closed);
        var at = parsed.tail_from;
        while at + 2 <= datagram.len {
            let length: i64 = get_u16(datagram, at);
            if length == 0 { break; }
            guard at + 2 + length <= datagram.len else {
                sound = false;
                break;
            }
            let opcode = datagram[at + 2];
            if opcode == STATE_OPCODE {
                let count: i64 = get_u16(datagram, at + 7);
                sound = sound && (!closed && count >= 1 && length == 7 + count * 13 && get_u32(datagram, at + 3) == tick);
                got_rows.append(datagram[at + 9..at + 2 + length]);
            } else if opcode == TICK_END_OPCODE {
                sound = sound && (!closed && index == w.segments - 1 && datagram[at..at + 2 + length] == tick_end);
                sound = sound && (at + 2 + length == datagram.len);
                closed = true;
            } else {
                sound = false;
            }
            at += 2 + length;
        }
        for rest in at..datagram.len { sound = sound && (datagram[rest] == 0); }
        sound = sound && (at == datagram.len || index < w.segments - 1);
    }
    expect(sound, str(label, ": segments are well formed"));
    expect(closed, str(label, ": tick end is the last frame of the last segment"));
    expect(got_rows == rows[..w.records * 13], str(label, ": every record arrives once, in order"));
    expect(got_reliable == reliable, str(label, ": reliable messages lead the snapshot"));
}

fn check_client(train: const u8[:], w: transport::Train&, session: u32, first: u32, rows: const u8[:], reliable: const u8[:], tick_end: const u8[:], order: i64, label: const u8[:]) {
    var c = Client { phase: PHASE_OPEN, session: session, receive_next: first, .. };
    let stride = w.segment_bytes;
    var random = rng { 99 + order as u64 };
    var sequence: i64[>..] = [];
    for index in w.segments { sequence.push(if order == 1 { w.segments - 1 - index } else { index }); }
    if order == 2 { shuffle(sequence, random); }
    for index in sequence {
        client_on_datagram(c, train[index * stride..min((index + 1) * stride, train.len)]);
    }
    var got_rows: u8[>..] = [];
    var got_reliable: u8[>..] = [];
    var order_holds = true;
    var stage = 0;
    var ends = 0;
    let whole = each_frame(c.stream) { opcode, frame =>
        if opcode == STATE_OPCODE {
            order_holds = order_holds && (stage <= 1);
            stage = 1;
            got_rows.append(frame[9..]);
        } else if opcode == TICK_END_OPCODE {
            order_holds = order_holds && (stage <= 1 && frame == tick_end);
            stage = 2;
            ends += 1;
        } else {
            order_holds = order_holds && (stage == 0);
            got_reliable.append(frame);
        }
    };
    expect(whole && order_holds && ends == 1, str(label, ": client stream is reliable frames, then state, then one tick end"));
    expect(got_rows == rows[..w.records * 13], str(label, ": client sees every record in order"));
    expect(c.partial_ticks == 0 && c.dropped_stale == 0 && c.dropped_gap == 0, str(label, ": client releases the tick whole"));
    expect(got_reliable == reliable && c.duplicate_reliable == 0 && c.receive_next == get_u32(train, 13), str(label, ": client takes the reliable messages once"));
}

fn test_train_layout() {
    var t = transport::Transport { .. };
    transport::init(t, 5, 6);
    let slot, session = join(t, 0, HOME, HOME_PORT, 1);
    var out: u8[>..] = [];
    push_n(out, 0xEE, OUT_BYTES);
    var rows: u8[>..] = [];
    put_rows(rows, 1000, 30000);
    var welcome: u8[>..] = [];
    put_frame(welcome, EXTENSION_OPCODE, 20, 0);
    var first_end: u8[>..] = [];
    put_tick_end(first_end, 9);
    transport::rel_append(t, slot, welcome);
    var opening = transport::train_begin(t, slot, 9, 0, first_end.len, out, 0);
    transport::train_end(opening, out, first_end);
    client_ack(t, 9, HOME, HOME_PORT, session, 2);
    let counts = [0, 1, 2, 102, 103, 104, 105, 106, 207, 208, 209, 210, 500, 1000, 4000];
    let loads = [0, 1, 2, 3, 4, 5, 6, 7];
    var tick: u32 = 10;
    var next: u32 = 2;
    var trains = 0;
    for load in loads {
        for count in counts {
            for &b in out { b = 0xEE; }
            var reliable: u8[>..] = [];
            if load == 1 { put_frame(reliable, EXTENSION_OPCODE, 37, tick); }
            if load == 2 { put_frame(reliable, EXTENSION_OPCODE, 1297, tick); }
            if load == 3 {
                put_frame(reliable, EXTENSION_OPCODE, 697, tick);
                put_frame(reliable, EXTENSION_OPCODE, 638, tick);
            }
            if load == 4 {
                put_frame(reliable, EXTENSION_OPCODE, 697, tick);
                put_frame(reliable, EXTENSION_OPCODE, 659, tick);
            }
            if load == 5 {
                for index in 3 { put_frame(reliable, EXTENSION_OPCODE, 1297, tick + index as u32); }
            }
            if load == 6 {
                for index in 40 { put_frame(reliable, EXTENSION_OPCODE, 100 + index * 9, tick + index as u32); }
            }
            if load == 7 {
                put_frame(reliable, EXTENSION_OPCODE, 697, tick);
                put_frame(reliable, EXTENSION_OPCODE, 637, tick);
            }
            if reliable.len > 0 { expect(transport::rel_append(t, slot, reliable), "reliable frames are accepted"); }
            var tick_end: u8[>..] = [];
            put_tick_end(tick_end, tick);
            let at = 64 + (trains & 31);
            var w = transport::train_begin(t, slot, tick, count, tick_end.len, out, at);
            expect(w.fits && w.records == count && w.start == at, "train fits");
            var given = 0;
            var run = 1 + (trains % 37);
            while given < count {
                let take = min(run, count - given);
                transport::train_rows(w, out, rows[given * 13..(given + take) * 13]);
                given += take;
                run = run * 3 % 211 + 1;
            }
            let total = transport::train_end(w, out, tick_end);
            let before = next;
            next += transport::unacked_messages(t, slot) as u32;
            let label = str("records ", count, " reliable load ", load);
            expect(out[at - 1] == 0xEE && out[at + total] == 0xEE, str(label, ": nothing is written outside the train"));
            let train = out[at..at + total];
            check_train(train, w, tick, session, 1, next, rows, reliable, tick_end, label);
            if load == 0 {
                let ideal = (count + 2 + 104) / 105;
                expect(w.segments == max(1, ideal), str(label, ": segment count is minimal"));
                expect(w.segments == 1 || w.segment_bytes == 1395, str(label, ": stride is 1395 without reliable data"));
            }
            if load == 0 && w.segments > 1 {
                let frames = w.segments * 21 + ((count + 104) / 105) * 9 + count * 13 + 21;
                let slack = if count % 105 == 104 { 13 } else { 0 };
                expect(total == frames + slack, str(label, ": no padding without reliable data beyond one record of slack"));
            }
            for order in 3 { check_client(train, w, session, before, rows, reliable, tick_end, order, label); }
            expect(transport::train_messages(w) == (w.segments + 39) / 40, str(label, ": message count"));
            var covered = 0;
            for index in transport::train_messages(w) {
                let from, size = transport::train_message(w, index);
                expect(from == at + covered && size > 0 && size <= 40 * w.segment_bytes && size < 65000, str(label, ": message span"));
                covered += size;
            }
            expect(covered == total, str(label, ": messages cover the train"));
            client_ack(t, tick, HOME, HOME_PORT, session, next);
            expect(transport::unacked_messages(t, slot) == 0 && transport::chunks_in_use(t) == 0, str(label, ": ack releases storage"));
            tick += 1;
            trains += 1;
        }
    }

    var tick_end: u8[>..] = [];
    put_tick_end(tick_end, tick);
    var huge = transport::train_begin(t, slot, tick, 30000, tick_end.len, out, 0);
    expect(huge.fits && huge.segments == 255 && huge.records == 105 * 254, "an oversized snapshot is clamped to 255 segments");
    transport::train_rows(huge, out, rows[..huge.records * 13]);
    let total = transport::train_end(huge, out, tick_end);
    check_train(out[..total], huge, tick, session, 1, next, rows, "", tick_end, "clamped snapshot");
    expect(transport::train_messages(huge) == 7, "a 255 segment train needs 7 messages");
    var small: u8[>..] = [];
    push_n(small, 0, 3000);
    let cramped = transport::train_begin(t, slot, tick + 1, 500, tick_end.len, small, 0);
    expect(!cramped.fits && cramped.segments == 5, "a train that does not fit reports it and writes nothing");
    var untouched = true;
    for b in small { untouched = untouched && (b == 0); }
    expect(untouched, "a train that does not fit leaves the buffer alone");
}

fn test_outbound() {
    var t = transport::Transport { .. };
    transport::init(t, 7, 8);
    let slot, session = join(t, 0, HOME, HOME_PORT, 1);
    var out: u8[>..] = [];
    push_n(out, 0, OUT_BYTES);
    var tick_end: u8[>..] = [];
    put_tick_end(tick_end, 0);
    var first: u8[>..] = [];
    put_frame(first, EXTENSION_OPCODE, 50, 1);
    var second: u8[>..] = [];
    put_frame(second, EXTENSION_OPCODE, 60, 2);

    fn snapshot(tick: u32) -> i64, u32, u32 {
        var w = transport::train_begin(t, slot, tick, 0, tick_end.len, out, 0);
        transport::train_end(w, out, tick_end);
        let parsed = parse(out[..w.total]);
        var lowest: u32 = 0;
        each_reliable(out[..w.total], parsed) { sequence, body => if lowest == 0 { lowest = sequence; } };
        return parsed.messages, lowest, parsed.next;
    }

    let none, nothing, start = snapshot(10);
    expect(none == 0 && start == 1, "an idle session sends no reliable message and next is 1");
    expect(transport::rel_append(t, slot, first[..20]) == false, "a partial frame is refused");
    transport::rel_append(t, slot, first);
    let sent, lowest, next = snapshot(11);
    expect(sent == 1 && lowest == 1 && next == 2, "frames appended this tick leave as message 1");
    for tick in 12..16 {
        let count, low, after = snapshot(tick as u32);
        expect(count == 0 && after == 2, "an unacked message is not resent before 5 ticks");
    }
    let resent, which, still = snapshot(16);
    expect(resent == 1 && which == 1 && still == 2, "an unacked message is resent after 5 ticks");
    transport::rel_append(t, slot, second);
    let pair, low, after = snapshot(17);
    expect(pair == 1 && low == 2 && after == 3, "a new message leaves alone while the old one waits");
    let both, oldest, same = snapshot(21);
    expect(both == 1 && oldest == 1, "message 1 is resent again 5 ticks after its resend");
    let later, younger, unchanged = snapshot(22);
    expect(later == 1 && younger == 2, "message 2 is resent 5 ticks after it left");
    client_ack(t, 22, HOME, HOME_PORT, session, 2);
    expect(transport::unacked_messages(t, slot) == 1, "ack 2 releases message 1 only");
    let quiet, absent, onward = snapshot(26);
    expect(quiet == 0, "an acked message is never resent");
    let lone, only, there = snapshot(27);
    expect(lone == 1 && only == 2, "the unacked message keeps being resent");
    client_ack(t, 27, HOME, HOME_PORT, session, 99);
    expect(transport::unacked_messages(t, slot) == 0 && transport::chunks_in_use(t) == 0, "an ack beyond what was sent releases everything and no more");
    let calm, gone, level = snapshot(40);
    expect(calm == 0 && level == 3, "nothing is resent once all is acked");

    var big: u8[>..] = [];
    for index in 20 { put_frame(big, EXTENSION_OPCODE, 297, index as u32); }
    expect(transport::rel_append(t, slot, big), "6000 bytes of frames are accepted");
    var w = transport::train_begin(t, slot, 41, 0, tick_end.len, out, 0);
    transport::train_end(w, out, tick_end);
    var sizes: i64[>..] = [];
    var joined: u8[>..] = [];
    for index in w.segments {
        let datagram = out[index * w.segment_bytes..min((index + 1) * w.segment_bytes, w.total)];
        each_reliable(datagram, parse(datagram)) { sequence, body =>
            sizes.push(body.len);
            joined.append(body);
        };
    }
    expect(sizes.len == 5 && sizes[0] == 1200 && sizes[4] == 1200 && joined == big, "frames beyond 1300 bytes split into whole-frame messages");
    expect(w.segments == 5 && transport::unacked_messages(t, slot) == 5, "five messages take five segments");
    w = transport::train_begin(t, slot, 46, 0, tick_end.len, out, 0);
    transport::train_end(w, out, tick_end);
    var resent_bytes = 0;
    var resent_count = 0;
    for index in w.segments {
        let datagram = out[index * w.segment_bytes..min((index + 1) * w.segment_bytes, w.total)];
        each_reliable(datagram, parse(datagram)) { sequence, body =>
            resent_bytes += 6 + body.len;
            resent_count += 1;
        };
    }
    expect(resent_count == 2 && resent_bytes <= transport::RESEND_BYTES_PER_TICK, "resends are capped per tick");
    w = transport::train_begin(t, slot, 47, 0, tick_end.len, out, 0);
    transport::train_end(w, out, tick_end);
    let parsed = parse(out[..w.total]);
    var third: u32 = 0;
    each_reliable(out[..min(w.total, w.segment_bytes)], parsed) { sequence, body => if third == 0 { third = sequence; } };
    expect(third == 5, "the cap rolls on to the next oldest messages on the next tick");
    client_ack(t, 47, HOME, HOME_PORT, session, 8);

    var oversized: u8[>..] = [];
    put_frame(oversized, EXTENSION_OPCODE, 1298, 1);
    expect(!transport::rel_append(t, slot, oversized), "a frame larger than 1300 bytes is refused");
    var filled = 0;
    var accepted = true;
    while accepted && filled < 1000 {
        accepted = transport::rel_append(t, slot, first);
        if accepted {
            let count, lowest_now, after_now = snapshot(100 + filled as u32);
            filled += 1;
        }
    }
    expect(!accepted && filled == transport::RELIABLE_WINDOW, "a session with a full window of unacked messages refuses more");
    let farewell, closed = transport::close(t, slot);
    expect(closed && farewell.address == HOME && farewell.port == HOME_PORT && farewell.datagram[0] == transport::KIND_BYE, "close hands back a bye for the peer");
    expect(get_u32(farewell.datagram, 1) == session && transport::chunks_in_use(t) == 0, "close releases reliable storage");
    let twice, repeated = transport::close(t, slot);
    expect(!repeated, "closing twice is harmless");
}

fn test_timeout() {
    var t = transport::Transport { .. };
    transport::init(t, 9, 10);
    let quiet, quiet_session = join(t, 0, HOME, HOME_PORT, 1);
    let chatty, chatty_session = join(t, 0, HOME + 1, HOME_PORT, 2);
    var closed: i64[>..] = [];
    var farewells = 0;
    for tick in 1..150 {
        if tick % 20 == 0 { client_ack(t, tick as u32, HOME + 1, HOME_PORT, chatty_session, 1); }
        transport::expire(t, tick as u32) { slot, farewell =>
            closed.push(tick);
            closed.push(slot);
            if farewell.address == HOME && get_u32(farewell.datagram, 1) == quiet_session { farewells += 1; }
        };
    }
    expect(closed.len == 2 && closed[0] == 101 && closed[1] == quiet, "a session silent for more than 5 seconds is closed");
    expect(farewells == 1, "the timed out session gets a bye");
    expect(transport::is_live(t, chatty) && transport::live_count(t) == 1, "a session sending keepalives stays");
    var seen: i64[>..] = [];
    transport::each_session(t) { slot => seen.push(slot); };
    expect(seen.len == 1 && seen[0] == chatty, "iteration visits live sessions only");
    expect(!transport::timed_out(t, chatty, 240) && transport::timed_out(t, chatty, 241), "timeout is 100 ticks of silence");
}

fn test_capacity() {
    var t = transport::Transport { .. };
    transport::init(t, 11, 12);
    var opened = 0;
    var distinct = true;
    var previous: u32 = 0;
    for index in transport::SESSION_CAPACITY {
        let slot, session = join(t, 0, 0x0B000000 + (index / 7) as u32, (1000 + index % 7) as u16, index as u64);
        if slot == index { opened += 1; }
        distinct = distinct && (session != previous);
        previous = session;
    }
    expect(opened == transport::SESSION_CAPACITY && distinct, "16384 sessions open in dense slots");
    let overflow, none = join(t, 0, 0x0C000000, 1, 1);
    expect(overflow == -1 && transport::live_count(t) == transport::SESSION_CAPACITY, "a session beyond capacity is refused");
    for index in transport::SESSION_CAPACITY {
        if index % 3 == 0 { transport::close(t, index); }
    }
    var found = 0;
    var missing = 0;
    for index in transport::SESSION_CAPACITY {
        let slot = transport::address_find(t, 0x0B000000 + (index / 7) as u32, (1000 + index % 7) as u16);
        if index % 3 == 0 {
            if slot < 0 { missing += 1; }
        } else if slot == index {
            found += 1;
        }
    }
    expect(found + missing == transport::SESSION_CAPACITY, "address lookup survives removals");
    let reused, fresh = join(t, 0, 0x0C000000, 1, 1);
    expect(reused >= 0 && reused % 3 == 0 && transport::is_live(t, reused), "a freed slot is reused");
}

root struct Wire {
    bytes: u8[>..] = [],
    from: i64[>..] = [],
    size: i64[>..] = [],
    order: i64[>..] = [],
}

fn wire_add(wire: Wire&, datagram: const u8[:]) {
    wire.order.push(wire.from.len);
    wire.from.push(wire.bytes.len);
    wire.size.push(datagram.len);
    wire.bytes.append(datagram);
}

fn wire_clear(wire: Wire&) {
    wire.bytes.clear();
    wire.from.clear();
    wire.size.clear();
    wire.order.clear();
}

fn test_link(loss: f64, rough: bool, label: const u8[:]) {
    var t = transport::Transport { .. };
    transport::init(t, 13, 14);
    var c = Client { nonce: 0xABCDEF, .. };
    var random = rng { 12345 };
    var up = Wire { .. };
    var down = Wire { .. };
    var out: u8[>..] = [];
    push_n(out, 0, OUT_BYTES);
    var rows: u8[>..] = [];
    put_rows(rows, 1, 400);
    var client_sent: u8[>..] = [];
    var server_got: u8[>..] = [];
    var server_sent: u8[>..] = [];
    var slot = -1;
    var now = 0;
    var tick: u32 = 0;
    var marks: u32 = 0;
    var snapshots = 0;
    var closed = false;
    let ticks = 900;
    let calm_from = 800;
    for step in ticks {
        let calm = step >= calm_from || !rough;
        let drop_chance = if calm { 0.0 } else { loss };
        if c.phase == PHASE_OPEN && step < calm_from && random.rand_int(3) == 0 {
            var frames: u8[>..] = [];
            for index in 1 + random.rand_int(3) {
                marks += 1;
                put_frame(frames, EXTENSION_OPCODE, 4 + random.rand_int(60), marks);
            }
            client_sent.append(frames);
            client_queue(c, frames);
        }
        for moment in 5 {
            client_poll(c, now + moment * 10) { datagram =>
                if random.rand_flt() >= drop_chance {
                    wire_add(up, datagram);
                    if !calm && random.rand_int(10) == 0 { wire_add(up, datagram); }
                }
            };
        }
        if !calm { shuffle(up.order, random); }
        for index in up.order {
            let datagram = up.bytes[up.from[index]..up.from[index] + up.size[index]];
            let received = feed(t, tick, HOME, HOME_PORT, datagram, server_got);
            if kind_of(received) == OPENED {
                slot = slot_of(received);
                var welcome: u8[>..] = [];
                marks += 1;
                put_frame(welcome, EXTENSION_OPCODE, 24, marks);
                server_sent.append(welcome);
                transport::rel_append(t, slot, welcome);
            }
            if kind_of(received) == CLOSED { closed = true; }
            if t.reply.len > 0 && random.rand_flt() >= drop_chance { wire_add(down, t.reply); }
        }
        wire_clear(up);
        if slot >= 0 && transport::is_live(t, slot) {
            if step < calm_from && random.rand_int(2) == 0 {
                var frames: u8[>..] = [];
                for index in 1 + random.rand_int(4) {
                    marks += 1;
                    put_frame(frames, EXTENSION_OPCODE, 4 + random.rand_int(if random.rand_int(8) == 0 { 900 } else { 80 }), marks);
                }
                server_sent.append(frames);
                if !transport::rel_append(t, slot, frames) { closed = true; }
            }
            let records = random.rand_int(300);
            var tick_end: u8[>..] = [];
            put_tick_end(tick_end, tick);
            var w = transport::train_begin(t, slot, tick, records, tick_end.len, out, 0);
            transport::train_rows(w, out, rows[..records * 13]);
            let total = transport::train_end(w, out, tick_end);
            snapshots += 1;
            for index in w.segments {
                let datagram = out[index * w.segment_bytes..min((index + 1) * w.segment_bytes, total)];
                if random.rand_flt() >= drop_chance {
                    wire_add(down, datagram);
                    if !calm && random.rand_int(10) == 0 { wire_add(down, datagram); }
                }
            }
        }
        if !calm && random.rand_int(4) == 0 { shuffle(down.order, random); }
        for index in down.order {
            client_on_datagram(c, down.bytes[down.from[index]..down.from[index] + down.size[index]]);
        }
        wire_clear(down);
        now += 50;
        tick += 1;
    }
    var client_reliable: u8[>..] = [];
    var tick_ends = 0;
    var rising = true;
    var last_end: u32 = 0;
    let whole = each_frame(c.stream) { opcode, frame =>
        if opcode == TICK_END_OPCODE {
            let ended = get_u32(frame, 3);
            rising = rising && (tick_ends == 0 || ended > last_end);
            last_end = ended;
            tick_ends += 1;
        } else if opcode != STATE_OPCODE {
            client_reliable.append(frame);
        }
    };
    expect(c.phase == PHASE_OPEN && slot >= 0 && !closed && transport::is_live(t, slot), str(label, ": the session survives"));
    expect(client_sent.len > 0 && server_got == client_sent, str(label, ": client frames reach the game once, in order"));
    expect(server_sent.len > 0 && client_reliable == server_sent, str(label, ": server frames reach the client once, in order"));
    expect(whole && rising && tick_ends > 0, str(label, ": the client stream is whole frames with rising tick ends"));
    expect(transport::unacked_messages(t, slot) == 0 && transport::chunks_in_use(t) == 0 && t.held == 0, str(label, ": nothing is left unacked or held"));
    if !rough {
        expect(tick_ends == snapshots && c.duplicate_reliable == 0 && c.partial_ticks == 0 && c.dropped_stale == 0 && c.dropped_gap == 0,
               str(label, ": every snapshot arrives whole and nothing is resent"));
    }
    print(label, ": ", snapshots, " snapshots, ", tick_ends, " tick ends seen, ", client_sent.len, " bytes up, ", server_sent.len,
          " bytes down, client duplicates ", c.duplicate_reliable, ", partial ", c.partial_ticks, ", stale ", c.dropped_stale, ", gap ", c.dropped_gap);
}

fn measure(records: i64, run: i64, rounds: i64, spread: i64, label: const u8[:]) {
    var t = transport::Transport { .. };
    transport::init(t, 15, 16);
    let slot, session = join(t, 0, HOME, HOME_PORT, 1);
    var out: u8[>..] = [];
    push_n(out, 0, spread + transport::TRAIN_BYTES_MAX);
    var rows: u8[>..] = [];
    put_rows(rows, 1, 40000);
    var tick_end: u8[>..] = [];
    put_tick_end(tick_end, 1);
    var bytes = 0;
    var at = 0;
    var source = 0;
    let begun = clock_ns();
    for round in rounds {
        var w = transport::train_begin(t, slot, round as u32, records, tick_end.len, out, at);
        var given = 0;
        while given < records {
            let take = min(run, records - given);
            transport::train_rows(w, out, rows[(source + given) * 13..(source + given + take) * 13]);
            given += take;
        }
        let total = transport::train_end(w, out, tick_end);
        bytes += total;
        at += total;
        if at >= spread { at = 0; }
        source += records;
        if source + records > 40000 { source = 0; }
    }
    let elapsed = clock_ns() - begun;
    print("throughput ", label, ": ", records, " records in runs of ", run, ", ", rounds, " trains, ", bytes, " bytes in ", elapsed / 1000, " us = ",
          (elapsed as f64 / rounds), " ns per train, ",
          (bytes as f64 / elapsed), " GB/s");
}

fn hex_of(out: u8[>..]&, bytes: const u8[:]) {
    let digits = "0123456789abcdef";
    for b in bytes {
        out.push(digits[b >> 4]);
        out.push(digits[b & 15]);
    }
}

fn hex_digit(c: u8) -> u8 { if c >= 'a' { c - 'a' + 10 } else { c - '0' } }

fn unhex(text: const u8[:], out: u8[>..]&) {
    var at = 0;
    while at + 2 <= text.len {
        out.push((hex_digit(text[at]) << 4) | hex_digit(text[at + 1]));
        at += 2;
    }
}

fn number(text: const u8[:]) -> i64 {
    let value, parsed = parse_int(text);
    return if parsed { value } else { 0 };
}

fn serve() {
    var t = transport::Transport { .. };
    transport::init(t, random_seed(), random_seed());
    var out: u8[>..] = [];
    push_n(out, 0, OUT_BYTES);
    var line: u8[>..] = [];
    loop {
        line.clear();
        guard read_line(line) else { break; }
        let fields = split(line, ' ');
        guard fields.len > 0 && fields[0].len > 0 else { continue; }
        var reply: u8[>..] = [];
        let verb = fields[0][0];
        if verb == 'D' {
            var datagram: u8[>..] = [];
            unhex(fields[4], datagram);
            let received = transport::on_datagram(t, number(fields[1]) as u32, number(fields[2]) as u32, number(fields[3]) as u16, datagram) { slot, frames, reliable =>
                format(reply, "F ", slot, " ", if reliable { 1 } else { 0 }, " ");
                hex_of(reply, frames);
                reply.push('\n');
                true
            };
            format(reply, "E ", kind_of(received), " ", slot_of(received), "\n");
            if t.reply.len > 0 {
                reply.append("R ");
                hex_of(reply, t.reply);
                reply.push('\n');
            }
        } else if verb == 'A' {
            var frames: u8[>..] = [];
            unhex(fields[2], frames);
            format(reply, "A ", if transport::rel_append(t, number(fields[1]), frames) { 1 } else { 0 }, "\n");
        } else if verb == 'T' {
            let tick = number(fields[2]) as u32;
            let records = number(fields[3]);
            var rows: u8[>..] = [];
            put_rows(rows, number(fields[4]) as u32, records);
            var tick_end: u8[>..] = [];
            put_tick_end(tick_end, tick);
            var w = transport::train_begin(t, number(fields[1]), tick, records, tick_end.len, out, 0);
            transport::train_rows(w, out, rows[..w.records * 13]);
            let total = transport::train_end(w, out, tick_end);
            for index in w.segments {
                reply.append("S ");
                hex_of(reply, out[index * w.segment_bytes..min((index + 1) * w.segment_bytes, total)]);
                reply.push('\n');
            }
        } else if verb == 'X' {
            transport::expire(t, number(fields[1]) as u32) { slot, farewell =>
                format(reply, "C ", slot, " ");
                hex_of(reply, farewell.datagram);
                reply.push('\n');
            };
        } else if verb == 'U' {
            let slot = number(fields[1]);
            let unacked = if transport::is_live(t, slot) { transport::unacked_messages(t, slot) } else { 0 };
            format(reply, "U ", unacked, " ", transport::chunks_in_use(t), " ", transport::live_count(t), "\n");
        } else if verb == 'Q' {
            break;
        }
        reply.append(".\n");
        write_stdout(reply);
        flush_stdout();
    }
}

fn main() {
    let arguments = args();
    if arguments.len > 1 && arguments[1] == "serve" {
        serve();
        return;
    }
    if arguments.len > 1 && arguments[1] == "bench" {
        measure(500, 500, 200000, 1 << 16, "one run, hot buffer");
        measure(500, 25, 200000, 1 << 16, "runs of 25, hot buffer");
        measure(500, 25, 100000, 1 << 26, "runs of 25, 64 MB buffer");
        measure(500, 5, 100000, 1 << 26, "runs of 5, 64 MB buffer");
        measure(200, 25, 200000, 1 << 26, "runs of 25, 64 MB buffer");
        measure(4000, 50, 20000, 1 << 26, "runs of 50, 64 MB buffer");
        return;
    }
    test_keyed_hash();
    test_handshake();
    test_inbound();
    test_outbound();
    test_train_layout();
    test_timeout();
    test_capacity();
    test_link(0.0, false, "clean link");
    test_link(0.0, true, "reordering and duplication");
    test_link(0.05, true, "5% loss with reordering and duplication");
    test_link(0.25, true, "25% loss with reordering and duplication");
    measure(500, 25, 50000, 1 << 26, "runs of 25, 64 MB buffer");
    print(checks - failures, " of ", checks, " checks passed");
    if failures > 0 { exit(1); }
}
