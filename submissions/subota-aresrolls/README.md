# Subota

An entry for the MMO Server Challenge: a UDP game server written in
[Goose](https://github.com/aardappel/goose) (which compiles to C) with a small C shim for
sockets, the clock and the few pieces of memory the worker threads share.

## The game

It is the first warm Saturday after the accident, and the institute has sent its students on
a *subbotnik*: a day of "voluntary" work in the Zone. You are one of them. Somewhere on the
map a mutant has been sighted. Walk there, collect samples, get paid in food stamps, and try
to leave before the dosimeter starts singing.

- **The mutant** is the challenge's hotspot. It moves every 60 seconds; everything within 200
  units of it is contaminated.
- **Collect a sample** (the core `USE` action, once per second). Every sample is one of six
  rarity tiers, and within its tier one of several named specimens: 8, 6, 5, 4, 3 and 2 of
  them, 28 in all. Your **specimen book** records which ones you have found.
- **Food stamps.** Each sample pays stamps into your **wallet**: up to 1, 5, 25, 100, 1,000
  or 10,000 by tier. The wallet is what you spend. The lifetime total (the core balance)
  always grows by the full amount.
- **Samples degrade with distance.** What the wallet gets depends on how far from the mutant
  the sample was taken. Inside its radius a sample pays in full. From there the pay drops by
  one point for every 20 units, down to 40% at 1,400 units and beyond. The three best tiers
  (100 stamps and up, one sample in twenty, five sixths of all the stamps) are fragile as
  well, and for them the edge of the radius is a step. Inside the radius, exactly where the
  dose rises, they always survive. One step outside only 70% do, and from there the chance
  drops by one point for every 24 units, down to one in five at 1,400 units. The rarest tier
  of all, the 10,000-stamp find, survives only inside the radius: outside it is always lost.
  A find that does not survive is paid as a tier-2 sample (25 stamps, times the distance
  percentage), stays out of the specimen book and is not announced. The client shows both
  percentages for where you stand and says so on the radio when you step out of the ring. A
  student who follows the mutant and collects all the way brings in about 400 stamps in a
  typical round and close to 1,000 on average. One who stops just outside the ring to stay
  clean gets about 350 and 570, and one who never comes nearer than 2,400 units about 160
  and 200, with less than a third as many surviving top finds.
- **Radiation dose** runs from 0 to 100%. It rises while you stand in the mutant's radius and
  drains a third as fast once you leave, so it builds up from one sighting to the next. Your
  character glows brighter at 25%, 50% and 80%, and everybody nearby can see it.
- **Sickness.** Stay at 80% or more for fifteen seconds in a row and you fall sick. Nothing
  about it is random. A sick student still walks and collects exactly as before, but the
  canteen pays only half the stamps per sample for as long as the sickness lasts. There are
  two ways out. Treatment (150 stamps, over a third of a follower's typical round) works at once,
  wherever you stand, and brings the dose back to 20%. Or keep away from the mutant: a sick
  body sheds the dose three times as fast, and the sickness
  passes by itself when the dose has drained below 25% and the glow is gone. From a full dose
  that takes just over a minute, so skipping one sighting, or arriving some 35 seconds late
  for it, is enough. Without gear, 15 seconds of every minute at the mutant can go on all
  day. Following it from one sighting straight to the next makes you sick in the third or
  fourth round, and after a treatment it takes three more.
- **Canteen gear.** Three tiers, bought in order for 1,000, 4,000 and 15,000 stamps and kept
  for the session. A student who follows the mutant typically affords the first in round 2
  or 3, the second around round 8 and the third between rounds 20 and 25; one who stays just
  outside the ring keeps pace for the first two and then waits past round 30 for the third;
  one who keeps far away needs round 6 for the first, about round 27 for the second, and
  does not see the third. A 10,000-stamp find skips most of a tier but never the ladder.
  Each slows the dose (5, 4 and 3 points per tick instead of 6), which puts off the sickness
  of a student who never misses a sighting to about the fifth, the sixth and the eleventh
  round, and changes how you look to others.
- **Brigades.** Everyone joins the brigade that is smallest at that moment, so the eight stay
  the same size as people come and go. Each mutant sighting is a round: when the mutant moves,
  every player receives a board with the eight brigades' averages per member, the winning
  brigade, their own contribution, and the best contributor of the round. Ranking by average
  means a brigade cannot win on head count. The board counts samples at their distance value,
  so a brigade that works close to the mutant outranks one that collects from afar.
- **Chat** is local: a message reaches the players within 150 units of the speaker. The one
  global message is the announcement of a tier-5 find that survived, the rarest sample in the
  game.

### How to play

Open the browser client (`web/index.html`, served by the challenge's bridge). Walk towards
the mutant marker, collect while watching the dose, step out of the radius to let it drain,
spend stamps at the canteen on gear and treatment, and talk to the students around you. The
names of brigades, gear and specimens are presentation and live in the client
(`web/data.js`); the server deals only in numbers.

Dose and sickness never affect movement or collection, and every mechanic applies to every
connection in the same way. The server has no notion of what kind of client is connected.

## Stack

- Server: Goose, pinned to one compiler commit by `install.sh`, built by `build.sh` into
  `src/subota`. `src/shim.c` (C, Linux) is linked in for `recvmmsg`/`sendmmsg`, UDP GSO, the
  tick clock, the cross-thread board, bus and name directory, counters, and two distance
  kernels written with AVX2 and AVX-512 intrinsics.
- Client: plain HTML and JavaScript in `web/`, no build step.
- Map: `terrain.txt`. It has no walls and no blocked cells; every cell can be walked, and
  players spawn at uniformly random coordinates anywhere on the map except within 600 units
  of the mutant's current position. The mutant appears only
  at 16 fixed sites (see "The map" below).

## The map

`terrain.txt` allows layer 0 in every cell, so nothing blocks movement. Sixteen survey plots,
each 4 x 4 cells (100 x 100 units), sit on a 4 x 4 grid at x and y of 500, 3,500, 6,500 and
9,500. Only those cells also allow layer 1, and the header (`free 3`, `hotspot 2`) restricts
the hotspot to them. Layer 1 has no meaning in the game and no layer is locked. The client
draws the plots and names them (`web/data.js`); the names are invented.

This is a deliberate crowd-shaping choice, not scenery. The plots are 3,000 units apart, the
length of the hotspot's jump, so every jump goes from one plot to a neighbouring one along
the x or the y axis. A travelling crowd that follows a grid path towards the hotspot circle
converges on one point of the circle when the jump is diagonal; on an axis-aligned jump most
of it walks in parallel lanes instead. Fewer players are in view of each other during the
walk, so the server sends fewer position records. The effect is measured under
"Measurements". The crowd still reaches the mutant, and at rest it is as dense as on the
open map.

The first position of a run is drawn uniformly over the map and so seldom lands on a plot
within the 1,000 tries; it is then snapped to the nearest plot cell, as the core rules
prescribe. Over 41 seeds and 300 jumps each, every position was on a plot, every jump was
between neighbouring plots (2,900 to 3,000 units), 11 of the 41 starting positions were
snapped and no later jump was.

## Architecture

All of the following is in `src/`; the numbers are the named constants in the source.

**Workers.** The server opens 16 UDP sockets, `PORT` to `PORT+15`. It runs `SUBOTA_WORKERS`
worker threads (default: the number of hardware threads, at most 8). Socket *s* belongs to
worker *s mod workers*, so a client, which stays on the port it picked, is always handled by
the same worker. A worker is a Goose `thread_fn`: it owns its sessions, players and buffers
outright and shares no Goose memory with any other thread. Player ids carry the owning
worker's slot range in their low 16 bits and a generation in the high 16.

**One tick** (50 ms, driven by an absolute-deadline sleep in the shim) runs these phases in
each worker, and the server reports the time spent in each on stderr every 100 ticks:

1. *recv*: drain the worker's sockets with `recvmmsg` in batches of 256 datagrams, run the
   handshake and reliable-lane bookkeeping, and apply the frames (`HELLO`, `MOVE`, `USE`,
   `LAYER`, extensions) to the worker's players.
2. *simulate*: move the players, run the game tick, and publish the worker's rows and events.
3. *barrier*: wait until every worker has published for this tick, then read everyone's rows
   and events.
4. *rebuild*: build this worker's spatial index over all players in the game.
5. *build* and *send*: for each of the worker's players, select what they must see, write
   their datagrams, and hand them to the kernel in batches.

Each worker's report line also carries, for the same 100 ticks: the thread's CPU time from
`getrusage` in microseconds per tick (`cpu u` user, `s` system; the sum is exact, the split
is the kernel's estimate), its voluntary and involuntary context switches (`csw v`, `i`), the
CPU it is on and how many different CPUs it started a tick on (`on`, `moved`), the number of
ticks whose busy time reached 35, 40, 45 and 50 ms (`busy35 .. 40 .. 45 .. 50 ..`), and the
longest single tick of the send and build phases in microseconds. Worker 0 adds a
`subota sys` line with what changed on the machine in those 5 seconds: `/proc/stat` jiffies
for all CPUs (`u` user, `n` nice, `s` system, `i` idle, `w` iowait, `hi` irq, `si` softirq,
`st` steal) and per CPU as `cN busy/irq+softirq/steal`; `/proc/net/softnet_stat` packets
processed, dropped and time squeezes (`softnet p d sq`); the `Udp:` counters InErrors,
RcvbufErrors, SndbufErrors and OutDatagrams (`udp ie rbe sbe out`); and NET_TX and NET_RX
softirq counts. At startup three `subota env` lines describe the kernel, CPUs, default-route
network device, socket buffer limits and the buffers the first socket was granted. A value
that cannot be read prints as `?` at startup and as 0 in the reports.

**Shim.** `shim.c` keeps the three structures that cross threads:

- the *board*: each worker publishes one row per player per tick (id, x, y, flags; 13 bytes,
  the same layout as a `STATE` record). Pages are double-buffered and stamped with the tick,
  so readers copy a consistent tick without locks;
- the *bus*: up to 64 KiB of event bytes per worker per tick, published and collected the
  same way. Every worker receives the same concatenation for a tick;
- the *directory*: id to name, read when a player comes into someone's view (`INFO`). Each
  entry also keeps the player's finished `INFO` frame, written once at join, so a worker
  fetches the frames for all the players entering one view with a single call instead of
  looking up and formatting each name.

The barrier spins briefly and then sleeps on a futex. A worker that fails to publish for two
seconds is marked absent so that the others keep running.

**Memory.** Goose has no heap, `malloc` or `free`: every value is owned by a local or a
global, lives on the native stack or on a data stack the compiler assigns to it, and is
released when its owner's scope ends. The server relies on these parts of that model:

- *Root structs.* A worker's state is five `root struct` locals of its `thread_fn`
  (`World`, `transport::Transport`, `vis::Index`, `vis::Selection`, `game::State`), passed
  down by reference in a `Ctx`. Each field has storage of its own, so a field can grow
  without moving any other field. Workers never return, so nothing here is ever freed.
  `goose --stacks` reports one data stack for `worker::tick` and everything it calls, which
  holds the text of the 5-second report; whatever else a tick stores goes into those
  fields or onto the native stack.
- *Fixed-size arrays*, `T[N]`, for every table and buffer whose size is a constant: the
  index's rows, coordinates, cell starts and five ticks of history, the receive, send and
  frame buffers, the outgoing bus and incoming board buffers, and the transport's address
  table. Nothing can push to, resize or replace them, so no code can allocate in them after
  start-up, and an index the compiler can bound against `N` costs no check.
- *Limited arrays*, `T[..N]`, for the bounded lists that are emptied and refilled every
  tick or every viewer: the selection's runs and its `INFO` and `LEAVE` ids, the index's
  newborn and departed rows, the rows a worker publishes, each socket's queue of `sendmmsg`
  entries, and the bytes of a held out-of-order message. The length is stored with the
  elements, `push` aborts rather than write past `N`, and `clear` is one store.
- *Grow-only arrays*, `T[>..]`, for what grows with the number of players: players,
  sessions, outboxes and reliable-lane chunks. Growth bumps the array's own data stack and
  never moves an element, so a reference such as `let s .= t.sessions[slot]` stays valid
  while the same function grows `t.chunks`. They never shrink here: a closed session's slot,
  with its player and outbox, and a released chunk go on free lists and are reused.
- *Packed layout.* `board::Row` is 13 packed bytes, the layout of a `STATE` record, and
  `bytes_of(index.rows)` is a read-only byte view of the sorted rows, so a run of rows is
  copied into a datagram as it is.
- *Bounds checks.* Every index and slice is checked unless the compiler proves it in range.
  The scalar distance loops (`count_changed`, `keep_inside`) and the train copies
  (`train_rows`, `train_end`) are `checkfree fn`s: a check left in them is a compile error,
  and an `assert` of the lengths outside the copy or the loop is what lets the compiler
  remove the rest.
- *Threads.* A `thread_fn` shares no memory. The settings and the terrain are globals that
  `main` fills before it spawns the workers, and each worker gets its own copy at
  `thread_spawn`. The start-up handshake is two flat message types on the typed queues. The
  compiler rejects any reference, slice or root struct that would cross.

What the language does not do here: it has no destructors, and `defer` only acts at the end
of a scope, which a session outlives, so tearing down a session (`transport::close`,
`worker::leave` and the directory entry) is ordinary code that must be reached on every
path, as in C. Threads cannot share memory and a typed queue has neither broadcast nor
addressing (any worker may take a message of a type), so the board, the bus and the
directory, which every worker reads every tick, are C in `shim.c` and get none of the checks
above; sockets and the tick clock are there as well, since Goose's library has no
networking. The buffers are allocated once at start-up, as they would be in C or Rust, so
none of this makes the server faster than the same design in those languages.

**Visibility tiers.** The index sorts all rows by grid cell (32-unit cells), so the players
around a viewer are a few contiguous runs of rows. Each tick a viewer is sent every player
within 50 units. Every fourth tick, staggered per viewer, it gets a *survey*: every player
within 150 units. `INFO` and `LEAVE` frames are sent as players enter and leave a viewer's
sight. Because a row already has the wire layout of a `STATE` record,
selected runs are copied into the datagram as bytes.

**Distance kernels.** Cells that lie wholly inside a viewer's circle are taken as runs
without looking at their rows. The rows of the cells the circle's edge crosses are tested
one by one, and a survey also compares each of them with where it was four ticks ago to
find who entered and who left. Both loops exist twice. The scalar forms are Goose
(`keep_inside`, `count_changed` and `note_changes` in `vis.goose`). The vector forms are
`shim_inside` and `shim_changed` in `shim.c`: they test eight rows per step and return the
indices of the rows that are inside, or that changed sides, in row order; Goose then copies
those rows and writes the `INFO` and `LEAVE` lists as before. They are in C because Goose's
`simd fn`, which builds a function once per instruction set, does so only under clang, and
`install.sh` builds with the distribution's gcc, where a `simd fn` is an ordinary function.
The vector code performs the same single-precision subtractions, multiplications, addition
and comparison as the scalar code, with fused multiply-add turned off, so both give the
same records, in the same order, and the same `INFO` and `LEAVE` sets. `test_shim` and
`test_vis` compare them, including on points that lie exactly on the 50 and 150 unit
circles and on points where a fused multiply-add would decide differently. At startup the
shim asks the CPU what it has: with AVX-512F and VL it uses mask compares and compress on
256-bit registers, with AVX2 and BMI2 it uses AVX2, and otherwise the server runs the Goose
loops. `SUBOTA_SIMD` lowers that choice, and the `subota env` line reports it. Stretches
shorter than 8 rows always take the scalar loop.

**Spawns.** A new player's position is drawn uniformly over the map and drawn again while
it is on a cell that does not allow layer 0 or within 600 units of the mutant's current
centre (`spawn_point` in `rules.goose`, `SPAWN_CLEARANCE`). The 600 units are the 300-unit
disc the crowd stands in, the 150 units a player sees, and 150 units for one walk of a
player who otherwise stands still, so nobody joins inside the crowd or in sight of it. About
1.1% of draws are rejected. After 4,096 draws the first allowed position seen is used even
if it is near the mutant, and a map with almost no layer-0 cells falls back to scanning the
cells, so a spawn is always a valid position. The other fifteen sites are not avoided and
not favoured.

**Datagram trains.** A player's tick is written as a *train*: consecutive `DATA` datagrams
of one fixed size (1,395 bytes: the 21-byte header, a `STATE` header and 105 records), with
the reliable messages that are due riding at the front and `TICK_END` closing the last one.
A train that fits in a single datagram is sent as one datagram of its own length. Equal
segment sizes let a whole train go to the kernel as one `sendmmsg` entry with UDP
segmentation offload (`UDP_SEGMENT`, up to 40 segments per entry); if the kernel refuses GSO
the shim falls back to plain datagrams.

**Reliable lane.** Frames are grouped into numbered messages of at most 1,300 bytes, kept in
a per-session outbox until acknowledged, and resent after 5 ticks. A session that stops
acknowledging and fills its window of 128 messages is dropped. The handshake is the
challenge's stateless cookie exchange; no session state exists before `CONNECT` verifies.

**Game layer.** `src/game_rules.goose` holds every constant of the game and its pure rules
(dose, sickness, purchases, specimens, flags, frame and bus encodings); `src/game.goose`
connects them to the worker through eight hooks (worker start, join, accepted `USE`,
extension frame, period change, tick, bus publish, bus receive). Per player and tick the game does one distance test
against the mutant, one dose update, one flags byte and one increment of its brigade's
member count. It sends nothing periodically: the
client integrates the dose itself between `PROFILE` frames. Everything that crosses workers
(chat, announcements, each worker's round sums and member counts, best contributor) travels
over the bus as self-delimiting records, so all workers compute the same board from the same
bytes.

## Extension protocol

Core framing: `u16 len` (bytes after it), `u8 opcode`, payload, little-endian. `str` is
`u8 n` followed by `n` bytes. All server frames below are sent on the reliable lane.

**Flags byte** (every `STATE` record and `TICK_END`):

| Bits | Meaning |
|---|---|
| 0-2 | brigade, 0-7 |
| 3-4 | gear tier, 0-3 |
| 5-6 | glow: 0 below 25% dose, 1 below 50%, 2 below 80%, 3 at 80% or more |
| 7 | sick |

**Client to server**

| Opcode | Name | Payload | Notes |
|---|---|---|---|
| `0xA0` | `CHAT` | `str text` | 1 to 80 bytes of valid UTF-8; one message per 40 ticks |
| `0xA1` | `BUY_GEAR` | `u8 tier` | the next tier only |
| `0xA2` | `CURE` | none | |

Any other extension opcode is ignored. A `0xA0`-`0xA2` frame with the wrong length is ignored
as well, as is a chat text that is empty, longer than 80 bytes or not valid UTF-8; none of
these disconnects the client or answers with a `NOTICE`.

**Server to client**

| Opcode | Name | Payload | Sent |
|---|---|---|---|
| `0xB0` | `PROFILE` | `u64 wallet, u32 book, u16 dose, u16 sick_countdown, u8 gear, u8 brigade, u8 sick` | on join, after a purchase, after a cure, on falling sick, on recovering without a cure |
| `0xB1` | `SAMPLE` | `u32 seq, u8 tier, u8 specimen, u32 gained, u64 wallet, u32 book` | right after the core `RESULT` of every accepted `USE`, in the same tick; bit 7 of `tier` is set when a top find degraded, bits 0-6 are the core outcome |
| `0xB2` | `CHAT` | `u32 id, str text` | to players within 150 units of the speaker, the speaker included |
| `0xB3` | `ANNOUNCE` | `u32 id, str name, u8 tier, u8 specimen` | to every player when anyone finds a tier-5 sample that is not degraded, at most once per 100 ticks (5 s); finds inside the cooldown are not announced |
| `0xB4` | `ROUND` | `u32 period, 8 x u32 averages, u8 winner, u32 yours, u32 best_id, u32 best_score, str best_name` | to every player in the tick the mutant moves |
| `0xB5` | `NOTICE` | `u8 code` | 1 not enough stamps, 2 gear not available, 3 not sick, 4 chatting too fast |

**Rules and constants** (all in `src/game_rules.goose`)

- Dose is an integer 0..10000. Each tick, after movement, a player within 200 units of the
  mutant (distance <= 200, computed in `f32` from the positions in `TICK_END` and `HOTSPOT`)
  gains 6 / 5 / 4 / 3 for gear tier 0 / 1 / 2 / 3; any other player loses 2, or 6 if they
  were sick when the tick began. The result is clamped to [0, 10000].
- A healthy player whose dose after the update is >= 8000 on 300 consecutive ticks falls sick
  on the 300th. The count continues while the dose drains, as long as it stays at or above
  8000, and restarts from zero once it drops below. A player who steps out within 75 ticks
  of reaching 8000 without gear is back under it in time.
- `PROFILE.dose` is the dose *before* the update of the tick the frame arrives in; a client
  applies that tick's update when the tick's `TICK_END` arrives and one update per tick from
  then on. A `PROFILE` sent because the player fell sick or recovered carries the new state,
  but that one tick still drains at the rate of the old one; after a `CURE` the tick drains
  at the healthy rate. `sick_countdown` is the number of ticks left until sickness, 0 when
  not counting.
- `CURE` costs 150 stamps, clears sickness and sets the dose to 2000.
- A sick player whose dose after the update is below 2500 (the dose at which the glow ends)
  is no longer sick from that tick on, and gets a `PROFILE`. From 10000 that is the 1251st
  tick outside the radius. Nothing is charged. The dose only drains outside the radius, so a
  sick player who stays inside stays sick, and the sick bit is never set with glow 0.
- With 30 s inside and 30 s outside every round, gear tier 0 / 1 / 2 / 3 first falls sick in
  round 4 / 5 / 6 / 12; with 32 s inside and 28 s outside, in round 3 / 4 / 6 / 10. With
  22.5 s inside it is round 6 / 10 / 23 / never.
- Every sample has a range: the distance from the player to the mutant when the `USE` is
  applied, computed in `f32` from the positions in `TICK_END` and `HOTSPOT` and rounded down
  to a whole unit. With `span = clamp(range, 200, 1400) - 200`, the payout percentage is
  `100 - span / 20` (integer division), so 100 up to range 219 and 40 from range 1400.
- The player is inside when `dx * dx + dy * dy <= 200 * 200` in `f32` at that moment: the
  same test, on the same positions, that makes the dose rise in a tick. So the distance 200
  itself is inside, and a range of 200 can be either side. The keep percentage is 100 inside
  and `70 - span / 24` outside (integer division): 70 up to range 223, then one point less
  every 24 units, 20 from range 1400.
- A sample of tier 3 or 4 is kept when the player is inside or `luck < keep percentage`,
  where `luck` is `((draw & 0xFFFFFFFF) * 100) >> 32` and `draw` is the same 64-bit draw
  whose high part picks the specimen. A sample of tier 5 is kept only when the player is
  inside. Tiers 0 to 2 are always kept. A sample that is not kept is degraded:
  it is paid as tier 2, sets no book bit, is not announced, and its `SAMPLE` has bit 7 of
  `tier` set. The specimen byte still names what was found.
- The value of a sample is `max((reward * payout percentage + 50) / 100, 1)`, with the
  reward of its tier, or of tier 2 when degraded: rounded half up, never less than one
  stamp. `gained` is that value, or `(value + 1) / 2` while sick, whichever way the sickness
  ends. The core `RESULT`, its outcome and the core balance are not affected by any of this.
- Gear costs 1,000, 4,000 and 15,000 stamps for tiers 1, 2 and 3, bought in order.
- Specimens per tier 0..5: 8, 6, 5, 4, 3, 2. Book bit = sum of the sizes of the lower tiers
  + specimen (tier bases 0, 8, 14, 19, 23, 26). The specimen is drawn uniformly from a
  generator of its own, after the core outcome roll and never touching the core's generator.
- A joining player goes to the brigade with the fewest connected members on their worker
  thread. Worker *i* breaks ties starting from brigade `3 * i mod 8` and going up, so a
  handful of players spread over several workers do not all land in brigade 0. Each worker
  recounts its members in the pass that updates the dose, so the count a join sees is at most
  one tick old. With every worker's sizes within one of each other while players only join,
  the sizes over the whole server differ by at most the number of workers; after players
  leave, the following joins fill the gaps first.
- `ROUND.averages` are, per brigade, the sample values (before any halving for sickness)
  earned during the period by the players
  connected when it ends, divided by the number of those players, rounded down and saturated
  at `u32` (0 for an empty brigade). A member who collected nothing still counts. `winner` is
  the highest of these eight numbers, lowest index on ties; `yours` is the receiving player's
  own sample values in the period; the best contributor is the player with the highest such sum
  who is still connected when the period ends (lowest id on ties; id 0 and an empty name when
  nobody scored).

## Build and run

```bash
sudo ./install.sh     # Goose compiler at the pinned commit, C toolchain
./build.sh            # writes src/subota
./run.sh              # serves UDP on PORT..PORT+15 in the foreground
```

`setup.sh` (optional, root) raises three network sysctls. The unit tests are ordinary Goose
programs: `goose build src/test_game.goose && ./src/test_game`, and likewise for
`test_rules`, `test_wire`, `test_transport`, `test_vis` and `test_shim`.
`src/bench_vis.goose` times the visibility index alone on a synthetic population, with each
kernel the CPU has: `goose build src/bench_vis.goose && ./src/bench_vis 26000`. After that it
drives one worker's real fan-out for the same population, sending over loopback to a socket
nobody reads, with two settings taking turns inside every tick so they can be compared:
`./src/bench_vis path flush=262144 batch=128 slot names 26000` sets the second one (`path`
skips the index timings; `names` turns `SUBOTA_CARDS` off). `./src/bench_vis check names 5000`
instead receives every datagram of both settings and compares them byte for byte per player
on every tick, with every fifth player left without a stored `INFO` frame.

### Configuration

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | 7000 | first of the 16 UDP ports |
| `HOTSPOT_SEED` | 42 | seed of the mutant's path |
| `SUBOTA_WORKERS` | hardware threads, at most 8 | worker threads, 1 to 16 |
| `SUBOTA_PIN` | 0 | non-zero pins worker *i* to CPU *i* |
| `SUBOTA_REPORT` | 1 | 0 silences the per-phase report on stderr |
| `SUBOTA_TERRAIN` | `terrain.txt` | terrain map to load; a missing file means the open map |
| `SUBOTA_SIMD` | the best the CPU has | distance kernels: 0 scalar Goose loops, 1 AVX2, 2 AVX-512; never above what the CPU has |
| `SUBOTA_FLUSH_BYTES` | 65536 | bytes of built datagrams a worker queues before it hands them to `sendmmsg`, 1,024 to 1,048,576 |
| `SUBOTA_SEND_BATCH` | 64 | most messages in one `sendmmsg` call, 1 to 256 |
| `SUBOTA_CARDS` | 1 | 0 builds each `INFO` frame from the directory's name instead of copying the frame stored at join |
| `SUBOTA_BY_SLOT` | 0 | non-zero serves a worker's players in slot order each tick instead of the order of the grid cells they stand in |
| `SUBOTA_CC`, `SUBOTA_CFLAGS` | `cc`, `-O3` | C compiler and flags used by `build.sh` |
| `GOOSE_PREFIX`, `GOOSE_BUILD_JOBS`, `GOOSE_SKIP_APT` | `/usr/local`, `nproc`, 0 | `install.sh` only |

## Measurements

Nothing here was measured on the official machine. The numbers below come from a shared
4-core development VM with the server (2 workers) and the load generator (2 threads) on the
same host over loopback, so they say what the game layer costs relative to the same server
without it, not what the entry scores.

Load: `tide-bot --mode hold --count 4000 --secs 130 --warmup instant --bot-seed 7
--threads 2`, `HOTSPOT_SEED=42`. Each build was run twice, alternating. Phase times are
microseconds per tick per worker, averaged over the server's reports for ticks 700 to 3000.

| Build | Result | simulate | recv | build | send | bytes/player/s | datagrams received |
|---|---|---|---|---|---|---|---|
| core only, run 1 | PASS | 41 | 344 | 1264 | 5326 | 10,594 | 1,668,683 |
| core only, run 2 | PASS | 47 | 370 | 2059 | 7869 | 10,875 | 1,661,864 |
| with the game, run 1 | PASS | 65 | 415 | 1671 | 6444 | 10,948 | 1,836,494 |
| with the game, run 2 | PASS | 60 | 447 | 1660 | 6618 | 10,656 | 1,888,460 |

The simulate phase, where the per-player game work runs, grew by about 20 microseconds per
tick for 2,000 players per worker. Bytes per player and the build and send phases differ
between two runs of the same build by more than they differ between builds. The server
received about 12% more datagrams with the game: every reliable game frame (`SAMPLE`,
`ANNOUNCE`, `ROUND`, `PROFILE`) is acknowledged by its receiver.

The table above was measured on the open map, before `terrain.txt` was added.

**The map's effect on traffic.** Same VM, 3 workers, `tide-bot --mode hold --count 3000
--secs 240`, once with `terrain.txt` and once with `SUBOTA_TERRAIN` pointing at a missing
file (the open map), one run each. The figures are the server's own count of bytes sent,
reported every 100 ticks, over ticks 2,800 to 7,200; "standing" is the level between
migrations, "peak" the highest report during each of the three migrations in that span.

| Seed | Map | Result | standing KB/s | migration peaks KB/s | mean KB/s | bytes/player/s |
|---|---|---|---|---|---|---|
| 42 | open | PASS | 30,000 to 31,000 | 79,657, 91,296, 78,957 | 41,732 | 12,976 |
| 42 | 16 sites | PASS | 29,500 | 44,031, 52,837, 47,119 | 31,675 | 9,271 |
| 7 | open | PASS | 30,000 | 62,492, 47,373, 92,388 | 35,673 | 10,464 |
| 7 | 16 sites | PASS | 28,500 to 29,600 | 41,719, 48,164, 49,719 | 31,055 | 9,175 |

Standing traffic is unchanged. Traffic still rises during each migration and peaks as the
crowd arrives, at 42,000 to 53,000 KB/s instead of up to 92,000. In all four runs at least
99% of the chasing bots were within 1.5 radii of the mutant before each jump after the
first (80% to 91% before the first).

**Distance kernels.** `src/bench_vis 26000` on the same VM (its CPU has AVX-512), one
thread, while other work was running on the machine. It builds the index for 26,000
synthetic players, 40% of them a crowd, and serves the 3,250 of them one of eight workers
would own. *Standing* is the crowd spread over a disc of radius 300, which gives the record
count the server reports at 26,000 players between migrations (7.5 million per tick over all
workers). *Converging* packs the crowd into radius 210 while a third to all of it is still
walking in, which gives the record count of the busiest five seconds of a migration (13.6
million). Times are milliseconds per tick for one worker, median of fifteen runs with the
fastest in brackets; "select" is choosing the records and the `INFO` and `LEAVE` lists,
"select and copy" adds copying the records out.

| Crowd | Kernel | select | select and copy | records | `INFO` + `LEAVE` |
|---|---|---|---|---|---|
| standing | scalar | 2.01 (1.92) | 4.24 (3.97) | 939,319 | 1,770 |
| standing | AVX2 | 1.71 (1.67) | 3.91 (3.66) | 939,319 | 1,770 |
| standing | AVX-512 | 1.73 (1.58) | 4.02 (3.67) | 939,319 | 1,770 |
| converging | scalar | 5.38 (5.16) | 9.36 (8.72) | 1,701,967 | 108,629 |
| converging | AVX2 | 3.00 (2.80) | 7.21 (6.26) | 1,701,967 | 108,629 |
| converging | AVX-512 | 2.91 (2.74) | 7.01 (6.16) | 1,701,967 | 108,629 |

Before the kernels were added, the scalar selection of the converging crowd split into about
3.0 ms for finding who entered and left among the rows near the edge (the scalar code counts
the changes in a stretch and, if there are any, walks the stretch a second time), 1.5 ms for
testing and copying the rows of the edge cells, and 0.5 ms for the geometry, the runs and
everything else; for the standing crowd the same three parts were 0.5, 1.0 and 0.5 ms. These
were measured by building the benchmark with one part or the other turned off. The vector
kernels nearly halve the selection of a converging crowd and take about a sixth off a
standing one; the copy that follows is limited by memory and is unchanged. In a live run on this VM (2,000
players on one worker, where a crowd is a tenth as dense) the build phase did not change
measurably: 3.2 ms per tick with either build, run side by side.

**Spawn clearance.** The rule's direct effect is that nobody joins inside the crowd: with
uniform spawning 0.64% of joins land within 450 units of the mutant, where the newcomer and
up to 2,600 neighbours (at 26,000 players) exchange `INFO` frames at once. Its effect on
steady traffic is too small to measure. A fifth of the bots stay near where they spawned,
walking 30 to 150 units now and then. A simulation of that (5,200 such players joining over
26 minutes while the mutant moves between the sixteen sites, then five more minutes) puts
14.8 of them inside the crowd's disc and 33.2 within 450 units of the active site with
uniform spawning, 13.9 and 31.6 with the 600-unit clearance, and 14.3 and 32.3 with a
1,500-unit clearance, which pushes more spawns towards the other sites than it keeps away
from this one. Keeping spawns 450 units away from all sixteen sites would leave 7.8 and
19.7. One such player deep in the crowd costs about 1,700 records per tick, its own view and
its row in its neighbours' views, so all of them together are about 24,000 of the 7.5
million records per tick, and avoiding all sixteen sites would save about 0.15%. That
exclusion was not built. Live, with 2,000 players on one worker joining at 1,000 a minute
and then held for 180 seconds, two runs before the rule and two after, each pair side by
side: 48,958 and 48,581 records per tick before, 54,315 and 50,039 after; 5,788 and 5,742
bytes per player per second before, 6,313 and 5,846 after. Two servers with the same spawn
rule, run side by side, differ by as much (33,460 and 35,688 records per tick), and the load
generator was short of CPU in all of these runs.

The conformance check (`tide-bot --mode check --count 200 --secs 120 --terrain terrain.txt`)
passes with 4 workers.
