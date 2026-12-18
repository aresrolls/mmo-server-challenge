namespace shim;

let MAX_SOCKETS = 16;
let MAX_WORKERS = 16;
let RECV_SLOT_BYTES = 1500;
let SEND_BATCH_MESSAGES = 64;
let TICK_NS = 50000000;
let BOARD_ROWS_PER_WORKER = 40000;
let BUS_BYTES_PER_WORKER = 65536;
let DIR_NAME_BYTES = 16;
let DIR_MISSING = -1;

struct RecvMeta { addr: u32, port: u16, len: u16 }

struct SendMsg { addr: u32, port: u16, seg: u16, off: u32, len: u32 }

struct Row { id: u32, x: f32, y: f32, flags: u8 }

struct Stats {
    datagrams_received: u64,
    bytes_received: u64,
    datagrams_truncated: u64,
    messages_sent: u64,
    datagrams_sent: u64,
    bytes_sent: u64,
    messages_dropped: u64,
    datagrams_dropped: u64,
    send_errors: u64,
    gso_active: u64,
    gso_fallbacks: u64,
    ticks_skipped: u64,
    worst_tick_lateness_ns: u64,
    worst_barrier_wait_ns: u64,
    barrier_timeouts: u64,
    board_rows_dropped: u64,
    board_rows_missing: u64,
    bus_bytes_dropped: u64,
}

extern fn net_open(base_port: i64, sockets: i64, workers: i64) -> bool = "shim_net_open";
extern fn net_recv(socket_index: i64, buf: u8[:], meta: RecvMeta[:]) -> i64 = "shim_net_recv";
extern fn net_send(socket_index: i64, buf: const u8[:], msgs: const SendMsg[:]) -> i64 = "shim_net_send";
extern fn gso_set(active: bool) = "shim_gso_set";

extern fn workers_set(count: i64) = "shim_workers_set";
extern fn worker_pin(cpu: i64) -> bool = "shim_worker_pin";

extern fn clock_now_ns() -> i64 = "shim_clock_now_ns";
extern fn clock_start() = "shim_clock_start";
extern fn tick_wait(worker: i64) -> i64 = "shim_tick_wait";
extern fn tick_lateness_ns(worker: i64) -> i64 = "shim_tick_lateness_ns";

extern fn board_publish(worker: i64, tick: i64, rows: const Row[:]) = "shim_board_publish";
extern fn board_collect(worker: i64, tick: i64, out: Row[:]) -> i64 = "shim_board_collect";

extern fn bus_publish(worker: i64, tick: i64, bytes: const u8[:]) = "shim_bus_publish";
extern fn bus_collect(worker: i64, tick: i64, out: u8[:]) -> i64 = "shim_bus_collect";

extern fn dir_put(id: u32, name: const u8[:]) -> bool = "shim_dir_put";
extern fn dir_get(id: u32, out: u8[:]) -> i64 = "shim_dir_get";
extern fn dir_remove(id: u32) = "shim_dir_remove";

extern fn stats_read(out: Stats&) = "shim_stats_read";
extern fn stats_reset() = "shim_stats_reset";

fn ipv4(a: u8, b: u8, c: u8, d: u8) -> u32 {
    (a as u32 << 24) | (b as u32 << 16) | (c as u32 << 8) | d
}
