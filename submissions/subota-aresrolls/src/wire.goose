namespace wire;
import std;
import binary;

let OP_HELLO = 0x01;
let OP_MOVE = 0x02;
let OP_USE = 0x03;
let OP_LAYER = 0x04;

let OP_WELCOME = 0x81;
let OP_STATE = 0x82;
let OP_LEAVE = 0x83;
let OP_INFO = 0x84;
let OP_RESULT = 0x85;
let OP_HOTSPOT = 0x86;
let OP_TICK_END = 0x87;
let OP_REJECT = 0x88;

let EXTENSION_FIRST = 0xA0;
let EXTENSION_LAST = 0xFF;

let REJECT_USE_TOO_SOON = 15;
let REJECT_LAYER_NOT_ALLOWED = 16;
let REJECT_LAYER_LOCKED = 17;

let LENGTH_PREFIX_SIZE = 2;
let FRAME_HEADER_SIZE = 3;
let FRAME_LENGTH_MAX = 65535;
let NAME_MAX = 16;
let TEXT_MAX = 255;

let WELCOME_FIXED_SIZE = 20;
let INFO_FIXED_SIZE = 8;
let STATE_HEADER_SIZE = 9;
let STATE_RECORD_SIZE = 13;
let STATE_RECORDS_MAX = 5040;
let LEAVE_HEADER_SIZE = 9;
let LEAVE_ID_SIZE = 4;
let LEAVE_IDS_MAX = 16382;
let RESULT_FRAME_SIZE = 17;
let HOTSPOT_FRAME_SIZE = 19;
let TICK_END_FRAME_SIZE = 21;
let REJECT_FRAME_SIZE = 5;

let HELLO_FIXED_SIZE = 4;
let MOVE_FRAME_SIZE = 15;
let USE_FRAME_SIZE = 7;
let LAYER_FRAME_SIZE = 8;

inline fn get_u8(data: const u8[:], at: i64) -> u8 { data[at] }
inline fn get_u16(data: const u8[:], at: i64) -> u16 { data[at] | (data[at + 1] as u16 << 8) }
inline fn get_u32(data: const u8[:], at: i64) -> u32 {
    data[at] | (data[at + 1] as u32 << 8) | (data[at + 2] as u32 << 16) | (data[at + 3] as u32 << 24)
}
inline fn get_u64(data: const u8[:], at: i64) -> u64 { get_u32(data, at) | (get_u32(data, at + 4) as u64 << 32) }
inline fn get_f32(data: const u8[:], at: i64) -> f32 { binary::f32_of_bits(get_u32(data, at)) }

inline fn put_u8(out: u8[:], at: i64, value: u8) -> i64 {
    out[at] = value;
    return at + 1;
}
inline fn put_u16(out: u8[:], at: i64, value: u16) -> i64 {
    out[at] = value as! u8;
    out[at + 1] = (value >> 8) as! u8;
    return at + 2;
}
inline fn put_u32(out: u8[:], at: i64, value: u32) -> i64 {
    out[at] = value as! u8;
    out[at + 1] = (value >> 8) as! u8;
    out[at + 2] = (value >> 16) as! u8;
    out[at + 3] = (value >> 24) as! u8;
    return at + 4;
}
inline fn put_u64(out: u8[:], at: i64, value: u64) -> i64 {
    put_u32(out, at, value as! u32);
    return put_u32(out, at + 4, (value >> 32) as! u32);
}
inline fn put_f32(out: u8[:], at: i64, value: f32) -> i64 { put_u32(out, at, binary::bits_of_f32(value)) }

fn push_u8(out: u8[>..]&, value: u8) { out.push(value); }
fn push_u16(out: u8[>..]&, value: u16) {
    out.push(value as! u8);
    out.push((value >> 8) as! u8);
}
fn push_u32(out: u8[>..]&, value: u32) {
    out.push(value as! u8);
    out.push((value >> 8) as! u8);
    out.push((value >> 16) as! u8);
    out.push((value >> 24) as! u8);
}
fn push_u64(out: u8[>..]&, value: u64) {
    push_u32(out, value as! u32);
    push_u32(out, (value >> 32) as! u32);
}
fn push_f32(out: u8[>..]&, value: f32) { push_u32(out, binary::bits_of_f32(value)); }

fn welcome_frame_size(name: const u8[:]) -> i64 { WELCOME_FIXED_SIZE + name.len }
fn info_frame_size(name: const u8[:]) -> i64 { INFO_FIXED_SIZE + name.len }
fn state_frame_size(count: i64) -> i64 { STATE_HEADER_SIZE + count * STATE_RECORD_SIZE }
fn leave_frame_size(count: i64) -> i64 { LEAVE_HEADER_SIZE + count * LEAVE_ID_SIZE }
fn extension_frame_size(payload_size: i64) -> i64 { FRAME_HEADER_SIZE + payload_size }

fn write_frame_header(out: u8[:], at: i64, opcode: u8, payload_size: i64) -> i64 {
    assert(payload_size >= 0 && payload_size < FRAME_LENGTH_MAX);
    let room = out[at..at + FRAME_HEADER_SIZE];
    put_u16(room, 0, (payload_size + 1) as! u16);
    put_u8(room, 2, opcode);
    return at + FRAME_HEADER_SIZE;
}

fn write_text(out: u8[:], at: i64, text: const u8[:]) -> i64 {
    assert(text.len <= TEXT_MAX);
    let room = out[at..at + 1 + text.len];
    room[0] = text.len as! u8;
    room[1..].move_from(text);
    return at + 1 + text.len;
}

fn write_welcome(out: u8[:], at: i64, id: u32, tick: u32, x: f32, y: f32, name: const u8[:]) -> i64 {
    assert(name.len <= TEXT_MAX);
    let room = out[at..at + WELCOME_FIXED_SIZE];
    put_u16(room, 0, (WELCOME_FIXED_SIZE - LENGTH_PREFIX_SIZE + name.len) as! u16);
    put_u8(room, 2, OP_WELCOME);
    put_u32(room, 3, id);
    put_u32(room, 7, tick);
    put_f32(room, 11, x);
    put_f32(room, 15, y);
    room[19] = name.len as! u8;
    out[at + WELCOME_FIXED_SIZE..at + WELCOME_FIXED_SIZE + name.len].move_from(name);
    return at + WELCOME_FIXED_SIZE + name.len;
}

fn write_state_header(out: u8[:], at: i64, tick: u32, count: i64) -> i64 {
    assert(count >= 0 && count <= STATE_RECORDS_MAX);
    let room = out[at..at + STATE_HEADER_SIZE];
    put_u16(room, 0, (STATE_HEADER_SIZE - LENGTH_PREFIX_SIZE + count * STATE_RECORD_SIZE) as! u16);
    put_u8(room, 2, OP_STATE);
    put_u32(room, 3, tick);
    put_u16(room, 7, count as! u16);
    return at + STATE_HEADER_SIZE;
}

fn write_state_record(out: u8[:], at: i64, id: u32, x: f32, y: f32, flags: u8) -> i64 {
    let room = out[at..at + STATE_RECORD_SIZE];
    put_u32(room, 0, id);
    put_f32(room, 4, x);
    put_f32(room, 8, y);
    put_u8(room, 12, flags);
    return at + STATE_RECORD_SIZE;
}

fn copy_state_records(out: u8[:], at: i64, records: const u8[:]) -> i64 {
    out[at..at + records.len].move_from(records);
    return at + records.len;
}

fn write_leave_header(out: u8[:], at: i64, tick: u32, count: i64) -> i64 {
    assert(count >= 0 && count <= LEAVE_IDS_MAX);
    let room = out[at..at + LEAVE_HEADER_SIZE];
    put_u16(room, 0, (LEAVE_HEADER_SIZE - LENGTH_PREFIX_SIZE + count * LEAVE_ID_SIZE) as! u16);
    put_u8(room, 2, OP_LEAVE);
    put_u32(room, 3, tick);
    put_u16(room, 7, count as! u16);
    return at + LEAVE_HEADER_SIZE;
}

fn write_leave_id(out: u8[:], at: i64, id: u32) -> i64 {
    let room = out[at..at + LEAVE_ID_SIZE];
    put_u32(room, 0, id);
    return at + LEAVE_ID_SIZE;
}

fn write_info(out: u8[:], at: i64, id: u32, name: const u8[:]) -> i64 {
    assert(name.len <= TEXT_MAX);
    let room = out[at..at + INFO_FIXED_SIZE];
    put_u16(room, 0, (INFO_FIXED_SIZE - LENGTH_PREFIX_SIZE + name.len) as! u16);
    put_u8(room, 2, OP_INFO);
    put_u32(room, 3, id);
    room[7] = name.len as! u8;
    out[at + INFO_FIXED_SIZE..at + INFO_FIXED_SIZE + name.len].move_from(name);
    return at + INFO_FIXED_SIZE + name.len;
}

fn write_result(out: u8[:], at: i64, seq: u32, outcome: u16, balance: u64) -> i64 {
    let room = out[at..at + RESULT_FRAME_SIZE];
    put_u16(room, 0, RESULT_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_RESULT);
    put_u32(room, 3, seq);
    put_u16(room, 7, outcome);
    put_u64(room, 9, balance);
    return at + RESULT_FRAME_SIZE;
}

fn write_hotspot(out: u8[:], at: i64, tick: u32, x: f32, y: f32, radius: f32) -> i64 {
    let room = out[at..at + HOTSPOT_FRAME_SIZE];
    put_u16(room, 0, HOTSPOT_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_HOTSPOT);
    put_u32(room, 3, tick);
    put_f32(room, 7, x);
    put_f32(room, 11, y);
    put_f32(room, 15, radius);
    return at + HOTSPOT_FRAME_SIZE;
}

fn write_tick_end(out: u8[:], at: i64, tick: u32, last_move_seq: u32, x: f32, y: f32, flags: u8, layer: u8) -> i64 {
    let room = out[at..at + TICK_END_FRAME_SIZE];
    put_u16(room, 0, TICK_END_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_TICK_END);
    put_u32(room, 3, tick);
    put_u32(room, 7, last_move_seq);
    put_f32(room, 11, x);
    put_f32(room, 15, y);
    put_u8(room, 19, flags);
    put_u8(room, 20, layer);
    return at + TICK_END_FRAME_SIZE;
}

fn write_reject(out: u8[:], at: i64, opcode: u8, reason: u8) -> i64 {
    let room = out[at..at + REJECT_FRAME_SIZE];
    put_u16(room, 0, REJECT_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_REJECT);
    put_u8(room, 3, opcode);
    put_u8(room, 4, reason);
    return at + REJECT_FRAME_SIZE;
}

fn write_hello(out: u8[:], at: i64, name: const u8[:]) -> i64 {
    assert(name.len <= TEXT_MAX);
    let room = out[at..at + HELLO_FIXED_SIZE];
    put_u16(room, 0, (HELLO_FIXED_SIZE - LENGTH_PREFIX_SIZE + name.len) as! u16);
    put_u8(room, 2, OP_HELLO);
    room[3] = name.len as! u8;
    out[at + HELLO_FIXED_SIZE..at + HELLO_FIXED_SIZE + name.len].move_from(name);
    return at + HELLO_FIXED_SIZE + name.len;
}

fn write_move(out: u8[:], at: i64, seq: u32, dx: f32, dy: f32) -> i64 {
    let room = out[at..at + MOVE_FRAME_SIZE];
    put_u16(room, 0, MOVE_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_MOVE);
    put_u32(room, 3, seq);
    put_f32(room, 7, dx);
    put_f32(room, 11, dy);
    return at + MOVE_FRAME_SIZE;
}

fn write_use(out: u8[:], at: i64, seq: u32) -> i64 {
    let room = out[at..at + USE_FRAME_SIZE];
    put_u16(room, 0, USE_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_USE);
    put_u32(room, 3, seq);
    return at + USE_FRAME_SIZE;
}

fn write_layer(out: u8[:], at: i64, seq: u32, layer: u8) -> i64 {
    let room = out[at..at + LAYER_FRAME_SIZE];
    put_u16(room, 0, LAYER_FRAME_SIZE - LENGTH_PREFIX_SIZE);
    put_u8(room, 2, OP_LAYER);
    put_u32(room, 3, seq);
    put_u8(room, 7, layer);
    return at + LAYER_FRAME_SIZE;
}

fn grow(out: u8[>..]&, size: i64) -> i64 {
    let at = out.len;
    for filler in size { out.push(0); }
    return at;
}

fn append_frame_header(out: u8[>..]&, opcode: u8, payload_size: i64) {
    let at = grow(out, FRAME_HEADER_SIZE);
    write_frame_header(out, at, opcode, payload_size);
}
fn append_welcome(out: u8[>..]&, id: u32, tick: u32, x: f32, y: f32, name: const u8[:]) {
    let at = grow(out, welcome_frame_size(name));
    write_welcome(out, at, id, tick, x, y, name);
}
fn append_state_header(out: u8[>..]&, tick: u32, count: i64) {
    let at = grow(out, STATE_HEADER_SIZE);
    write_state_header(out, at, tick, count);
}
fn append_state_record(out: u8[>..]&, id: u32, x: f32, y: f32, flags: u8) {
    let at = grow(out, STATE_RECORD_SIZE);
    write_state_record(out, at, id, x, y, flags);
}
fn append_leave_header(out: u8[>..]&, tick: u32, count: i64) {
    let at = grow(out, LEAVE_HEADER_SIZE);
    write_leave_header(out, at, tick, count);
}
fn append_leave_id(out: u8[>..]&, id: u32) { push_u32(out, id); }
fn append_info(out: u8[>..]&, id: u32, name: const u8[:]) {
    let at = grow(out, info_frame_size(name));
    write_info(out, at, id, name);
}
fn append_result(out: u8[>..]&, seq: u32, outcome: u16, balance: u64) {
    let at = grow(out, RESULT_FRAME_SIZE);
    write_result(out, at, seq, outcome, balance);
}
fn append_hotspot(out: u8[>..]&, tick: u32, x: f32, y: f32, radius: f32) {
    let at = grow(out, HOTSPOT_FRAME_SIZE);
    write_hotspot(out, at, tick, x, y, radius);
}
fn append_tick_end(out: u8[>..]&, tick: u32, last_move_seq: u32, x: f32, y: f32, flags: u8, layer: u8) {
    let at = grow(out, TICK_END_FRAME_SIZE);
    write_tick_end(out, at, tick, last_move_seq, x, y, flags, layer);
}
fn append_reject(out: u8[>..]&, opcode: u8, reason: u8) {
    let at = grow(out, REJECT_FRAME_SIZE);
    write_reject(out, at, opcode, reason);
}
fn append_hello(out: u8[>..]&, name: const u8[:]) {
    let at = grow(out, HELLO_FIXED_SIZE + name.len);
    write_hello(out, at, name);
}
fn append_move(out: u8[>..]&, seq: u32, dx: f32, dy: f32) {
    let at = grow(out, MOVE_FRAME_SIZE);
    write_move(out, at, seq, dx, dy);
}
fn append_use(out: u8[>..]&, seq: u32) {
    let at = grow(out, USE_FRAME_SIZE);
    write_use(out, at, seq);
}
fn append_layer(out: u8[>..]&, seq: u32, layer: u8) {
    let at = grow(out, LAYER_FRAME_SIZE);
    write_layer(out, at, seq, layer);
}

fn continuation_count(text: const u8[:], at: i64, low: u8, high: u8, more: i64) -> bool {
    guard at >= 0 && at + 1 + more <= text.len else { return false; }
    guard text[at] >= low && text[at] <= high else { return false; }
    for k in 1..1 + more {
        guard text[at + k] >= 0x80 && text[at + k] <= 0xBF else { return false; }
    }
    return true;
}

fn valid_utf8(text: const u8[:]) -> bool {
    var at = 0;
    while at < text.len {
        let lead = text[at];
        let width = match lead {
            0x00..0x80 => 1,
            0xC2..0xE0 => if continuation_count(text, at + 1, 0x80, 0xBF, 0) { 2 } else { 0 },
            0xE0 => if continuation_count(text, at + 1, 0xA0, 0xBF, 1) { 3 } else { 0 },
            0xED => if continuation_count(text, at + 1, 0x80, 0x9F, 1) { 3 } else { 0 },
            0xE1..0xF0 => if continuation_count(text, at + 1, 0x80, 0xBF, 1) { 3 } else { 0 },
            0xF0 => if continuation_count(text, at + 1, 0x90, 0xBF, 2) { 4 } else { 0 },
            0xF1..0xF4 => if continuation_count(text, at + 1, 0x80, 0xBF, 2) { 4 } else { 0 },
            0xF4 => if continuation_count(text, at + 1, 0x80, 0x8F, 2) { 4 } else { 0 },
            _ => 0,
        };
        guard width > 0 else { return false; }
        at += width;
    }
    return true;
}

enum ClientFrame {
    Hello { name: const u8[:] },
    Move { seq: u32, dx: f32, dy: f32 },
    Use { seq: u32 },
    Layer { seq: u32, layer: u8 },
    Extension { opcode: u8, payload: const u8[:] },
    Malformed,
}

fn finite_bits(bits: u32) -> bool { bits & 0x7F800000 != 0x7F800000 }

fn parse_client_frame(data: const u8[:], at: i64) -> ClientFrame, i64 {
    guard at >= 0 && at + FRAME_HEADER_SIZE <= data.len else { return ClientFrame.Malformed, at; }
    let header = data[at..at + FRAME_HEADER_SIZE];
    let length = get_u16(header, 0) as i64;
    let opcode = header[2];
    let payload_at = at + FRAME_HEADER_SIZE;
    let end = at + LENGTH_PREFIX_SIZE + length;
    guard length >= 1 && end <= data.len else { return ClientFrame.Malformed, at; }
    let payload_size = end - payload_at;
    if opcode >= EXTENSION_FIRST {
        return ClientFrame.Extension { opcode: opcode, payload: data[payload_at..end] }, end;
    }
    match opcode {
        OP_HELLO => {
            guard payload_size >= 1 && payload_size == 1 + data[payload_at] else { return ClientFrame.Malformed, at; }
            let name = data[payload_at + 1..end];
            guard valid_utf8(name) else { return ClientFrame.Malformed, at; }
            return ClientFrame.Hello { name: name }, end;
        },
        OP_MOVE => {
            guard payload_size == MOVE_FRAME_SIZE - FRAME_HEADER_SIZE else { return ClientFrame.Malformed, at; }
            let body = data[payload_at..payload_at + MOVE_FRAME_SIZE - FRAME_HEADER_SIZE];
            let dx_bits = get_u32(body, 4);
            let dy_bits = get_u32(body, 8);
            guard finite_bits(dx_bits) && finite_bits(dy_bits) else { return ClientFrame.Malformed, at; }
            return ClientFrame.Move {
                seq: get_u32(body, 0),
                dx: binary::f32_of_bits(dx_bits),
                dy: binary::f32_of_bits(dy_bits),
            }, end;
        },
        OP_USE => {
            guard payload_size == USE_FRAME_SIZE - FRAME_HEADER_SIZE else { return ClientFrame.Malformed, at; }
            let body = data[payload_at..payload_at + USE_FRAME_SIZE - FRAME_HEADER_SIZE];
            return ClientFrame.Use { seq: get_u32(body, 0) }, end;
        },
        OP_LAYER => {
            guard payload_size == LAYER_FRAME_SIZE - FRAME_HEADER_SIZE else { return ClientFrame.Malformed, at; }
            let body = data[payload_at..payload_at + LAYER_FRAME_SIZE - FRAME_HEADER_SIZE];
            return ClientFrame.Layer { seq: get_u32(body, 0), layer: body[4] }, end;
        },
        _ => { return ClientFrame.Malformed, at; },
    }
}

fn each_client_frame<F>(data: const u8[:]) -> bool {
    var at = 0;
    while at < data.len {
        let frame, next = parse_client_frame(data, at);
        match frame {
            Malformed => { return false; },
            _ => {},
        }
        F(frame);
        at = next;
    }
    return true;
}

fn name_byte_allowed(byte: u8) -> bool {
    match byte {
        'a'..'{', 'A'..'[', '0'..':', ' ', '_', '-', '.' => true,
        _ => false,
    }
}

fn clean_name(raw: const u8[:]) -> u8[..16] {
    var kept: u8[..255] = [];
    for byte in raw {
        if name_byte_allowed(byte) && kept.len < TEXT_MAX && (byte != ' ' || kept.len > 0) { kept.push(byte); }
    }
    var length = kept.len;
    while length > 0 && kept[length - 1] == ' ' { length -= 1; }
    var name: u8[..16] = [];
    if length <= NAME_MAX { name.append(kept[..length]); }
    return name;
}

fn fallback_name(prefix: const u8[:], id: u32) -> u8[..16] {
    assert(prefix.len <= 6);
    var name: u8[..16] = [];
    name.append(prefix);
    var digits: u8[..10] = [];
    var rest = id;
    loop {
        digits.push('0' + (rest % 10) as! u8);
        rest /= 10;
        if rest == 0 { break; }
    }
    while digits.len > 0 { name.push(digits.pop()); }
    return name;
}

fn player_name(raw: const u8[:], fallback_prefix: const u8[:], id: u32) -> u8[..16] {
    let cleaned = clean_name(raw);
    if cleaned.len > 0 { return cleaned; }
    return fallback_name(fallback_prefix, id);
}
