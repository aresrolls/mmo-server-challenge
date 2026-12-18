#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/futex.h>
#include <netinet/in.h>
#include <netinet/udp.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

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
    SOCKET_BUFFER_BYTES = 32 << 20,
    MAX_UDP_PAYLOAD = 65507,
    MAX_GSO_SEGMENTS = 64,
    ROW_BYTES = 13,
    BOARD_ROWS_PER_WORKER = 40000,
    BUS_BYTES_PER_WORKER = 64 << 10,
    DIRECTORY_ENTRIES = 1 << 16,
    DIRECTORY_NAME_BYTES = 16,
    BARRIER_SPIN_ROUNDS = 200
};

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
} directory_entry;

static socket_state sockets[MAX_SOCKETS];
static worker_state workers[MAX_WORKERS];
static board_page board_pages[MAX_WORKERS][2];
static bus_page bus_pages[MAX_WORKERS][2];
static directory_entry directory[DIRECTORY_ENTRIES];

static int socket_count;
static int worker_count = 1;
static _Atomic int gso_active;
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
        struct mmsghdr headers[SYSCALL_BATCH];
        struct iovec vectors[SYSCALL_BATCH];
        struct sockaddr_in peers[SYSCALL_BATCH];
        segment_control controls[SYSCALL_BATCH];
        send_cursor starts[SYSCALL_BATCH + 1];
        bool use_gso = atomic_load_explicit(&gso_active, memory_order_relaxed) != 0;
        send_cursor fill = cursor;
        int prepared = 0;
        while (prepared < SYSCALL_BATCH && fill.message < msgs.len) {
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
