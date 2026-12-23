import std;
import os;
import shim;
import rules;
import worker;

let DEFAULT_PORT = 7000;
let DEFAULT_SEED = 42;
let DEFAULT_WORKERS = 8;
let TERRAIN_FILE = "terrain.txt";
let SIMD_NAMES = ["scalar", "avx2", "avx512"];

fn text_setting(name: const u8[:], fallback: const u8[:]) -> u8[>..] {
    var value: u8[>..] = [];
    if !env(name, value) || trim(value).len == 0 {
        value.clear();
        value.append(fallback);
    }
    return value;
}

fn number_setting(name: const u8[:], fallback: i64) -> i64 {
    var text: u8[>..] = [];
    guard env(name, text) else { return fallback; }
    let value, parsed = parse_int(trim(text));
    if parsed { value } else { fallback }
}

fn seed_setting(name: const u8[:], fallback: u64) -> u64 {
    var text: u8[>..] = [];
    guard env(name, text) else { return fallback; }
    let value, parsed = parse_uint(trim(text));
    if parsed { value } else { fallback }
}

fn fail(message: const u8[:]) {
    write_stderr(str("subota: ", message, "\n"));
    exit(1);
}

fn describe(workers: i64, batch: i64) {
    var text: u8[>..] = [];
    var line: u8[shim::ENV_LINE_BYTES] = [0; shim::ENV_LINE_BYTES];
    for which in shim::ENV_LINES {
        let length = shim::env_line(shim::LIVE_ROOT, which, line);
        format(text, "subota env | ", line[..length], "\n");
    }
    format(text, "subota env | workers ", workers, " pin ", if worker::settings.pin { 1 } else { 0 },
        " simd ", SIMD_NAMES[worker::settings.kernel], " of ", SIMD_NAMES[shim::simd_supported()],
        " flush bytes ", worker::settings.flush_bytes, " send batch ", batch, " by slot ", if worker::settings.by_slot { 1 } else { 0 }, "\n");
    write_stderr(text);
}

fn main() {
    let port = number_setting("PORT", DEFAULT_PORT);
    let workers = clamp(number_setting("SUBOTA_WORKERS", min(DEFAULT_WORKERS, hardware_threads())), 1, worker::WORKER_LIMIT);
    worker::settings = worker::Settings {
        workers: workers,
        seed: seed_setting("HOTSPOT_SEED", DEFAULT_SEED),
        pin: number_setting("SUBOTA_PIN", 0) != 0,
        report: number_setting("SUBOTA_REPORT", 1) != 0,
        kernel: shim::simd_set(number_setting("SUBOTA_SIMD", shim::SIMD_AVX512)),
        flush_bytes: clamp(number_setting("SUBOTA_FLUSH_BYTES", worker::FLUSH_BYTES), worker::FLUSH_BYTES_MIN, worker::FLUSH_BYTES_MAX),
        by_slot: number_setting("SUBOTA_BY_SLOT", 0) != 0,
        cards: number_setting("SUBOTA_CARDS", 1) != 0,
    };
    let terrain_path = text_setting("SUBOTA_TERRAIN", TERRAIN_FILE);
    let fault = rules::load_terrain(worker::terrain, terrain_path);
    if fault != rules::TerrainFault.None { fail(str("terrain file ", terrain_path, " is not a valid map: ", fault)); }
    if !shim::net_open(port, worker::SOCKET_COUNT, workers) { fail(str("cannot bind UDP ports ", port, "..", port + worker::SOCKET_COUNT - 1)); }
    let batch = shim::send_batch_set(number_setting("SUBOTA_SEND_BATCH", shim::SEND_BATCH_MESSAGES));
    if worker::settings.report { describe(workers, batch); }
    var threads: i64[>..] = [];
    for index in workers { threads.push(thread_spawn(worker::run, index)); }
    for index in workers { qget<worker::Ready>(); }
    shim::clock_start();
    for index in workers { qput(worker::Start { workers: workers }); }
    write_stderr(str("subota: ", workers, " workers on UDP ", port, "..", port + worker::SOCKET_COUNT - 1,
        ", seed ", worker::settings.seed, ", terrain ", if worker::terrain.open { "open" } else { "from file" }, "\n"));
    for id in threads { thread_wait(id); }
}
