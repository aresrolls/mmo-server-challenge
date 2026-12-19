import std;
import os;
import shim;

let LOOPBACK: u32 = 0x7F000001;
let SEGMENT_BYTES = 1400;
let BARRIER_WORKERS = 4;
let BARRIER_TICKS = 200;
let BARRIER_ROWS = 1500;

struct BarrierReport { worker: i64, failures: i64, rows_checked: i64, bus_bytes_checked: i64 }
struct DrainReport { datagrams: i64, bytes: i64 }

fn pattern_byte(message: i64, at: i64) -> u8 {
    ((message * 31 + at * 7 + 3) % 251) as u8
}

fn open_sockets(workers: i64) -> i64 {
    for attempt in 20 {
        let base = 42000 + attempt * 100;
        if shim::net_open(base, shim::MAX_SOCKETS, workers) { return base; }
    }
    abort("no free port range for the shim sockets");
}

fn test_directory() {
    var name: u8[16] = [0; 16];
    assert(shim::dir_get(0x00010007, name) == shim::DIR_MISSING);
    assert(shim::dir_put(0x00010007, "Aleksa"));
    assert(shim::dir_get(0x00010007, name) == 6);
    assert(name[..6] == "Aleksa");
    assert(shim::dir_get(0x00020007, name) == shim::DIR_MISSING);
    assert(shim::dir_put(0x00020007, "sixteen_bytes_ok"));
    assert(shim::dir_get(0x00020007, name) == 16);
    assert(name[..] == "sixteen_bytes_ok");
    assert(shim::dir_get(0x00010007, name) == shim::DIR_MISSING);
    assert(!shim::dir_put(0x00030008, "seventeen_bytes_x"));
    assert(shim::dir_put(0x00030008, ""));
    assert(shim::dir_get(0x00030008, name) == 0);
    shim::dir_remove(0x00020007);
    assert(shim::dir_get(0x00020007, name) == shim::DIR_MISSING);
    var short: u8[4] = [0; 4];
    assert(shim::dir_put(0x00040009, "truncated"));
    assert(shim::dir_get(0x00040009, short) == 4);
    assert(short[..] == "trun");
    print("directory ok");
}

thread_fn directory_writer(worker: i64) {
    var name: u8[16] = [0; 16];
    var failures = 0;
    for round in 20000 {
        let id = ((round as u32 % 50 + 1) << 16) | 0x0F00;
        for &b in name { b = ('a' + (id >> 16) as i64 % 26) as u8; }
        shim::dir_put(id, name);
        var seen: u8[16] = [0; 16];
        let got = shim::dir_get(id, seen);
        if got == 16 {
            for b in seen { if b != seen[0] { failures++; } }
            if seen[0] != name[0] { failures++; }
        }
    }
    qput(BarrierReport { worker: worker, failures: failures, rows_checked: 0, bus_bytes_checked: 0 });
}

fn test_directory_concurrent() {
    var ids: i64[>..] = [];
    for w in 3 { ids.push(thread_spawn(directory_writer, w)); }
    var failures = 0;
    for w in 3 { let report = qget<BarrierReport>(); failures += report.failures; }
    for id in ids { thread_wait(id); }
    assert(failures == 0);
    print("directory concurrent ok");
}

fn test_loopback(use_gso: bool) {
    let base = open_sockets(BARRIER_WORKERS);
    if !use_gso { shim::gso_set(false); }
    var before: shim::Stats = default<shim::Stats>();
    shim::stats_read(before);
    let train_bytes = SEGMENT_BYTES * 5 + 600;
    let plain_lengths: i64[3] = [1, 37, 1400];
    var out: u8[>..] = [];
    var msgs: shim::SendMsg[>..] = [];
    var expected_lengths: i64[>..] = [];
    for length, message in plain_lengths {
        let off = out.len;
        for at in length { out.push(pattern_byte(message, at)); }
        msgs.push(shim::SendMsg { addr: LOOPBACK, port: (base + 1) as u16, seg: SEGMENT_BYTES, off: off as u32, len: length as u32 });
        expected_lengths.push(length);
    }
    let train_off = out.len;
    for at in train_bytes { out.push(pattern_byte(3, at)); }
    msgs.push(shim::SendMsg { addr: LOOPBACK, port: (base + 1) as u16, seg: SEGMENT_BYTES, off: train_off as u32, len: train_bytes as u32 });
    for segment in 5 { expected_lengths.push(SEGMENT_BYTES); }
    expected_lengths.push(600);

    assert(shim::net_send(0, out, msgs) == 4);
    sleep_ms(20);

    var buf: u8[>..] = [];
    buf.resize(32 * shim::RECV_SLOT_BYTES, 0);
    var meta: shim::RecvMeta[>..] = [];
    meta.resize(32, shim::RecvMeta { addr: 0, port: 0, len: 0 });
    let received = shim::net_recv(1, buf, meta);
    assert(received == expected_lengths.len);
    var train_at = 0;
    for k in received {
        let m = meta[k];
        assert(m.addr == LOOPBACK);
        assert(m.addr == shim::ipv4(127, 0, 0, 1));
        assert(m.port == base);
        assert(m.len == expected_lengths[k]);
        let slot = buf[k * shim::RECV_SLOT_BYTES .. k * shim::RECV_SLOT_BYTES + m.len];
        if k < 3 {
            for b, at in slot { assert(b == pattern_byte(k, at)); }
        } else {
            for b in slot { assert(b == pattern_byte(3, train_at)); train_at++; }
        }
    }
    assert(train_at == train_bytes);
    assert(shim::net_recv(1, buf, meta) == 0);
    assert(shim::net_recv(2, buf, meta) == 0);

    var after: shim::Stats = default<shim::Stats>();
    shim::stats_read(after);
    assert(after.messages_sent - before.messages_sent == 4);
    assert(after.datagrams_sent - before.datagrams_sent == 9);
    assert(after.bytes_sent - before.bytes_sent == (1 + 37 + 1400 + train_bytes) as u64);
    assert(after.datagrams_received - before.datagrams_received == 9);
    assert(after.bytes_received - before.bytes_received == after.bytes_sent - before.bytes_sent);
    assert(after.messages_dropped == 0 && after.send_errors == 0);

    let rejected: shim::SendMsg[1] = [shim::SendMsg { addr: LOOPBACK, port: (base + 1) as u16, seg: 1400, off: (out.len - 10) as u32, len: 11 }];
    assert(shim::net_send(0, out, rejected) == 0);
    shim::stats_read(after);
    assert(after.send_errors == 1);
    assert(use_gso || after.gso_active == 0);
    print("loopback ok: gso_active=", after.gso_active, " gso_fallbacks=", after.gso_fallbacks,
          " datagrams=", after.datagrams_received - before.datagrams_received,
          " bytes=", after.bytes_received - before.bytes_received);
}

fn rows_for(worker: i64, tick: i64) -> i64 {
    BARRIER_ROWS + worker * 97 + tick % 11
}

fn bus_bytes_for(worker: i64, tick: i64) -> i64 {
    (worker * 5 + tick * 3) % 40
}

fn row_id(worker: i64, tick: i64, index: i64) -> u32 {
    ((tick << 20) | (worker << 16) | index) as u32
}

fn uneven_pause(worker: i64, tick: i64, phase: i64) {
    let roll = (worker * 7 + tick * 13 + phase * 5) % 9;
    if roll == 0 { sleep_ms(3); }
    if roll == 4 && worker == 2 { sleep_ms(1); }
}

thread_fn barrier_worker(worker: i64) {
    var mine: shim::Row[>..] = [];
    var board: shim::Row[>..] = [];
    board.resize(BARRIER_WORKERS * (BARRIER_ROWS + 400), shim::Row { id: 0, x: 0.0, y: 0.0, flags: 0 });
    var events: u8[>..] = [];
    var all_events: u8[4096] = [0; 4096];
    var report = BarrierReport { worker: worker, failures: 0, rows_checked: 0, bus_bytes_checked: 0 };
    for step in BARRIER_TICKS {
        let tick = step + 1;
        uneven_pause(worker, tick, 0);
        mine.clear();
        for index in rows_for(worker, tick) {
            mine.push(shim::Row { id: row_id(worker, tick, index), x: tick, y: index, flags: worker as u8 });
        }
        events.clear();
        for at in bus_bytes_for(worker, tick) { events.push((worker * 16 + tick % 16) as u8); }
        shim::bus_publish(worker, tick, events);
        shim::board_publish(worker, tick, mine);
        uneven_pause(worker, tick, 1);
        let count = shim::board_collect(worker, tick, board);
        var at = 0;
        for owner in BARRIER_WORKERS {
            for index in rows_for(owner, tick) {
                guard at < count else { report.failures++; break; }
                let row = board[at];
                if row.id != row_id(owner, tick, index) || row.x != tick || row.y != index || row.flags != owner as u8 {
                    report.failures++;
                }
                at++;
            }
        }
        if at != count { report.failures++; }
        report.rows_checked += count;
        let event_bytes = shim::bus_collect(worker, tick, all_events);
        var event_at = 0;
        for owner in BARRIER_WORKERS {
            for index in bus_bytes_for(owner, tick) {
                guard event_at < event_bytes else { report.failures++; break; }
                if all_events[event_at] != (owner * 16 + tick % 16) as u8 { report.failures++; }
                event_at++;
            }
        }
        if event_at != event_bytes { report.failures++; }
        report.bus_bytes_checked += event_bytes;
    }
    qput(report);
}

fn test_barrier() {
    shim::workers_set(BARRIER_WORKERS);
    shim::stats_reset();
    let began = clock_ns();
    var ids: i64[>..] = [];
    for w in BARRIER_WORKERS { ids.push(thread_spawn(barrier_worker, w)); }
    var failures = 0;
    var rows_checked = 0;
    var bus_bytes_checked = 0;
    for w in BARRIER_WORKERS {
        let report = qget<BarrierReport>();
        failures += report.failures;
        rows_checked += report.rows_checked;
        bus_bytes_checked += report.bus_bytes_checked;
    }
    for id in ids { thread_wait(id); }
    var expected_rows = 0;
    for step in BARRIER_TICKS { for w in BARRIER_WORKERS { expected_rows += rows_for(w, step + 1); } }
    var stats: shim::Stats = default<shim::Stats>();
    shim::stats_read(stats);
    assert(failures == 0);
    assert(rows_checked == expected_rows * BARRIER_WORKERS);
    assert(stats.barrier_timeouts == 0 && stats.board_rows_missing == 0 && stats.board_rows_dropped == 0);
    print("barrier ok: workers=", BARRIER_WORKERS, " ticks=", BARRIER_TICKS, " rows_checked=", rows_checked,
          " bus_bytes_checked=", bus_bytes_checked, " worst_barrier_wait_us=", stats.worst_barrier_wait_ns / 1000,
          " elapsed_ms=", (clock_ns() - began) / 1000000);
}

fn test_board_capacity() {
    shim::workers_set(1);
    shim::stats_reset();
    var rows: shim::Row[>..] = [];
    rows.resize(shim::BOARD_ROWS_PER_WORKER + 5, shim::Row { id: 9, x: 1.0, y: 2.0, flags: 3 });
    var out: shim::Row[>..] = [];
    out.resize(shim::BOARD_ROWS_PER_WORKER, shim::Row { id: 0, x: 0.0, y: 0.0, flags: 0 });
    shim::board_publish(0, 1, rows);
    assert(shim::board_collect(0, 1, out) == shim::BOARD_ROWS_PER_WORKER);
    assert(out[shim::BOARD_ROWS_PER_WORKER - 1].id == 9 && out[shim::BOARD_ROWS_PER_WORKER - 1].flags == 3);
    var blob: u8[>..] = [];
    blob.resize(shim::BUS_BYTES_PER_WORKER + 7, 5);
    var blob_out: u8[>..] = [];
    blob_out.resize(shim::BUS_BYTES_PER_WORKER + 7, 0);
    shim::bus_publish(0, 1, blob);
    assert(shim::bus_collect(0, 1, blob_out) == shim::BUS_BYTES_PER_WORKER);
    var stats: shim::Stats = default<shim::Stats>();
    shim::stats_read(stats);
    assert(stats.board_rows_dropped == 5 && stats.bus_bytes_dropped == 7);
    print("capacity ok: board_rows_dropped=", stats.board_rows_dropped, " bus_bytes_dropped=", stats.bus_bytes_dropped);
}

fn test_cadence() {
    shim::workers_set(1);
    shim::stats_reset();
    let ticks = 40;
    var previous_wake = clock_ns();
    let origin = previous_wake;
    var shortest = shim::TICK_NS * 10;
    var longest = 0;
    var worst_lateness = 0;
    for step in ticks {
        let tick = shim::tick_wait(0);
        let woke = clock_ns();
        assert(tick == step + 1);
        if step > 0 {
            shortest = min(shortest, woke - previous_wake);
            longest = max(longest, woke - previous_wake);
        }
        worst_lateness = max(worst_lateness, shim::tick_lateness_ns(0));
        previous_wake = woke;
    }
    let total = previous_wake - origin;
    assert(total >= ticks * shim::TICK_NS);
    assert(total < ticks * shim::TICK_NS + 20000000);
    assert(shortest > 30000000 && longest < 70000000);
    sleep_ms(130);
    let late_tick = shim::tick_wait(0);
    let late_by = shim::tick_lateness_ns(0);
    assert(late_tick == ticks + 2);
    assert(late_by > 0 && late_by < shim::TICK_NS);
    let next_tick = shim::tick_wait(0);
    assert(next_tick == late_tick + 1);
    var stats: shim::Stats = default<shim::Stats>();
    shim::stats_read(stats);
    assert(stats.ticks_skipped == 1);
    print("cadence ok: ticks=", ticks, " total_ms=", total / 1000000, " shortest_us=", shortest / 1000,
          " longest_us=", longest / 1000, " worst_lateness_us=", worst_lateness / 1000,
          " after_130ms_stall: tick=", late_tick, " late_us=", late_by / 1000, " skipped=", stats.ticks_skipped);
}

thread_fn drain_sink(socket_index: i64, until_ns: i64) {
    var buf: u8[>..] = [];
    buf.resize(256 * shim::RECV_SLOT_BYTES, 0);
    var meta: shim::RecvMeta[>..] = [];
    meta.resize(256, shim::RecvMeta { addr: 0, port: 0, len: 0 });
    var report = DrainReport { datagrams: 0, bytes: 0 };
    while clock_ns() < until_ns {
        let got = shim::net_recv(socket_index, buf, meta);
        for k in got { report.bytes += meta[k].len; }
        report.datagrams += got;
    }
    qput(report);
}

fn probe(segments: i64, drained: bool) {
    let base = open_sockets(2);
    let train_bytes = segments * SEGMENT_BYTES;
    var out: u8[>..] = [];
    out.resize(shim::SEND_BATCH_MESSAGES * train_bytes, 7);
    var msgs: shim::SendMsg[>..] = [];
    for k in shim::SEND_BATCH_MESSAGES {
        msgs.push(shim::SendMsg { addr: LOOPBACK, port: (base + 1) as u16, seg: SEGMENT_BYTES, off: (k * train_bytes) as u32, len: train_bytes as u32 });
    }
    let began = clock_ns();
    let until = began + 2000000000;
    var drain_id = -1;
    if drained { drain_id = thread_spawn(drain_sink, 1, until); }
    var calls = 0;
    while clock_ns() < until {
        shim::net_send(0, out, msgs);
        calls++;
    }
    let seconds = (clock_ns() - began) as f64 / 1000000000.0;
    var stats: shim::Stats = default<shim::Stats>();
    shim::stats_read(stats);
    var sink = DrainReport { datagrams: 0, bytes: 0 };
    if drained { sink = qget<DrainReport>(); thread_wait(drain_id); }
    print("probe segments=", segments, " drained=", drained, " gso_active=", stats.gso_active,
          " trains_per_s=", (stats.messages_sent / seconds) as i64,
          " datagrams_per_s=", (stats.datagrams_sent / seconds) as i64,
          " gbit_per_s=", stats.bytes_sent * 8.0 / seconds / 1000000000.0,
          " dropped_messages=", stats.messages_dropped, " send_errors=", stats.send_errors,
          " sink_datagrams_per_s=", (sink.datagrams / seconds) as i64);
}

fn sys_text(root: const u8[:]) -> u8[>..] {
    var line: u8[shim::SYS_LINE_BYTES] = [0; shim::SYS_LINE_BYTES];
    let length = shim::sys_line(root, line);
    var text: u8[>..] = [];
    text.append(line[..length]);
    return text;
}

fn env_text(root: const u8[:], which: i64) -> u8[>..] {
    var line: u8[shim::ENV_LINE_BYTES] = [0; shim::ENV_LINE_BYTES];
    let length = shim::env_line(root, which, line);
    var text: u8[>..] = [];
    text.append(line[..length]);
    return text;
}

fn fixture_dirs(root: const u8[:]) {
    for leaf in ["", "/proc", "/proc/net", "/proc/sys", "/proc/sys/net", "/proc/sys/net/core", "/sys", "/sys/class", "/sys/class/net",
        "/sys/class/net/eth9", "/sys/class/net/eth9/queues", "/sys/kernel", "/sys/kernel/mm", "/sys/kernel/mm/transparent_hugepage",
        "/sys/devices", "/sys/devices/system", "/sys/devices/system/cpu", "/sys/devices/system/cpu/cpu0", "/sys/devices/system/cpu/cpu0/topology"] {
        assert(make_dir(str(root, leaf)));
    }
}

fn fixture_clear(root: const u8[:]) {
    for leaf in ["/proc/stat", "/proc/softirqs", "/proc/cpuinfo", "/proc/net/softnet_stat", "/proc/net/snmp", "/proc/net/route",
        "/proc/sys/net/core/default_qdisc", "/proc/sys/net/core/wmem_max", "/proc/sys/net/core/rmem_max",
        "/sys/class/net/eth9/mtu", "/sys/class/net/eth9/tx_queue_len", "/sys/class/net/eth9/queues/tx-0", "/sys/class/net/eth9/queues/tx-1",
        "/sys/class/net/eth9/queues/rx-0", "/sys/kernel/mm/transparent_hugepage/enabled", "/sys/devices/system/cpu/cpu0/topology/thread_siblings_list"] {
        delete_file(str(root, leaf));
    }
    for leaf in ["/sys/devices/system/cpu/cpu0/topology", "/sys/devices/system/cpu/cpu0", "/sys/devices/system/cpu", "/sys/devices/system", "/sys/devices",
        "/sys/kernel/mm/transparent_hugepage", "/sys/kernel/mm", "/sys/kernel", "/sys/class/net/eth9/queues", "/sys/class/net/eth9", "/sys/class/net",
        "/sys/class", "/sys", "/proc/sys/net/core", "/proc/sys/net", "/proc/sys", "/proc/net", "/proc", ""] {
        delete_dir(str(root, leaf));
    }
}

fn test_diagnostics() {
    var usage = shim::Usage { 0, 0, 0, 0, 0 };
    shim::thread_usage(usage);
    assert(usage.user_us + usage.system_us > 0 && usage.voluntary >= 0 && usage.involuntary >= 0);
    assert(usage.cpu >= 0 && shim::cpu_now() >= 0);

    let zeros = "cpu u0 n0 s0 i0 w0 hi0 si0 st0 | | softnet p0 d0 sq0 | udp ie0 rbe0 sbe0 out0 | softirq tx0 rx0";
    let missing = "/nonexistent/subota";
    assert(sys_text(missing) == zeros);
    assert(sys_text(missing) == zeros);
    assert(find(env_text(missing, 0), " | model ? | siblings0 ? | thp ?") > 0);
    assert(starts_with(env_text(missing, 1), "dev ? txq ? rxq ? mtu ? txqlen ? | qdisc ? wmem_max ? rmem_max ? | sndbuf "));
    assert(env_text(missing, 2).len == 0);
    var long_root: u8[>..] = [];
    for i in 600 { long_root.push('x'); }
    assert(sys_text(long_root) == zeros);
    var tiny: u8[8] = [0; 8];
    assert(shim::sys_line(missing, tiny) == 7);
    assert(shim::sys_line(missing, tiny[..1]) == 0);

    let root = str("/tmp/subota-diag-", random_seed());
    fixture_dirs(root);
    assert(write_file(str(root, "/proc/stat"), "cpu  100 2 30 1000 5 1 7 3 0 0\ncpu0 60 1 10 500 2 1 3 1 0 0\ncpu1 40 1 20 500 3 0 4 2 0 0\nintr 5 4 3\n"));
    assert(write_file(str(root, "/proc/net/softnet_stat"), "0000000a 00000001 00000002 00000000\n00000010 00000000 00000001 00000000\n"));
    assert(write_file(str(root, "/proc/net/snmp"), "Ip: Forwarding\nIp: 1\nUdp: InDatagrams NoPorts InErrors OutDatagrams RcvbufErrors SndbufErrors\nUdp: 900 1 5 800 4 3\n"));
    assert(write_file(str(root, "/proc/softirqs"), "                    CPU0       CPU1\n          HI:          1          2\n      NET_TX:         10         20\n      NET_RX:        100        200\n"));
    assert(sys_text(root) == "cpu u0 n0 s0 i0 w0 hi0 si0 st0 | c0 0/0/0 c1 0/0/0 | softnet p0 d0 sq0 | udp ie0 rbe0 sbe0 out0 | softirq tx0 rx0");
    assert(write_file(str(root, "/proc/stat"), "cpu  150 2 50 1400 6 2 17 4 0 0\ncpu0 80 1 20 700 2 2 8 1 0 0\ncpu1 70 1 30 700 4 0 9 3 0 0\ncpu2 9 9 9 9 9 9 9 9 9 9\ncpu99 1 1 1 1 1 1 1 1\nintr 5 4 3\n"));
    assert(write_file(str(root, "/proc/net/softnet_stat"), "0000001a 00000001 00000004 00000000\n00000020 00000002 00000001 00000000\n"));
    assert(write_file(str(root, "/proc/net/snmp"), "Udp: InDatagrams NoPorts InErrors OutDatagrams RcvbufErrors SndbufErrors\nUdp: 990 1 6 1800 14 3\n"));
    assert(write_file(str(root, "/proc/softirqs"), "      NET_TX:         15         26\n      NET_RX:        100        500\n"));
    assert(sys_text(root) == "cpu u50 n0 s20 i400 w1 hi1 si10 st1 | c0 30/6/0 c1 40/5/1 c2 0/0/0 | softnet p32 d2 sq2 | udp ie1 rbe10 sbe0 out1000 | softirq tx11 rx300");
    assert(write_file(str(root, "/proc/stat"), "cpu  garbage\ncpux 1 2\ncpu"));
    assert(write_file(str(root, "/proc/net/softnet_stat"), "zz\n\n0000001a\n"));
    assert(write_file(str(root, "/proc/net/snmp"), "Udp: InErrors\n"));
    assert(write_file(str(root, "/proc/softirqs"), ""));
    assert(sys_text(root) == zeros);

    assert(write_file(str(root, "/proc/cpuinfo"), "processor\t: 0\nmodel name\t: Test CPU @ 2.5GHz\nmodel name\t: Other\n"));
    assert(write_file(str(root, "/sys/devices/system/cpu/cpu0/topology/thread_siblings_list"), "0,4\n"));
    assert(write_file(str(root, "/sys/kernel/mm/transparent_hugepage/enabled"), "always [madvise] never\n"));
    assert(find(env_text(root, 0), " | model Test CPU @ 2.5GHz | siblings0 0,4 | thp madvise") > 0);
    assert(write_file(str(root, "/proc/net/route"), "Iface\tDestination\tGateway\nlo\t0000007F\t00000000\neth9\t00000000\t0101A8C0\n"));
    assert(write_file(str(root, "/sys/class/net/eth9/mtu"), "9001\n"));
    assert(write_file(str(root, "/sys/class/net/eth9/tx_queue_len"), "1000\n"));
    assert(write_file(str(root, "/sys/class/net/eth9/queues/tx-0"), ""));
    assert(write_file(str(root, "/sys/class/net/eth9/queues/tx-1"), ""));
    assert(write_file(str(root, "/sys/class/net/eth9/queues/rx-0"), ""));
    assert(write_file(str(root, "/proc/sys/net/core/default_qdisc"), "fq_codel\n"));
    assert(write_file(str(root, "/proc/sys/net/core/wmem_max"), "212992\n"));
    assert(starts_with(env_text(root, 1), "dev eth9 txq 2 rxq 1 mtu 9001 txqlen 1000 | qdisc fq_codel wmem_max 212992 rmem_max ? | sndbuf "));
    fixture_clear(root);
    assert(!is_dir(root));

    assert(starts_with(sys_text(shim::LIVE_ROOT), "cpu u0 n0 s0 i0 w0 hi0 si0 st0 | c0 0/0/0"));
    sleep_ms(120);
    let live = sys_text(shim::LIVE_ROOT);
    assert(starts_with(live, "cpu u") && find(live, " | softirq tx") > 0);
    assert(starts_with(env_text(shim::LIVE_ROOT, 0), "kernel ") && find(env_text(shim::LIVE_ROOT, 0), "kernel ?") < 0);
    print("diagnostics ok");
}

fn main() {
    let arguments = args();
    if arguments.len > 1 && arguments[1] == "probe" {
        probe(2, false);
        probe(8, false);
        probe(46, false);
        probe(8, true);
        return;
    }
    test_directory();
    test_directory_concurrent();
    test_loopback(true);
    test_loopback(false);
    test_barrier();
    test_board_capacity();
    test_cadence();
    test_diagnostics();
    print("all shim tests passed");
}
