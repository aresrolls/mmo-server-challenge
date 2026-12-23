#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/futex.h>
#include <netinet/in.h>
#include <netinet/udp.h>
#include <sched.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <sys/utsname.h>
#include <time.h>
#include <unistd.h>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

#ifndef UDP_SEGMENT
#define UDP_SEGMENT 103
#endif
#ifndef SOL_UDP
#define SOL_UDP 17
#endif

enum {
    MAX_SOCKETS = 16,
    MAX_WORKERS = 16,
    CACHE_LINE = 64,
    RECV_SLOT_BYTES = 1500,
    SYSCALL_BATCH = 64,
    SEND_BATCH_MAX = 256,
    SOCKET_BUFFER_BYTES = 32 << 20,
    MAX_UDP_PAYLOAD = 65507,
    MAX_GSO_SEGMENTS = 64,
    ROW_BYTES = 13,
    BOARD_ROWS_PER_WORKER = 40000,
    BUS_BYTES_PER_WORKER = 64 << 10,
    DIRECTORY_ENTRIES = 1 << 16,
    DIRECTORY_NAME_BYTES = 16,
    DIRECTORY_CARD_WORDS = 3,
    DIRECTORY_CARD_BYTES = 24,
    DIRECTORY_AHEAD = 8,
    BARRIER_SPIN_ROUNDS = 200,
    DIAG_CPUS = 64,
    DIAG_FILE_BYTES = 16384,
    DIAG_PATH_BYTES = 256,
    DIAG_WORD_BYTES = 96,
    DIAG_QUEUES_MAX = 4096,
    SIMD_NONE = 0,
    SIMD_AVX2 = 1,
    SIMD_AVX512 = 2,
    PICK_LANES = 8
};

#define PICK_NOW 0x80000000u

static const int64_t TICK_NS = 50000000;
static const int64_t BARRIER_TIMEOUT_NS = 2000000000;
static const int64_t TICK_NEVER = -1;
static const int64_t TICK_WRITING = -2;

typedef struct { uint8_t *data; int64_t len; } byte_slice;
typedef struct { const uint8_t *data; int64_t len; } const_byte_slice;

typedef struct __attribute__((packed)) {
    uint32_t addr;
    uint16_t port;
    uint16_t len;
} recv_meta;

typedef struct { recv_meta *data; int64_t len; } recv_meta_slice;

typedef struct __attribute__((packed)) {
    uint32_t addr;
    uint16_t port;
    uint16_t seg;
    uint32_t off;
    uint32_t len;
} send_msg;

typedef struct { const send_msg *data; int64_t len; } send_msg_slice;

typedef struct { const float *data; int64_t len; } const_float_slice;
typedef struct { uint32_t *data; int64_t len; } pick_slice;
typedef struct { const uint32_t *data; int64_t len; } const_id_slice;

typedef struct { uint8_t *data; int64_t len; } row_slice;
typedef struct { const uint8_t *data; int64_t len; } const_row_slice;

typedef struct __attribute__((packed)) {
    uint64_t datagrams_received;
    uint64_t bytes_received;
    uint64_t datagrams_truncated;
    uint64_t messages_sent;
    uint64_t datagrams_sent;
    uint64_t bytes_sent;
    uint64_t messages_dropped;
    uint64_t datagrams_dropped;
    uint64_t send_errors;
    uint64_t gso_active;
    uint64_t gso_fallbacks;
    uint64_t ticks_skipped;
    uint64_t worst_tick_lateness_ns;
    uint64_t worst_barrier_wait_ns;
    uint64_t barrier_timeouts;
    uint64_t board_rows_dropped;
    uint64_t board_rows_missing;
    uint64_t bus_bytes_dropped;
} stats_snapshot;

typedef _Atomic uint64_t counter;

typedef struct {
    int fd;
    counter datagrams_received;
    counter bytes_received;
    counter datagrams_truncated;
    counter messages_sent;
    counter datagrams_sent;
    counter bytes_sent;
    counter messages_dropped;
    counter datagrams_dropped;
    counter send_errors;
} __attribute__((aligned(CACHE_LINE))) socket_state;

typedef struct {
    _Atomic int64_t tick;
    int64_t count;
    uint8_t rows[BOARD_ROWS_PER_WORKER * ROW_BYTES];
} __attribute__((aligned(CACHE_LINE))) board_page;

typedef struct {
    _Atomic int64_t tick;
    int64_t count;
    uint8_t bytes[BUS_BYTES_PER_WORKER];
} __attribute__((aligned(CACHE_LINE))) bus_page;

typedef struct {
    _Atomic int64_t board_published;
    _Atomic int64_t bus_published;
    _Atomic int absent;
    int board_next_page;
    int bus_next_page;
    int64_t last_tick;
    _Atomic int64_t last_lateness_ns;
    counter worst_tick_lateness_ns;
    counter worst_barrier_wait_ns;
    counter barrier_timeouts;
    counter board_rows_dropped;
    counter board_rows_missing;
    counter bus_bytes_dropped;
} __attribute__((aligned(CACHE_LINE))) worker_state;

typedef struct {
    _Atomic uint32_t sequence;
    _Atomic uint32_t id;
    _Atomic uint32_t name_length;
    _Atomic uint32_t occupied;
    _Atomic uint64_t name_low;
    _Atomic uint64_t name_high;
    _Atomic uint32_t card_length;
    _Atomic uint64_t card[DIRECTORY_CARD_WORDS];
} __attribute__((aligned(CACHE_LINE))) directory_entry;

static socket_state sockets[MAX_SOCKETS];
static worker_state workers[MAX_WORKERS];
static board_page board_pages[MAX_WORKERS][2];
static bus_page bus_pages[MAX_WORKERS][2];
static directory_entry directory[DIRECTORY_ENTRIES];

static int socket_count;
static int worker_count = 1;
static _Atomic int gso_active;
static _Atomic int send_batch = SYSCALL_BATCH;
static counter gso_fallbacks;
static counter ticks_skipped;
static _Atomic int64_t clock_origin_ns;
static _Atomic int64_t latest_tick __attribute__((aligned(CACHE_LINE)));
static _Atomic uint32_t barrier_epoch __attribute__((aligned(CACHE_LINE)));
static _Atomic int32_t barrier_sleepers __attribute__((aligned(CACHE_LINE)));

static void counter_add(counter *c, uint64_t n) {
    atomic_store_explicit(c, atomic_load_explicit(c, memory_order_relaxed) + n, memory_order_relaxed);
}

static void counter_raise(counter *c, uint64_t n) {
    if (n > atomic_load_explicit(c, memory_order_relaxed)) atomic_store_explicit(c, n, memory_order_relaxed);
}

static uint64_t counter_read(counter *c) {
    return atomic_load_explicit(c, memory_order_relaxed);
}

static bool worker_valid(int64_t worker) {
    return worker >= 0 && worker < worker_count;
}

static bool socket_valid(int64_t socket_index) {
    return socket_index >= 0 && socket_index < socket_count;
}

int64_t shim_clock_now_ns(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static void sleep_until_ns(int64_t deadline_ns) {
    struct timespec deadline = { deadline_ns / 1000000000, deadline_ns % 1000000000 };
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &deadline, NULL) == EINTR) {}
}

void shim_clock_start(void) {
    for (int w = 0; w < MAX_WORKERS; w++) {
        worker_state *worker = &workers[w];
        atomic_store(&worker->board_published, TICK_NEVER);
        atomic_store(&worker->bus_published, TICK_NEVER);
        atomic_store(&worker->absent, 0);
        atomic_store(&worker->last_lateness_ns, 0);
        worker->board_next_page = 0;
        worker->bus_next_page = 0;
        worker->last_tick = 0;
        for (int page = 0; page < 2; page++) {
            atomic_store(&board_pages[w][page].tick, TICK_NEVER);
            atomic_store(&bus_pages[w][page].tick, TICK_NEVER);
        }
    }
    atomic_store(&latest_tick, 0);
    atomic_store(&clock_origin_ns, shim_clock_now_ns());
}

void shim_workers_set(int64_t count) {
    worker_count = count < 1 ? 1 : count > MAX_WORKERS ? MAX_WORKERS : (int)count;
    shim_clock_start();
}

int64_t shim_tick_wait(int64_t worker_index) {
    if (!worker_valid(worker_index)) return TICK_NEVER;
    worker_state *worker = &workers[worker_index];
    int64_t origin = atomic_load(&clock_origin_ns);
    int64_t latest = atomic_load(&latest_tick);
    int64_t tick = latest;
    if (latest <= worker->last_tick) {
        int64_t elapsed_ticks = (shim_clock_now_ns() - origin) / TICK_NS;
        int64_t chosen = elapsed_ticks > latest + 1 ? elapsed_ticks : latest + 1;
        if (atomic_compare_exchange_strong(&latest_tick, &latest, chosen)) {
            tick = chosen;
            if (chosen > latest + 1) counter_add(&ticks_skipped, (uint64_t)(chosen - latest - 1));
        } else {
            tick = latest;
        }
    }
    int64_t deadline = origin + tick * TICK_NS;
    if (shim_clock_now_ns() < deadline) sleep_until_ns(deadline);
    int64_t lateness = shim_clock_now_ns() - deadline;
    if (lateness < 0) lateness = 0;
    atomic_store_explicit(&worker->last_lateness_ns, lateness, memory_order_relaxed);
    counter_raise(&worker->worst_tick_lateness_ns, (uint64_t)lateness);
    worker->last_tick = tick;
    return tick;
}

int64_t shim_tick_lateness_ns(int64_t worker_index) {
    if (!worker_valid(worker_index)) return 0;
    return atomic_load_explicit(&workers[worker_index].last_lateness_ns, memory_order_relaxed);
}

bool shim_worker_pin(int64_t cpu) {
    if (cpu < 0 || cpu >= CPU_SETSIZE) return false;
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET((int)cpu, &set);
    return sched_setaffinity(0, sizeof set, &set) == 0;
}

static void socket_buffer_grow(int fd, int plain_option, int forced_option) {
    int wanted = SOCKET_BUFFER_BYTES;
    if (setsockopt(fd, SOL_SOCKET, forced_option, &wanted, sizeof wanted) != 0)
        setsockopt(fd, SOL_SOCKET, plain_option, &wanted, sizeof wanted);
}

static void sockets_close(void) {
    for (int i = 0; i < socket_count; i++) close(sockets[i].fd);
    socket_count = 0;
}

static bool gso_supported(int fd) {
    int segment = 0;
    socklen_t length = sizeof segment;
    return getsockopt(fd, SOL_UDP, UDP_SEGMENT, &segment, &length) == 0;
}

bool shim_net_open(int64_t base_port, int64_t socket_total, int64_t worker_total) {
    if (socket_total < 1 || socket_total > MAX_SOCKETS) return false;
    if (worker_total < 1 || worker_total > MAX_WORKERS) return false;
    if (base_port < 1 || base_port + socket_total > 65536) return false;
    sockets_close();
    for (int i = 0; i < socket_total; i++) {
        int fd = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
        if (fd < 0) { sockets_close(); return false; }
        memset(&sockets[i], 0, sizeof sockets[i]);
        sockets[i].fd = fd;
        socket_count = i + 1;
        int enabled = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &enabled, sizeof enabled);
        socket_buffer_grow(fd, SO_RCVBUF, SO_RCVBUFFORCE);
        socket_buffer_grow(fd, SO_SNDBUF, SO_SNDBUFFORCE);
        int never_fragment = IP_PMTUDISC_DO;
        setsockopt(fd, IPPROTO_IP, IP_MTU_DISCOVER, &never_fragment, sizeof never_fragment);
        struct sockaddr_in local = { 0 };
        local.sin_family = AF_INET;
        local.sin_addr.s_addr = htonl(INADDR_ANY);
        local.sin_port = htons((uint16_t)(base_port + i));
        if (bind(fd, (struct sockaddr *)&local, sizeof local) != 0) { sockets_close(); return false; }
    }
    atomic_store(&gso_active, gso_supported(sockets[0].fd) ? 1 : 0);
    shim_workers_set(worker_total);
    return true;
}

void shim_gso_set(bool active) {
    atomic_store(&gso_active, active ? 1 : 0);
}

int64_t shim_send_batch_set(int64_t messages) {
    int batch = messages < 1 ? 1 : messages > SEND_BATCH_MAX ? SEND_BATCH_MAX : (int)messages;
    atomic_store(&send_batch, batch);
    return batch;
}

int64_t shim_net_recv(int64_t socket_index, byte_slice buf, recv_meta_slice meta) {
    if (!socket_valid(socket_index)) return 0;
    socket_state *sock = &sockets[socket_index];
    int64_t capacity = buf.len / RECV_SLOT_BYTES;
    if (meta.len < capacity) capacity = meta.len;
    int64_t received = 0;
    uint64_t bytes = 0;
    uint64_t truncated = 0;
    while (received < capacity) {
        struct mmsghdr headers[SYSCALL_BATCH];
        struct iovec vectors[SYSCALL_BATCH];
        struct sockaddr_in peers[SYSCALL_BATCH];
        int64_t wanted = capacity - received;
        if (wanted > SYSCALL_BATCH) wanted = SYSCALL_BATCH;
        for (int64_t k = 0; k < wanted; k++) {
            vectors[k].iov_base = buf.data + (received + k) * RECV_SLOT_BYTES;
            vectors[k].iov_len = RECV_SLOT_BYTES;
            memset(&headers[k], 0, sizeof headers[k]);
            headers[k].msg_hdr.msg_name = &peers[k];
            headers[k].msg_hdr.msg_namelen = sizeof peers[k];
            headers[k].msg_hdr.msg_iov = &vectors[k];
            headers[k].msg_hdr.msg_iovlen = 1;
        }
        int got = recvmmsg(sock->fd, headers, (unsigned)wanted, MSG_DONTWAIT, NULL);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) break;
        for (int k = 0; k < got; k++) {
            recv_meta *entry = &meta.data[received + k];
            entry->addr = ntohl(peers[k].sin_addr.s_addr);
            entry->port = ntohs(peers[k].sin_port);
            entry->len = (uint16_t)headers[k].msg_len;
            bytes += headers[k].msg_len;
            if (headers[k].msg_hdr.msg_flags & MSG_TRUNC) truncated++;
        }
        received += got;
        if (got < wanted) break;
    }
    if (received > 0) {
        counter_add(&sock->datagrams_received, (uint64_t)received);
        counter_add(&sock->bytes_received, bytes);
        if (truncated > 0) counter_add(&sock->datagrams_truncated, truncated);
    }
    return received;
}

typedef struct {
    int64_t message;
    uint32_t offset;
} send_cursor;

typedef union {
    char bytes[CMSG_SPACE(sizeof(uint16_t))];
    struct cmsghdr aligned;
} segment_control;

static bool message_valid(const send_msg *message, int64_t buffer_length) {
    return message->len > 0 && (int64_t)message->off + (int64_t)message->len <= buffer_length;
}

static bool message_is_train(const send_msg *message) {
    return message->seg > 0 && message->len > message->seg;
}

static uint32_t piece_length(const send_msg *message, uint32_t offset, bool use_gso) {
    uint32_t remaining = message->len - offset;
    if (!message_is_train(message)) return remaining;
    uint32_t limit = message->seg;
    if (use_gso) {
        uint32_t segments = MAX_UDP_PAYLOAD / message->seg;
        if (segments > MAX_GSO_SEGMENTS) segments = MAX_GSO_SEGMENTS;
        if (segments < 1) segments = 1;
        limit = segments * message->seg;
    }
    return remaining < limit ? remaining : limit;
}

static uint64_t piece_datagrams(const send_msg *message, uint32_t length) {
    if (!message_is_train(message)) return 1;
    return (length + message->seg - 1) / message->seg;
}

static uint64_t remaining_datagrams(const send_msg *message, uint32_t offset) {
    return piece_datagrams(message, message->len - offset);
}

int64_t shim_net_send(int64_t socket_index, const_byte_slice buf, send_msg_slice msgs) {
    if (!socket_valid(socket_index)) return 0;
    socket_state *sock = &sockets[socket_index];
    send_cursor cursor = { 0, 0 };
    int64_t completed = 0;
    uint64_t datagrams = 0;
    uint64_t bytes = 0;
    uint64_t dropped_messages = 0;
    uint64_t dropped_datagrams = 0;
    uint64_t errors = 0;
    while (cursor.message < msgs.len) {
        struct mmsghdr headers[SEND_BATCH_MAX];
        struct iovec vectors[SEND_BATCH_MAX];
        struct sockaddr_in peers[SEND_BATCH_MAX];
        segment_control controls[SEND_BATCH_MAX];
        send_cursor starts[SEND_BATCH_MAX + 1];
        int batch = atomic_load_explicit(&send_batch, memory_order_relaxed);
        bool use_gso = atomic_load_explicit(&gso_active, memory_order_relaxed) != 0;
        send_cursor fill = cursor;
        int prepared = 0;
        while (prepared < batch && fill.message < msgs.len) {
            const send_msg *message = &msgs.data[fill.message];
            if (!message_valid(message, buf.len)) {
                if (prepared > 0) break;
                errors++;
                fill.message++;
                cursor = fill;
                continue;
            }
            uint32_t length = piece_length(message, fill.offset, use_gso);
            starts[prepared] = fill;
            memset(&peers[prepared], 0, sizeof peers[prepared]);
            peers[prepared].sin_family = AF_INET;
            peers[prepared].sin_addr.s_addr = htonl(message->addr);
            peers[prepared].sin_port = htons(message->port);
            vectors[prepared].iov_base = (void *)(buf.data + message->off + fill.offset);
            vectors[prepared].iov_len = length;
            struct msghdr *header = &headers[prepared].msg_hdr;
            memset(&headers[prepared], 0, sizeof headers[prepared]);
            header->msg_name = &peers[prepared];
            header->msg_namelen = sizeof peers[prepared];
            header->msg_iov = &vectors[prepared];
            header->msg_iovlen = 1;
            if (use_gso && length > message->seg && message_is_train(message)) {
                memset(&controls[prepared], 0, sizeof controls[prepared]);
                header->msg_control = controls[prepared].bytes;
                header->msg_controllen = sizeof controls[prepared].bytes;
                struct cmsghdr *control = CMSG_FIRSTHDR(header);
                control->cmsg_level = SOL_UDP;
                control->cmsg_type = UDP_SEGMENT;
                control->cmsg_len = CMSG_LEN(sizeof(uint16_t));
                uint16_t segment = message->seg;
                memcpy(CMSG_DATA(control), &segment, sizeof segment);
            }
            prepared++;
            fill.offset += length;
            if (fill.offset >= message->len) {
                fill.message++;
                fill.offset = 0;
            }
        }
        if (prepared == 0) continue;
        starts[prepared] = fill;
        int done = 0;
        bool rebuild = false;
        while (done < prepared && !rebuild) {
            int sent = sendmmsg(sock->fd, headers + done, (unsigned)(prepared - done), MSG_DONTWAIT);
            if (sent > 0) {
                for (int k = done; k < done + sent; k++) {
                    const send_msg *message = &msgs.data[starts[k].message];
                    bytes += headers[k].msg_len;
                    datagrams += piece_datagrams(message, (uint32_t)vectors[k].iov_len);
                    if (starts[k + 1].message != starts[k].message) completed++;
                }
                done += sent;
                continue;
            }
            if (sent < 0 && errno == EINTR) continue;
            int failure = sent < 0 ? errno : EAGAIN;
            const send_msg *failed = &msgs.data[starts[done].message];
            if (failure == EAGAIN || failure == ENOBUFS) {
                int64_t first_dropped = starts[done].message;
                int64_t end_message = fill.offset > 0 ? fill.message + 1 : fill.message;
                for (int64_t m = first_dropped; m < end_message; m++)
                    dropped_datagrams += remaining_datagrams(&msgs.data[m], m == first_dropped ? starts[done].offset : 0);
                dropped_messages += (uint64_t)(end_message - first_dropped);
                cursor.message = end_message;
                cursor.offset = 0;
                done = prepared;
                rebuild = true;
            } else if ((failure == EIO || failure == EINVAL) && use_gso && headers[done].msg_hdr.msg_controllen > 0) {
                atomic_store(&gso_active, 0);
                counter_add(&gso_fallbacks, 1);
                cursor = starts[done];
                rebuild = true;
            } else {
                errors++;
                dropped_datagrams += remaining_datagrams(failed, starts[done].offset);
                cursor.message = starts[done].message + 1;
                cursor.offset = 0;
                rebuild = true;
            }
        }
        if (!rebuild) cursor = fill;
    }
    counter_add(&sock->messages_sent, (uint64_t)completed);
    counter_add(&sock->datagrams_sent, datagrams);
    counter_add(&sock->bytes_sent, bytes);
    if (dropped_messages > 0) counter_add(&sock->messages_dropped, dropped_messages);
    if (dropped_datagrams > 0) counter_add(&sock->datagrams_dropped, dropped_datagrams);
    if (errors > 0) counter_add(&sock->send_errors, errors);
    return completed;
}

static void barrier_announce(void) {
    atomic_fetch_add(&barrier_epoch, 1);
    if (atomic_load(&barrier_sleepers) > 0)
        syscall(SYS_futex, &barrier_epoch, FUTEX_WAKE_PRIVATE, INT_MAX, NULL, NULL, 0);
}

static _Atomic int64_t *published_tick(int w, bool bus) {
    return bus ? &workers[w].bus_published : &workers[w].board_published;
}

static bool all_published(int64_t tick, bool bus) {
    for (int w = 0; w < worker_count; w++) {
        if (atomic_load(&workers[w].absent)) continue;
        if (atomic_load(published_tick(w, bus)) < tick) return false;
    }
    return true;
}

static void cpu_relax(void) {
#if defined(__x86_64__) || defined(__i386__)
    __builtin_ia32_pause();
#elif defined(__aarch64__)
    __asm__ __volatile__("yield");
#endif
}

static void barrier_wait(worker_state *self, int64_t tick, bool bus) {
    if (all_published(tick, bus)) return;
    for (int round = 0; round < BARRIER_SPIN_ROUNDS; round++) {
        cpu_relax();
        if (all_published(tick, bus)) return;
    }
    int64_t began = shim_clock_now_ns();
    int64_t give_up = began + BARRIER_TIMEOUT_NS;
    for (;;) {
        uint32_t epoch = atomic_load(&barrier_epoch);
        if (all_published(tick, bus)) break;
        int64_t left = give_up - shim_clock_now_ns();
        if (left <= 0) {
            for (int w = 0; w < worker_count; w++)
                if (atomic_load(published_tick(w, bus)) < tick) atomic_store(&workers[w].absent, 1);
            counter_add(&self->barrier_timeouts, 1);
            barrier_announce();
            break;
        }
        struct timespec timeout = { left / 1000000000, left % 1000000000 };
        atomic_fetch_add(&barrier_sleepers, 1);
        syscall(SYS_futex, &barrier_epoch, FUTEX_WAIT_PRIVATE, epoch, &timeout, NULL, 0);
        atomic_fetch_sub(&barrier_sleepers, 1);
    }
    counter_raise(&self->worst_barrier_wait_ns, (uint64_t)(shim_clock_now_ns() - began));
}

void shim_board_publish(int64_t worker_index, int64_t tick, const_row_slice rows) {
    if (!worker_valid(worker_index) || tick < 0) return;
    worker_state *self = &workers[worker_index];
    board_page *page = &board_pages[worker_index][self->board_next_page];
    self->board_next_page ^= 1;
    int64_t count = rows.len;
    if (count > BOARD_ROWS_PER_WORKER) {
        counter_add(&self->board_rows_dropped, (uint64_t)(count - BOARD_ROWS_PER_WORKER));
        count = BOARD_ROWS_PER_WORKER;
    }
    atomic_store(&page->tick, TICK_WRITING);
    memcpy(page->rows, rows.data, (size_t)count * ROW_BYTES);
    page->count = count;
    atomic_store(&page->tick, tick);
    atomic_store(&self->board_published, tick);
    atomic_store(&self->absent, 0);
    barrier_announce();
}

int64_t shim_board_collect(int64_t worker_index, int64_t tick, row_slice out) {
    if (!worker_valid(worker_index) || tick < 0) return 0;
    worker_state *self = &workers[worker_index];
    barrier_wait(self, tick, false);
    int64_t total = 0;
    for (int w = 0; w < worker_count; w++) {
        bool found = false;
        for (int p = 0; p < 2 && !found; p++) {
            board_page *page = &board_pages[w][p];
            if (atomic_load(&page->tick) != tick) continue;
            int64_t count = page->count;
            if (count < 0 || count > BOARD_ROWS_PER_WORKER) continue;
            if (count > out.len - total) {
                counter_add(&self->board_rows_dropped, (uint64_t)(count - (out.len - total)));
                count = out.len - total;
            }
            memcpy(out.data + total * ROW_BYTES, page->rows, (size_t)count * ROW_BYTES);
            if (atomic_load(&page->tick) != tick) continue;
            total += count;
            found = true;
        }
        if (!found) counter_add(&self->board_rows_missing, 1);
    }
    return total;
}

void shim_bus_publish(int64_t worker_index, int64_t tick, const_byte_slice bytes) {
    if (!worker_valid(worker_index) || tick < 0) return;
    worker_state *self = &workers[worker_index];
    bus_page *page = &bus_pages[worker_index][self->bus_next_page];
    self->bus_next_page ^= 1;
    int64_t count = bytes.len;
    if (count > BUS_BYTES_PER_WORKER) {
        counter_add(&self->bus_bytes_dropped, (uint64_t)(count - BUS_BYTES_PER_WORKER));
        count = BUS_BYTES_PER_WORKER;
    }
    atomic_store(&page->tick, TICK_WRITING);
    memcpy(page->bytes, bytes.data, (size_t)count);
    page->count = count;
    atomic_store(&page->tick, tick);
    atomic_store(&self->bus_published, tick);
    atomic_store(&self->absent, 0);
    barrier_announce();
}

int64_t shim_bus_collect(int64_t worker_index, int64_t tick, byte_slice out) {
    if (!worker_valid(worker_index) || tick < 0) return 0;
    worker_state *self = &workers[worker_index];
    barrier_wait(self, tick, true);
    int64_t total = 0;
    for (int w = 0; w < worker_count; w++) {
        for (int p = 0; p < 2; p++) {
            bus_page *page = &bus_pages[w][p];
            if (atomic_load(&page->tick) != tick) continue;
            int64_t count = page->count;
            if (count < 0 || count > BUS_BYTES_PER_WORKER) continue;
            if (count > out.len - total) {
                counter_add(&self->bus_bytes_dropped, (uint64_t)(count - (out.len - total)));
                count = out.len - total;
            }
            memcpy(out.data + total, page->bytes, (size_t)count);
            if (atomic_load(&page->tick) != tick) continue;
            total += count;
            break;
        }
    }
    return total;
}

static uint32_t directory_lock(directory_entry *entry) {
    for (;;) {
        uint32_t sequence = atomic_load(&entry->sequence);
        if ((sequence & 1) == 0 && atomic_compare_exchange_weak(&entry->sequence, &sequence, sequence + 1))
            return sequence + 1;
        cpu_relax();
    }
}

bool shim_dir_put(uint32_t id, const_byte_slice name) {
    if (name.len < 0 || name.len > DIRECTORY_NAME_BYTES) return false;
    uint64_t halves[2] = { 0, 0 };
    memcpy(halves, name.data, (size_t)name.len);
    directory_entry *entry = &directory[id & (DIRECTORY_ENTRIES - 1)];
    uint32_t locked = directory_lock(entry);
    atomic_store_explicit(&entry->id, id, memory_order_relaxed);
    atomic_store_explicit(&entry->name_length, (uint32_t)name.len, memory_order_relaxed);
    atomic_store_explicit(&entry->name_low, halves[0], memory_order_relaxed);
    atomic_store_explicit(&entry->name_high, halves[1], memory_order_relaxed);
    atomic_store_explicit(&entry->card_length, 0, memory_order_relaxed);
    atomic_store_explicit(&entry->occupied, 1, memory_order_relaxed);
    atomic_store(&entry->sequence, locked + 1);
    return true;
}

void shim_dir_remove(uint32_t id) {
    directory_entry *entry = &directory[id & (DIRECTORY_ENTRIES - 1)];
    uint32_t locked = directory_lock(entry);
    if (atomic_load_explicit(&entry->id, memory_order_relaxed) == id)
        atomic_store_explicit(&entry->occupied, 0, memory_order_relaxed);
    atomic_store(&entry->sequence, locked + 1);
}

int64_t shim_dir_get(uint32_t id, byte_slice out) {
    directory_entry *entry = &directory[id & (DIRECTORY_ENTRIES - 1)];
    for (;;) {
        uint32_t before = atomic_load(&entry->sequence);
        if (before & 1) { cpu_relax(); continue; }
        uint32_t stored_id = atomic_load_explicit(&entry->id, memory_order_relaxed);
        uint32_t length = atomic_load_explicit(&entry->name_length, memory_order_relaxed);
        uint32_t occupied = atomic_load_explicit(&entry->occupied, memory_order_relaxed);
        uint64_t halves[2];
        halves[0] = atomic_load_explicit(&entry->name_low, memory_order_relaxed);
        halves[1] = atomic_load_explicit(&entry->name_high, memory_order_relaxed);
        if (atomic_load(&entry->sequence) != before) continue;
        if (!occupied || stored_id != id) return -1;
        if (length > DIRECTORY_NAME_BYTES) length = DIRECTORY_NAME_BYTES;
        if ((int64_t)length > out.len) length = (uint32_t)out.len;
        memcpy(out.data, halves, length);
        return length;
    }
}

bool shim_dir_card(uint32_t id, const_byte_slice card) {
    if (card.len < 1 || card.len > DIRECTORY_CARD_BYTES) return false;
    uint64_t words[DIRECTORY_CARD_WORDS] = { 0, 0, 0 };
    memcpy(words, card.data, (size_t)card.len);
    directory_entry *entry = &directory[id & (DIRECTORY_ENTRIES - 1)];
    uint32_t locked = directory_lock(entry);
    bool present = atomic_load_explicit(&entry->occupied, memory_order_relaxed) != 0
        && atomic_load_explicit(&entry->id, memory_order_relaxed) == id;
    if (present) {
        for (int k = 0; k < DIRECTORY_CARD_WORDS; k++) atomic_store_explicit(&entry->card[k], words[k], memory_order_relaxed);
        atomic_store_explicit(&entry->card_length, (uint32_t)card.len, memory_order_relaxed);
    }
    atomic_store(&entry->sequence, locked + 1);
    return present;
}

int64_t shim_dir_cards(const_id_slice ids, byte_slice out) {
    int64_t done = 0;
    int64_t at = 0;
    while (done < ids.len && at + DIRECTORY_CARD_BYTES <= out.len) {
        if (done + DIRECTORY_AHEAD < ids.len) __builtin_prefetch(&directory[ids.data[done + DIRECTORY_AHEAD] & (DIRECTORY_ENTRIES - 1)]);
        uint32_t id = ids.data[done];
        directory_entry *entry = &directory[id & (DIRECTORY_ENTRIES - 1)];
        uint64_t words[DIRECTORY_CARD_WORDS];
        uint32_t length;
        bool present;
        for (;;) {
            uint32_t before = atomic_load(&entry->sequence);
            if (before & 1) { cpu_relax(); continue; }
            present = atomic_load_explicit(&entry->occupied, memory_order_relaxed) != 0
                && atomic_load_explicit(&entry->id, memory_order_relaxed) == id;
            length = atomic_load_explicit(&entry->card_length, memory_order_relaxed);
            for (int k = 0; k < DIRECTORY_CARD_WORDS; k++) words[k] = atomic_load_explicit(&entry->card[k], memory_order_relaxed);
            if (atomic_load(&entry->sequence) == before) break;
        }
        if (!present || length < 1 || length > DIRECTORY_CARD_BYTES) break;
        memcpy(out.data + at, words, DIRECTORY_CARD_BYTES);
        at += length;
        done++;
    }
    return (done << 32) | at;
}

void shim_stats_read(stats_snapshot *out) {
    stats_snapshot total;
    memset(&total, 0, sizeof total);
    for (int i = 0; i < socket_count; i++) {
        socket_state *sock = &sockets[i];
        total.datagrams_received += counter_read(&sock->datagrams_received);
        total.bytes_received += counter_read(&sock->bytes_received);
        total.datagrams_truncated += counter_read(&sock->datagrams_truncated);
        total.messages_sent += counter_read(&sock->messages_sent);
        total.datagrams_sent += counter_read(&sock->datagrams_sent);
        total.bytes_sent += counter_read(&sock->bytes_sent);
        total.messages_dropped += counter_read(&sock->messages_dropped);
        total.datagrams_dropped += counter_read(&sock->datagrams_dropped);
        total.send_errors += counter_read(&sock->send_errors);
    }
    for (int w = 0; w < MAX_WORKERS; w++) {
        worker_state *worker = &workers[w];
        uint64_t lateness = counter_read(&worker->worst_tick_lateness_ns);
        uint64_t waited = counter_read(&worker->worst_barrier_wait_ns);
        if (lateness > total.worst_tick_lateness_ns) total.worst_tick_lateness_ns = lateness;
        if (waited > total.worst_barrier_wait_ns) total.worst_barrier_wait_ns = waited;
        total.barrier_timeouts += counter_read(&worker->barrier_timeouts);
        total.board_rows_dropped += counter_read(&worker->board_rows_dropped);
        total.board_rows_missing += counter_read(&worker->board_rows_missing);
        total.bus_bytes_dropped += counter_read(&worker->bus_bytes_dropped);
    }
    total.gso_active = (uint64_t)atomic_load(&gso_active);
    total.gso_fallbacks = counter_read(&gso_fallbacks);
    total.ticks_skipped = counter_read(&ticks_skipped);
    memcpy(out, &total, sizeof total);
}

void shim_stats_reset(void) {
    for (int i = 0; i < socket_count; i++) {
        int fd = sockets[i].fd;
        memset(&sockets[i], 0, sizeof sockets[i]);
        sockets[i].fd = fd;
    }
    for (int w = 0; w < MAX_WORKERS; w++) {
        worker_state *worker = &workers[w];
        atomic_store(&worker->worst_tick_lateness_ns, 0);
        atomic_store(&worker->worst_barrier_wait_ns, 0);
        atomic_store(&worker->barrier_timeouts, 0);
        atomic_store(&worker->board_rows_dropped, 0);
        atomic_store(&worker->board_rows_missing, 0);
        atomic_store(&worker->bus_bytes_dropped, 0);
    }
    atomic_store(&gso_fallbacks, 0);
    atomic_store(&ticks_skipped, 0);
}

typedef struct __attribute__((packed)) {
    int64_t user_us;
    int64_t system_us;
    int64_t voluntary;
    int64_t involuntary;
    int64_t cpu;
} thread_usage;

typedef struct {
    bool ok;
    uint64_t total[8];
    uint64_t busy[DIAG_CPUS];
    uint64_t irq[DIAG_CPUS];
    uint64_t steal[DIAG_CPUS];
    uint64_t present;
} cpu_sample;

typedef struct { bool ok; uint64_t value[3]; } softnet_sample;
typedef struct { bool ok; uint64_t value[4]; } udp_sample;
typedef struct { bool ok; uint64_t value[2]; } softirq_sample;

typedef struct {
    cpu_sample cpu;
    softnet_sample softnet;
    udp_sample udp;
    softirq_sample softirq;
} sys_sample;

typedef struct { char *data; int64_t room; int64_t used; } text_out;

static const char *const UDP_FIELDS[4] = { "InErrors", "RcvbufErrors", "SndbufErrors", "OutDatagrams" };

static sys_sample sys_previous;

int64_t shim_cpu_now(void) {
    return sched_getcpu();
}

void shim_thread_usage(thread_usage *out) {
    thread_usage usage;
    memset(&usage, 0, sizeof usage);
    struct rusage spent;
    if (getrusage(RUSAGE_THREAD, &spent) == 0) {
        usage.user_us = (int64_t)spent.ru_utime.tv_sec * 1000000 + spent.ru_utime.tv_usec;
        usage.system_us = (int64_t)spent.ru_stime.tv_sec * 1000000 + spent.ru_stime.tv_usec;
        usage.voluntary = spent.ru_nvcsw;
        usage.involuntary = spent.ru_nivcsw;
    }
    usage.cpu = sched_getcpu();
    memcpy(out, &usage, sizeof usage);
}

static void text_add(text_out *out, const char *format, ...) __attribute__((format(printf, 2, 3)));

static void text_add(text_out *out, const char *format, ...) {
    int64_t left = out->room - out->used;
    if (left <= 1) return;
    va_list arguments;
    va_start(arguments, format);
    int wrote = vsnprintf(out->data + out->used, (size_t)left, format, arguments);
    va_end(arguments);
    if (wrote < 0) return;
    out->used += wrote < left ? wrote : left - 1;
}

static int64_t diag_read(const_byte_slice root, const char *path, char *buffer, int64_t room) {
    buffer[0] = 0;
    char full[DIAG_PATH_BYTES];
    size_t tail = strlen(path);
    if (root.len < 0 || (size_t)root.len + tail + 1 > sizeof full) return 0;
    if (root.len > 0) memcpy(full, root.data, (size_t)root.len);
    memcpy(full + root.len, path, tail + 1);
    int fd = open(full, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return 0;
    int64_t used = 0;
    while (used < room - 1) {
        ssize_t got = read(fd, buffer + used, (size_t)(room - 1 - used));
        if (got <= 0) break;
        used += got;
    }
    close(fd);
    buffer[used] = 0;
    return used;
}

static bool diag_exists(const_byte_slice root, const char *path) {
    char full[DIAG_PATH_BYTES];
    size_t tail = strlen(path);
    if (root.len < 0 || (size_t)root.len + tail + 1 > sizeof full) return false;
    if (root.len > 0) memcpy(full, root.data, (size_t)root.len);
    memcpy(full + root.len, path, tail + 1);
    return access(full, F_OK) == 0;
}

static const char *line_next(const char *at) {
    const char *end = strchr(at, '\n');
    return end ? end + 1 : at + strlen(at);
}

static bool number_next(const char **at, int base, uint64_t *value) {
    const char *p = *at;
    while (*p == ' ' || *p == '\t') p++;
    char *end;
    errno = 0;
    unsigned long long parsed = strtoull(p, &end, base);
    if (end == p || *p == '-' || *p == '+') return false;
    *at = end;
    *value = parsed;
    return true;
}

static int64_t word_next(const char **at, char *word, int64_t room) {
    const char *p = *at;
    while (*p == ' ' || *p == '\t') p++;
    int64_t length = 0;
    while (*p && *p != ' ' && *p != '\t' && *p != '\n') {
        if (length < room - 1) word[length++] = *p;
        p++;
    }
    word[length] = 0;
    *at = p;
    return length;
}

static void cpu_sample_read(const_byte_slice root, cpu_sample *out) {
    char text[DIAG_FILE_BYTES];
    memset(out, 0, sizeof *out);
    if (diag_read(root, "/proc/stat", text, sizeof text) == 0) return;
    for (const char *line = text; *line; line = line_next(line)) {
        if (strncmp(line, "cpu", 3) != 0) continue;
        const char *at = line + 3;
        uint64_t index = 0;
        bool whole = *at == ' ';
        if (!whole && !number_next(&at, 10, &index)) continue;
        uint64_t field[8] = { 0 };
        int count = 0;
        while (count < 8 && number_next(&at, 10, &field[count])) count++;
        if (count < 4) continue;
        if (whole) {
            memcpy(out->total, field, sizeof field);
            out->ok = true;
        } else if (index < DIAG_CPUS) {
            out->busy[index] = field[0] + field[1] + field[2];
            out->irq[index] = field[5] + field[6];
            out->steal[index] = field[7];
            out->present |= 1ull << index;
        }
    }
}

static void softnet_sample_read(const_byte_slice root, softnet_sample *out) {
    char text[DIAG_FILE_BYTES];
    memset(out, 0, sizeof *out);
    if (diag_read(root, "/proc/net/softnet_stat", text, sizeof text) == 0) return;
    for (const char *line = text; *line; line = line_next(line)) {
        const char *at = line;
        uint64_t field[3];
        if (!number_next(&at, 16, &field[0]) || !number_next(&at, 16, &field[1]) || !number_next(&at, 16, &field[2])) continue;
        for (int i = 0; i < 3; i++) out->value[i] += field[i];
        out->ok = true;
    }
}

static void udp_sample_read(const_byte_slice root, udp_sample *out) {
    char text[DIAG_FILE_BYTES];
    memset(out, 0, sizeof *out);
    if (diag_read(root, "/proc/net/snmp", text, sizeof text) == 0) return;
    const char *names = NULL;
    const char *values = NULL;
    for (const char *line = text; *line; line = line_next(line)) {
        if (strncmp(line, "Udp:", 4) != 0) continue;
        if (!names) names = line + 4;
        else { values = line + 4; break; }
    }
    if (!names || !values) return;
    for (;;) {
        char name[DIAG_WORD_BYTES];
        uint64_t value;
        if (word_next(&names, name, sizeof name) == 0 || !number_next(&values, 10, &value)) break;
        for (int i = 0; i < 4; i++) {
            if (strcmp(name, UDP_FIELDS[i]) == 0) { out->value[i] = value; out->ok = true; }
        }
    }
}

static void softirq_sample_read(const_byte_slice root, softirq_sample *out) {
    char text[DIAG_FILE_BYTES];
    memset(out, 0, sizeof *out);
    if (diag_read(root, "/proc/softirqs", text, sizeof text) == 0) return;
    for (const char *line = text; *line; line = line_next(line)) {
        const char *at = line;
        char name[DIAG_WORD_BYTES];
        word_next(&at, name, sizeof name);
        int slot = strcmp(name, "NET_TX:") == 0 ? 0 : strcmp(name, "NET_RX:") == 0 ? 1 : -1;
        if (slot < 0) continue;
        uint64_t value;
        while (number_next(&at, 10, &value)) out->value[slot] += value;
        out->ok = true;
    }
}

static uint64_t grown(bool comparable, uint64_t now, uint64_t before) {
    return comparable && now > before ? now - before : 0;
}

int64_t shim_sys_line(const_byte_slice root, byte_slice line) {
    if (!line.data || line.len < 2) return 0;
    sys_sample now;
    cpu_sample_read(root, &now.cpu);
    softnet_sample_read(root, &now.softnet);
    udp_sample_read(root, &now.udp);
    softirq_sample_read(root, &now.softirq);
    const sys_sample *before = &sys_previous;
    text_out out = { (char *)line.data, line.len, 0 };
    bool same = now.cpu.ok && before->cpu.ok;
    text_add(&out, "cpu u%llu n%llu s%llu i%llu w%llu hi%llu si%llu st%llu |",
        (unsigned long long)grown(same, now.cpu.total[0], before->cpu.total[0]),
        (unsigned long long)grown(same, now.cpu.total[1], before->cpu.total[1]),
        (unsigned long long)grown(same, now.cpu.total[2], before->cpu.total[2]),
        (unsigned long long)grown(same, now.cpu.total[3], before->cpu.total[3]),
        (unsigned long long)grown(same, now.cpu.total[4], before->cpu.total[4]),
        (unsigned long long)grown(same, now.cpu.total[5], before->cpu.total[5]),
        (unsigned long long)grown(same, now.cpu.total[6], before->cpu.total[6]),
        (unsigned long long)grown(same, now.cpu.total[7], before->cpu.total[7]));
    for (int i = 0; i < DIAG_CPUS; i++) {
        if (!(now.cpu.present >> i & 1)) continue;
        bool known = same && (before->cpu.present >> i & 1);
        text_add(&out, " c%d %llu/%llu/%llu", i,
            (unsigned long long)grown(known, now.cpu.busy[i], before->cpu.busy[i]),
            (unsigned long long)grown(known, now.cpu.irq[i], before->cpu.irq[i]),
            (unsigned long long)grown(known, now.cpu.steal[i], before->cpu.steal[i]));
    }
    same = now.softnet.ok && before->softnet.ok;
    text_add(&out, " | softnet p%llu d%llu sq%llu",
        (unsigned long long)grown(same, now.softnet.value[0], before->softnet.value[0]),
        (unsigned long long)grown(same, now.softnet.value[1], before->softnet.value[1]),
        (unsigned long long)grown(same, now.softnet.value[2], before->softnet.value[2]));
    same = now.udp.ok && before->udp.ok;
    text_add(&out, " | udp ie%llu rbe%llu sbe%llu out%llu",
        (unsigned long long)grown(same, now.udp.value[0], before->udp.value[0]),
        (unsigned long long)grown(same, now.udp.value[1], before->udp.value[1]),
        (unsigned long long)grown(same, now.udp.value[2], before->udp.value[2]),
        (unsigned long long)grown(same, now.udp.value[3], before->udp.value[3]));
    same = now.softirq.ok && before->softirq.ok;
    text_add(&out, " | softirq tx%llu rx%llu",
        (unsigned long long)grown(same, now.softirq.value[0], before->softirq.value[0]),
        (unsigned long long)grown(same, now.softirq.value[1], before->softirq.value[1]));
    sys_previous = now;
    return out.used;
}

static void word_add(text_out *out, const char *label, const char *text, int64_t length) {
    while (length > 0 && (text[length - 1] == '\n' || text[length - 1] == ' ' || text[length - 1] == '\t')) length--;
    while (length > 0 && (*text == ' ' || *text == '\t')) { text++; length--; }
    if (length > DIAG_WORD_BYTES) length = DIAG_WORD_BYTES;
    for (int64_t i = 0; i < length; i++) {
        if (text[i] == '\n' || text[i] == 0) { length = i; break; }
    }
    if (length <= 0) { text_add(out, "%s ?", label); return; }
    text_add(out, "%s %.*s", label, (int)length, text);
}

static void file_add(text_out *out, const char *label, const_byte_slice root, const char *path) {
    char text[DIAG_PATH_BYTES];
    int64_t length = diag_read(root, path, text, sizeof text);
    word_add(out, label, text, length);
}

static void device_file_add(text_out *out, const char *label, const_byte_slice root, const char *device, const char *leaf) {
    char path[DIAG_PATH_BYTES];
    if (!device[0]) { text_add(out, "%s ?", label); return; }
    snprintf(path, sizeof path, "/sys/class/net/%s/%s", device, leaf);
    file_add(out, label, root, path);
}

static void queues_add(text_out *out, const char *label, const_byte_slice root, const char *device, const char *kind) {
    int count = 0;
    while (device[0] && count < DIAG_QUEUES_MAX) {
        char path[DIAG_PATH_BYTES];
        snprintf(path, sizeof path, "/sys/class/net/%s/queues/%s-%d", device, kind, count);
        if (!diag_exists(root, path)) break;
        count++;
    }
    if (count == 0) text_add(out, "%s ?", label);
    else text_add(out, "%s %d", label, count);
}

static void route_device(const_byte_slice root, char *device, int64_t room) {
    char text[DIAG_FILE_BYTES];
    device[0] = 0;
    if (diag_read(root, "/proc/net/route", text, sizeof text) == 0) return;
    for (const char *line = line_next(text); *line; line = line_next(line)) {
        const char *at = line;
        char name[DIAG_WORD_BYTES];
        char destination[DIAG_WORD_BYTES];
        if (word_next(&at, name, sizeof name) == 0 || word_next(&at, destination, sizeof destination) == 0) continue;
        if (strcmp(destination, "00000000") != 0 || strchr(name, '/') || name[0] == '.') continue;
        snprintf(device, (size_t)room, "%s", name);
        return;
    }
}

static void model_add(text_out *out, const_byte_slice root) {
    char text[DIAG_FILE_BYTES];
    diag_read(root, "/proc/cpuinfo", text, sizeof text);
    for (const char *line = text; *line; line = line_next(line)) {
        if (strncmp(line, "model name", 10) != 0) continue;
        const char *colon = strchr(line, ':');
        const char *end = line_next(line);
        if (!colon || colon >= end) break;
        word_add(out, "model", colon + 1, end - colon - 1);
        return;
    }
    text_add(out, "model ?");
}

static void thp_add(text_out *out, const_byte_slice root) {
    char text[DIAG_PATH_BYTES];
    diag_read(root, "/sys/kernel/mm/transparent_hugepage/enabled", text, sizeof text);
    const char *open = strchr(text, '[');
    const char *close = open ? strchr(open, ']') : NULL;
    if (!close) { text_add(out, "thp ?"); return; }
    word_add(out, "thp", open + 1, close - open - 1);
}

static void socket_option_add(text_out *out, const char *label, int option) {
    int value = 0;
    socklen_t length = sizeof value;
    if (socket_count < 1 || getsockopt(sockets[0].fd, SOL_SOCKET, option, &value, &length) != 0) { text_add(out, "%s ?", label); return; }
    text_add(out, "%s %d", label, value);
}

int64_t shim_env_line(const_byte_slice root, int64_t which, byte_slice line) {
    if (!line.data || line.len < 2) return 0;
    text_out out = { (char *)line.data, line.len, 0 };
    if (which == 0) {
        struct utsname names;
        if (uname(&names) == 0) word_add(&out, "kernel", names.release, (int64_t)strlen(names.release));
        else text_add(&out, "kernel ?");
        long online = sysconf(_SC_NPROCESSORS_ONLN);
        if (online > 0) text_add(&out, " | cpus %ld", online);
        else text_add(&out, " | cpus ?");
        cpu_set_t allowed;
        if (sched_getaffinity(0, sizeof allowed, &allowed) == 0) text_add(&out, " allowed %d", CPU_COUNT(&allowed));
        else text_add(&out, " allowed ?");
        text_add(&out, " | ");
        model_add(&out, root);
        text_add(&out, " | ");
        file_add(&out, "siblings0", root, "/sys/devices/system/cpu/cpu0/topology/thread_siblings_list");
        text_add(&out, " | ");
        thp_add(&out, root);
        return out.used;
    }
    if (which == 1) {
        char device[DIAG_WORD_BYTES];
        route_device(root, device, sizeof device);
        word_add(&out, "dev", device, (int64_t)strlen(device));
        text_add(&out, " ");
        queues_add(&out, "txq", root, device, "tx");
        text_add(&out, " ");
        queues_add(&out, "rxq", root, device, "rx");
        text_add(&out, " ");
        device_file_add(&out, "mtu", root, device, "mtu");
        text_add(&out, " ");
        device_file_add(&out, "txqlen", root, device, "tx_queue_len");
        text_add(&out, " | ");
        file_add(&out, "qdisc", root, "/proc/sys/net/core/default_qdisc");
        text_add(&out, " ");
        file_add(&out, "wmem_max", root, "/proc/sys/net/core/wmem_max");
        text_add(&out, " ");
        file_add(&out, "rmem_max", root, "/proc/sys/net/core/rmem_max");
        text_add(&out, " | ");
        socket_option_add(&out, "sndbuf", SO_SNDBUF);
        text_add(&out, " ");
        socket_option_add(&out, "rcvbuf", SO_RCVBUF);
        return out.used;
    }
    return 0;
}

#if defined(__clang__)
#pragma clang fp contract(off)
#elif defined(__GNUC__)
#pragma GCC optimize("fp-contract=off")
#endif

static int simd_level = SIMD_NONE;

int64_t shim_simd_supported(void) {
#if defined(__x86_64__)
    __builtin_cpu_init();
    if (!__builtin_cpu_supports("avx2") || !__builtin_cpu_supports("bmi2") || !__builtin_cpu_supports("popcnt")) return SIMD_NONE;
    if (__builtin_cpu_supports("avx512f") && __builtin_cpu_supports("avx512vl")) return SIMD_AVX512;
    return SIMD_AVX2;
#else
    return SIMD_NONE;
#endif
}

int64_t shim_simd_set(int64_t wanted) {
    int64_t supported = shim_simd_supported();
    int64_t level = wanted < SIMD_NONE ? SIMD_NONE : wanted > supported ? supported : wanted;
    simd_level = (int)level;
    return level;
}

static int64_t inside_plain(const float *xs, const float *ys, int64_t from, int64_t count, float x, float y, float limit, uint32_t *out, int64_t filled) {
    for (int64_t i = from; i < count; i++) {
        float dx = xs[i] - x;
        float dy = ys[i] - y;
        out[filled] = (uint32_t)i;
        filled += dx * dx + dy * dy <= limit;
    }
    return filled;
}

static int64_t changed_plain(const float *xs, const float *ys, const float *old_xs, const float *old_ys, int64_t from, int64_t count,
                             float x, float y, float old_x, float old_y, float limit, uint32_t *out, int64_t filled) {
    for (int64_t i = from; i < count; i++) {
        float dx = xs[i] - x;
        float dy = ys[i] - y;
        float old_dx = old_xs[i] - old_x;
        float old_dy = old_ys[i] - old_y;
        uint32_t now = dx * dx + dy * dy <= limit;
        uint32_t before = old_dx * old_dx + old_dy * old_dy <= limit;
        out[filled] = (uint32_t)i | (now ? PICK_NOW : 0);
        filled += now ^ before;
    }
    return filled;
}

#if defined(__x86_64__)
#define TARGET_AVX2 __attribute__((target("avx2,bmi2,popcnt")))
#define TARGET_AVX512 __attribute__((target("avx512f,avx512vl,avx2,bmi2,popcnt")))

TARGET_AVX2 static inline __m256i packed_lanes(uint32_t mask) {
    uint64_t spread = _pdep_u64(mask, 0x0101010101010101ull) * 0xFF;
    uint64_t lanes = _pext_u64(0x0706050403020100ull, spread);
    return _mm256_cvtepu8_epi32(_mm_cvtsi64_si128((long long)lanes));
}

TARGET_AVX2 static int64_t inside_avx2(const float *xs, const float *ys, int64_t count, float x, float y, float limit, uint32_t *out) {
    __m256 centre_x = _mm256_set1_ps(x);
    __m256 centre_y = _mm256_set1_ps(y);
    __m256 reach = _mm256_set1_ps(limit);
    __m256i lane = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    __m256i stride = _mm256_set1_epi32(PICK_LANES);
    int64_t filled = 0;
    int64_t i = 0;
    for (; i + PICK_LANES <= count; i += PICK_LANES) {
        __m256 dx = _mm256_sub_ps(_mm256_loadu_ps(xs + i), centre_x);
        __m256 dy = _mm256_sub_ps(_mm256_loadu_ps(ys + i), centre_y);
        __m256 squared = _mm256_add_ps(_mm256_mul_ps(dx, dx), _mm256_mul_ps(dy, dy));
        uint32_t mask = (uint32_t)_mm256_movemask_ps(_mm256_cmp_ps(squared, reach, _CMP_LE_OQ));
        _mm256_storeu_si256((__m256i *)(out + filled), _mm256_permutevar8x32_epi32(lane, packed_lanes(mask)));
        filled += _mm_popcnt_u32(mask);
        lane = _mm256_add_epi32(lane, stride);
    }
    return inside_plain(xs, ys, i, count, x, y, limit, out, filled);
}

TARGET_AVX2 static int64_t changed_avx2(const float *xs, const float *ys, const float *old_xs, const float *old_ys, int64_t count,
                                        float x, float y, float old_x, float old_y, float limit, uint32_t *out) {
    __m256 centre_x = _mm256_set1_ps(x);
    __m256 centre_y = _mm256_set1_ps(y);
    __m256 old_centre_x = _mm256_set1_ps(old_x);
    __m256 old_centre_y = _mm256_set1_ps(old_y);
    __m256 reach = _mm256_set1_ps(limit);
    __m256i lane = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    __m256i stride = _mm256_set1_epi32(PICK_LANES);
    __m256i flag = _mm256_set1_epi32((int)PICK_NOW);
    int64_t filled = 0;
    int64_t i = 0;
    for (; i + PICK_LANES <= count; i += PICK_LANES) {
        __m256 dx = _mm256_sub_ps(_mm256_loadu_ps(xs + i), centre_x);
        __m256 dy = _mm256_sub_ps(_mm256_loadu_ps(ys + i), centre_y);
        __m256 old_dx = _mm256_sub_ps(_mm256_loadu_ps(old_xs + i), old_centre_x);
        __m256 old_dy = _mm256_sub_ps(_mm256_loadu_ps(old_ys + i), old_centre_y);
        __m256 now = _mm256_cmp_ps(_mm256_add_ps(_mm256_mul_ps(dx, dx), _mm256_mul_ps(dy, dy)), reach, _CMP_LE_OQ);
        __m256 before = _mm256_cmp_ps(_mm256_add_ps(_mm256_mul_ps(old_dx, old_dx), _mm256_mul_ps(old_dy, old_dy)), reach, _CMP_LE_OQ);
        uint32_t mask = (uint32_t)_mm256_movemask_ps(_mm256_xor_ps(now, before));
        if (mask != 0) {
            __m256i marked = _mm256_or_si256(lane, _mm256_and_si256(_mm256_castps_si256(now), flag));
            _mm256_storeu_si256((__m256i *)(out + filled), _mm256_permutevar8x32_epi32(marked, packed_lanes(mask)));
            filled += _mm_popcnt_u32(mask);
        }
        lane = _mm256_add_epi32(lane, stride);
    }
    return changed_plain(xs, ys, old_xs, old_ys, i, count, x, y, old_x, old_y, limit, out, filled);
}

TARGET_AVX512 static int64_t inside_avx512(const float *xs, const float *ys, int64_t count, float x, float y, float limit, uint32_t *out) {
    __m256 centre_x = _mm256_set1_ps(x);
    __m256 centre_y = _mm256_set1_ps(y);
    __m256 reach = _mm256_set1_ps(limit);
    __m256i lane = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    __m256i stride = _mm256_set1_epi32(PICK_LANES);
    int64_t filled = 0;
    for (int64_t i = 0; i < count; i += PICK_LANES) {
        int64_t left = count - i;
        __mmask8 live = left >= PICK_LANES ? (__mmask8)0xFF : (__mmask8)((1u << left) - 1);
        __m256 dx = _mm256_sub_ps(_mm256_maskz_loadu_ps(live, xs + i), centre_x);
        __m256 dy = _mm256_sub_ps(_mm256_maskz_loadu_ps(live, ys + i), centre_y);
        __m256 squared = _mm256_add_ps(_mm256_mul_ps(dx, dx), _mm256_mul_ps(dy, dy));
        __mmask8 mask = _mm256_mask_cmp_ps_mask(live, squared, reach, _CMP_LE_OQ);
        _mm256_storeu_si256((__m256i *)(out + filled), _mm256_maskz_compress_epi32(mask, lane));
        filled += _mm_popcnt_u32(mask);
        lane = _mm256_add_epi32(lane, stride);
    }
    return filled;
}

TARGET_AVX512 static int64_t changed_avx512(const float *xs, const float *ys, const float *old_xs, const float *old_ys, int64_t count,
                                            float x, float y, float old_x, float old_y, float limit, uint32_t *out) {
    __m256 centre_x = _mm256_set1_ps(x);
    __m256 centre_y = _mm256_set1_ps(y);
    __m256 old_centre_x = _mm256_set1_ps(old_x);
    __m256 old_centre_y = _mm256_set1_ps(old_y);
    __m256 reach = _mm256_set1_ps(limit);
    __m256i lane = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    __m256i stride = _mm256_set1_epi32(PICK_LANES);
    __m256i flag = _mm256_set1_epi32((int)PICK_NOW);
    int64_t filled = 0;
    for (int64_t i = 0; i < count; i += PICK_LANES) {
        int64_t left = count - i;
        __mmask8 live = left >= PICK_LANES ? (__mmask8)0xFF : (__mmask8)((1u << left) - 1);
        __m256 dx = _mm256_sub_ps(_mm256_maskz_loadu_ps(live, xs + i), centre_x);
        __m256 dy = _mm256_sub_ps(_mm256_maskz_loadu_ps(live, ys + i), centre_y);
        __m256 old_dx = _mm256_sub_ps(_mm256_maskz_loadu_ps(live, old_xs + i), old_centre_x);
        __m256 old_dy = _mm256_sub_ps(_mm256_maskz_loadu_ps(live, old_ys + i), old_centre_y);
        __mmask8 now = _mm256_mask_cmp_ps_mask(live, _mm256_add_ps(_mm256_mul_ps(dx, dx), _mm256_mul_ps(dy, dy)), reach, _CMP_LE_OQ);
        __mmask8 before = _mm256_mask_cmp_ps_mask(live, _mm256_add_ps(_mm256_mul_ps(old_dx, old_dx), _mm256_mul_ps(old_dy, old_dy)), reach, _CMP_LE_OQ);
        __mmask8 mask = (__mmask8)(now ^ before);
        if (mask != 0) {
            __m256i marked = _mm256_mask_or_epi32(lane, now, lane, flag);
            _mm256_storeu_si256((__m256i *)(out + filled), _mm256_maskz_compress_epi32(mask, marked));
            filled += _mm_popcnt_u32(mask);
        }
        lane = _mm256_add_epi32(lane, stride);
    }
    return filled;
}
#endif

int64_t shim_inside(const_float_slice xs, const_float_slice ys, float x, float y, float limit, pick_slice out) {
    int64_t count = xs.len;
    if (count < 0 || ys.len != count || out.len < count + PICK_LANES) return -1;
#if defined(__x86_64__)
    if (simd_level == SIMD_AVX512) return inside_avx512(xs.data, ys.data, count, x, y, limit, out.data);
    if (simd_level == SIMD_AVX2) return inside_avx2(xs.data, ys.data, count, x, y, limit, out.data);
#endif
    return inside_plain(xs.data, ys.data, 0, count, x, y, limit, out.data, 0);
}

int64_t shim_changed(const_float_slice xs, const_float_slice ys, const_float_slice old_xs, const_float_slice old_ys,
                     float x, float y, float old_x, float old_y, float limit, pick_slice out) {
    int64_t count = xs.len;
    if (count < 0 || ys.len != count || old_xs.len != count || old_ys.len != count || out.len < count + PICK_LANES) return -1;
#if defined(__x86_64__)
    if (simd_level == SIMD_AVX512) return changed_avx512(xs.data, ys.data, old_xs.data, old_ys.data, count, x, y, old_x, old_y, limit, out.data);
    if (simd_level == SIMD_AVX2) return changed_avx2(xs.data, ys.data, old_xs.data, old_ys.data, count, x, y, old_x, old_y, limit, out.data);
#endif
    return changed_plain(xs.data, ys.data, old_xs.data, old_ys.data, 0, count, x, y, old_x, old_y, limit, out.data, 0);
}
