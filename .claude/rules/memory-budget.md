---
paths:
  - "src/ps2/system/**"
  - "src/ps2/renderer/**"
  - "src/quake/zone.c"
  - "src/quake/quakedef.h"
---

# Memory budget (32 MB EE RAM)

## The picture

- One program-wide dlmalloc heap (`system/heap.h`) with per-tag accounting
  (`ps2::heap::MemTag`). Kernel, ELF image and stack are booked as `MemTag::ElfSys`, so the
  tags add up to the whole 32 MB. dlmalloc's page size is pinned to 4096 because ps2sdk's
  `sysconf` fails (see `ps2-platform.md`).
- **QuakeSpasm's hunk is one `MemTag::Hunk` block**, 16 MB from `main.cpp` (`-heapsize <KB>`
  overrides it). It holds QuakeSpasm's hunk, its zone (`DYNAMIC_SIZE`) and its cache, so what is
  inside is `hunk_print`'s to show, with REMAINING at the end. A map change frees the hunk back to
  the host level before the next map loads (`Host_ClearMemory`), so levels never overlap in it.
- QuakeSpasm's plain `malloc`s (mostly `sv.edicts`: `max_edicts` × the progs' edict size) land
  in dlmalloc without a tag.
- `ps2_memstats` prints the tag table, then dlmalloc's arena, in-use, untagged-malloc and free
  totals. Pair it with `hunk_print`.
- From the Quake II port, for the renderer's allocations outside the hunk: there, the worst
  moment was always a map transition, with the old level's data still resident while the next
  one loaded. Free the old map's render data before the new map's is built. Fixed segregated
  heaps for textures and models were measured there and rejected: a partition must cover
  max(tex+mdl) + max(everything else), which cost about 1.2 MB more than fragmentation did.

## Limits

QuakeSpasm is sized for a PC. Each limit below is cut back to an earlier QuakeSpasm or FitzQuake
value, or to id's original, and tagged `[PS2_QUAKE]` where it is defined (2026-10-06):

| Limit | QuakeSpasm | PS2 | What it cost |
| --- | --- | --- | --- |
| `MAX_MOD_KNOWN` | 4096 | 512 | 2.0 MB of `.bss` |
| `MAX_STATIC_ENTITIES` | 4096 | 512 | 992 KB of `.bss` |
| `max_edicts` (cvar default) | 8192 | 1024 | most of 7.78 MB of `malloc`, and 2 MB of hunk (`cl_entities`) |
| `DYNAMIC_SIZE` (the zone) | 4 MB | 512 KB | hunk |
| `CON_TEXTSIZE` | 1 MB | 64 KB | hunk |
| `DEFAULT_NUM_PARTICLES` | 16384 | 2048 | 704 KB of hunk |
| `cmd_text` (`Cbuf_Init`) | 256 KB | 64 KB | hunk |
| `NET_MAXMESSAGE`, `MAX_MSGLEN`, `MAX_DATAGRAM` | 64000 | 32000 | qsockets, clients and sizebufs on the hunk, two buffers in `.bss`, and `SV_SendClientDatagram`'s stack buffer (half the 128 KB main stack at 64000) |
| `MAX_MODELS` / `MAX_SOUNDS` | 4096 / 2048 | 1024 / 1024 | precache arrays |
| `MAX_VISEDICTS`, `MAX_CHANNELS`, `MAX_SFX`, `MAXALIASVERTS`/`TRIS` | 4096, 1024, 1024, 2400/4096 | 1024, 512, 512, 1024/2048 | tens of KB each |

Measure with `ps2_memstats` and `hunk_print` before raising any of them.

## Measured (debug build, shareware data; the first figures with sound off and nothing rendered)

- e1m1 before the limits pass: ELF + system 5.75 MB (`.bss` 3.96 MB), hunk 12.42 MB in use,
  untagged malloc 7.78 MB, **2.44 MB** of RAM left.
- After it: ELF + system 2.92 MB (`.bss` 0.99 MB), untagged malloc 1.08 MB, **11.96 MB** left
  with the 16 MB hunk, on every map.
- Hunk in use per shareware map, once the client has connected: start 4.44, e1m1 4.43, e1m2
  4.42, e1m3 4.33, **e1m4 4.71** (the peak), e1m5 4.33, e1m6 3.88, e1m7 2.83, e1m8 3.62 MB.
  About 1.8 MB of it is fixed: zone, progs, sockets, particles, console.
- With sound on (2026-10-08), demo1's sounds hold 3.26 MB of the hunk's cache: 122 sounds,
  kept resampled to the 22050 Hz mixing rate (twice their 11025 Hz size; 44100 would be four
  times). The hunk's size is settled below, from the map cycle.
- Renderer, outside the hunk, so far: the frame's DMA chain, one block (`MemTag::Renderer`)
  that `VID_Init` allocates for the whole run (1 MB until 2026-10-13, then 1.5 MB: two 768 KB
  halves, see `cmd_buffer.h`), and the `ps2::tex` pool (640 `Texture` slots) in `.bss`. Boot
  shows 3.13 MB for ELF + system with the 2D in. In demo1 `TexImage` holds 197 KB: the 2D pics'
  copies, the scrap atlases (64 KB each), and texmgr's `gltexture_t` records. 11.56 MB of RAM is
  left (2026-10-06).
- With the world drawing (2026-10-07): the brush surfaces' baked vertices
  (`MemTag::WorldMdl`, 32 bytes each) are 297 KB (e1m7) to 1.10 MB (e1m4), and the lightmap
  atlases (`MemTag::Lightmap`, 64 KB each) 128 to 256 KB. demo1 ran with 9.15 MB of RAM left.
- With the alias models, sprites and particles (2026-10-08), demo1 (e1m3) holds 209 KB of model
  corners (`MemTag::AliasMdl`, 16 bytes a corner, three a triangle: kept for every model ever
  loaded, all 61 shareware ones would be 388 KB) and 1.72 MB of `TexImage`, most of it skin
  copies (a skin is about 60 KB; its glow texture shares the copy, which saved 0.57 MB). 7.3 MB
  of RAM was left. The models' poses are in the hunk's cache, as QuakeSpasm keeps them.
  Cutting the water on a 32-unit grid adds to `WorldMdl`: e1m4, the wettest map, went from
  1.10 to 1.62 MB. A map cycle that loads every shareware model ends with 5 MB of RAM left.
  The sky's two layers are 80 KB (`TexImage`).
- **Map cycle with sound and music on (`ps2_testmaps`, 2026-10-08)**, the nine shareware
  maps in order: QuakeSpasm's hunk (low + high) 2.83 MB (e1m7) to **4.43 MB (e1m4)**. Its
  cache grows across the run, from 5.05 MB after start to 7.48 MB after e1m8, because
  QuakeSpasm keeps earlier maps' models and sounds until it needs the room; the hunk still had
  5.09-6.71 MB left on every map. Outside the hunk: `WorldMdl` 0.46-1.62 MB, `Lightmap` 128-256
  KB, `TexImage` 1.76-2.35 MB (growing with the cached skins), `AliasMdl` 209-370 KB. The heap
  peaked at 25.05 MB in use, with **5.21 MB of RAM free** at the end.
- **The full registered game (2026-10-09)**, pak0 + pak1: 38 maps, the campaign's 32 and then
  dm1-dm6, with sound and music on, all clean in 5.5 minutes. The hunk (low + high) peaked at
  **4.63 MB (e3m5)**; most of episodes 2-4 sit at 3.6-4.6 MB. The cache kept growing, to 9.89 MB
  by `end`, so hunk and cache together peaked at 13.80 MB of the 16 MB, and the least hunk left
  was **2.20 MB (e4m7)**. Outside the hunk: `WorldMdl` up to 2.12 MB (e3m1), `Lightmap` up to
  384 KB (e3m5), `TexImage` up to 2.84 MB, and `AliasMdl` 518 KB by the end (every model the
  run met). The heap peaked at 26.16 MB: **3.20 MB of RAM** stayed outside dlmalloc's arena,
  and 3.35 MB was free inside it (3.10 MB of that the top chunk). The log is
  `build/baselines/q1-mapcycle-registered.emulog.txt`.
- **After the quake2-ps2 sync (2026-10-13)**, the same 38 maps on the debug build, from the
  tracked `config.cfg`: all loaded clean in 5.9 minutes. The heap's worst moment rose from 26.16
  to **26.72 MB**, still at e3m2. Most of the 0.56 MB is the frame chain's halves going from 512
  to 768 KB (+512 KB), and ELF + system went from 3.58 to 3.65 MB (the boot code, the log file's
  24 KB of buffers, the debug tools). The music's buffers had shrunk from 128 to 16 KB in
  between. Hunk and cache peaked at 13.80 MB as before, and the least hunk left is still 2.20 MB
  (e4m7). At the end 4.0 MB of RAM stayed outside dlmalloc's arena and 2.09 MB was free inside
  it (1.72 MB of that the top chunk): 6.09 MB free in all, against 6.55. Where the free space
  lands moves between runs; the peak is the number to compare. The log is
  `build/baselines/q1-mapcycle-sync.emulog.txt`. The 64 KB fileXio read buffer is IOP memory
  (ps2-platform.md), and PAL's 512 lines cost VRAM, not RAM (gs-renderer.md).
- **Fixed pools (2026-10-13):** texmgr's `gltexture_t` records (196 bytes each) moved from
  `TexImage` into a `.bss` pool of 640 (124 KB), and the alias models' draw headers into one of 512
  (9 KB); their corners stay on the heap (`AliasMdl`). The map cycle ends with every pool's peak,
  and over the registered data: textures 387 of 640, records 262 of 640, alias models 79 of 512.
  The record pool is the texture pool's size, so that one runs out first; 384 records would
  still cover the registered peak 1.5 times, for 49 KB less. The heap's worst moment went from
  26.72 to **26.81 MB** (at e3m2 `TexImage` held 40 KB less and `AliasMdl` 2 KB less, against
  133 KB of pools), with the hunk and every other tag as before, and 5.99 MB free at the end. The
  log is `build/baselines/q1-mapcycle-pools.emulog.txt`.
- **Compressed packs (2026-10-18):** the map cycle over the 38 levels from `pak0.pkz` +
  `pak1.pkz`, against the paks, on the same debug build and config: all load, and every read from
  a pkz checked its CRC. Tag `Pack` holds 58 KB throughout: the two packs' tables (17.8 KB: each
  file's offsets and sizes, its CRC in debug builds, and 1,443 restart points) and the 40.2 KB
  workspace that whole-file reads share, made by the first. A stream of a deflated file holds
  72.2 KB more while it is open (a 32 KB dictionary, a 32 KB input buffer, the 8 KB inflater):
  the attract demo, still open during the first level's load, took that load's `Pack` to 130 KB.
  Every load peak rose by 0.05-0.06 MB, and the run's worst moment from 26.83 to 26.89 MB (e3m2);
  the hunk, the cache and the pools didn't move. A release build's tables are 1.7 KB smaller
  (no CRCs). The logs are `build/baselines/q1-mapcycle-pkz.emulog.txt` and `-pak.emulog.txt`.
- **The `Debug` tag** (2026-12-13, with the binary frame log from quake2-ps2): the frame log's
  two 64 KB buffer halves and the background writer's 16 KB stack (system/appender.h), allocated
  when `ps2_frame_log` goes on and freed when it goes off, so 144 KB in a perf capture (the perf
  test, the map cycle's perf pass) and nothing otherwise; the memory pass doesn't turn the log
  on. Release builds without the profiler have none of it.
- **The background loader** (tag `Aio`, 2026-11-01, from quake2-ps2): ~18 KB static (its 16 KB
  stack and 32 request slots) and a 40 KB inflate workspace on the heap from the first deflated
  request on, kept (`AioTest` reads `tag Aio holds 40.19 KB after the pass`; with a pkz the
  workspace is made at boot, by `S_Init`'s two ambient sounds). Each client that comes
  to it holds its own staging while a request is in flight, and drains before any sweep, so nothing
  of it survives into a load. A sound in flight holds its file's size, rounded to 64, until the
  pump finishes it (8 at most; the menu's clicks are a few KB), and so does an alias model being
  read back after an eviction (8 at most, 768 KB each at most; player.mdl is 190 KB), its hunk and
  cache copies live beside the staging at the finish. The music's two ADPCM buffers grew from 8 to
  32 KB each with its move onto the loader (`Music` 16 → 64 KB while a track plays; a WAV's were
  already up to 2 × 64 KB). A demo's read-ahead ring is 64 KB of `Aio` while it plays (its
  stream struct 1.6 KB more), in place of the 72 KB a deflated pkz stream held under `Pack` before;
  it opens before the demo's level loads, so it sits on that load's peak as the stdio buffer did.
  **MapCycle 2026-11-01** (`q1-mapcycle-aio-sounds.emulog.txt`, debug, pkz, with the sounds on the
  loader): all 38 maps load, the heap's peak 26.86 → 27.00 MB against `q1-mapvram2` (the loader's
  statics, the workspace and the stages' code), the hunk's 13.80 MB and the pools unchanged. The
  same cycle on the finished port (`q1-mapcycle-aio-final.emulog.txt`: models, music, the game's
  audsrv and the reset boot in) peaked at 26.99 MB, 0 warnings.
- **The hunk stays 16 MB:** every level fits with room to spare, but the cache fills whatever
  the levels leave. A smaller hunk would trade that room for models and sounds evicted and read
  back mid-level (`Mod_Extradata`, `S_LoadSound`), a hitch each.
- Load-time and debug-only sources build `-Os` (`SIZE_OPT_CXX_SRC`), which is RAM for level data.
- **The LTO builds' code is 67 KB larger** (2026-12-13: release `.text` 908 → 976 KB, profile
  947 → 1008 KB; data and rodata ~2 KB smaller), from inlining across files; the `-Os` files keep
  their size optimization. That much less heap for a level. **MapCycle, `profile` against
  `profile_lto` (2026-12-13, `daf21fe`, registered data from the paks,
  `build/baselines/mapcycle-profile*-daf21fe.emulog.txt`):** 38 of 38 maps either way; the heap's
  peak 26.86 → 26.92 MB, both at e3m6, the lowest free RAM there 2.43 → 2.38 MB; the hunk (13.80
  MB at most), the texture heap (2.25 MB, e4m7, no evictions) and the pools unchanged. The
  profile build's own peak, 26.86 MB, sits 0.14 MB under the last debug cycle's 27.00 (2026-11-01).
