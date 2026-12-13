/* ================================================================================================
 * File: profile.cpp
 * Brief: Profile events shared by more than one source file, and the frame log's rows: which
 *        columns a row has and where each value comes from (the file itself is
 *        debug/frame_log.cpp's).
 *
 * This source code is released under the GNU GPL v2 license.
 * ================================================================================================ */

#include "ps2/common.h"
#include "ps2/renderer/profile.h"
#include "ps2/debug/engine_profile.h"
#include "ps2/renderer/render_system.h"
#include "ps2/renderer/cmd_buffer.h"
#include "ps2/renderer/vu1.h"
#include "ps2/renderer/vram.h"
#include "ps2/renderer/gs.h" // GetPresentClock
#include "ps2/fs/async_io.h"  // TakeFrameStats
#include "ps2/audio/snd.h"    // TakeFeederRpcCycles
#include "ps2/debug/frame_log.h"

#include <cstdio>

namespace ps2::prof_evt {

PS2_PROFILE_DEFINE_EVENT(Frame,       "Frame",       kScreenOverlay, 0);
PS2_PROFILE_DEFINE_EVENT(VSync,       "VSync",       kScreenOverlay, 1);
PS2_PROFILE_DEFINE_EVENT(GsWait,      "GsWait",      kScreenOverlay, 2);
PS2_PROFILE_DEFINE_EVENT(DmaSend,     "DmaSend",     kScreenOverlay, 3);
PS2_PROFILE_DEFINE_EVENT(DmaFlush,    " CacheFlsh",  kScreenOverlay, 4);
PS2_PROFILE_DEFINE_EVENT(View,        "View",        kScreenOverlay, 5);
PS2_PROFILE_DEFINE_EVENT(World,       "World",       kScreenOverlay, 6);
PS2_PROFILE_DEFINE_EVENT(Vis,         "Vis",         kScreenOverlay, 7);
PS2_PROFILE_DEFINE_EVENT(TexChains,   "TexChains",   kScreenOverlay, 8);
PS2_PROFILE_DEFINE_EVENT(LmChains,    "LmChains",    kScreenOverlay, 9);
PS2_PROFILE_DEFINE_EVENT(Entities,    "Entities",    kScreenOverlay, 10);
PS2_PROFILE_DEFINE_EVENT(EntCull,     " Cull",       kScreenOverlay, 11);
PS2_PROFILE_DEFINE_EVENT(EntShade,    " Shade",      kScreenOverlay, 12);
PS2_PROFILE_DEFINE_EVENT(EntGeom,     " Geom",       kScreenOverlay, 13);
PS2_PROFILE_DEFINE_EVENT(EntShadow,   " Shadow",     kScreenOverlay, 14);
PS2_PROFILE_DEFINE_EVENT(EntBrush,    " Brush",      kScreenOverlay, 15);
PS2_PROFILE_DEFINE_EVENT(Particles,   "Particles",   kScreenOverlay, 16);
PS2_PROFILE_DEFINE_EVENT(TurbSurfs,   "TurbSurfs",   kScreenOverlay, 17);
PS2_PROFILE_DEFINE_EVENT(Sky,         "Sky",         kScreenOverlay, 18);
PS2_PROFILE_DEFINE_EVENT(Ui,          "Ui",          kScreenOverlay, 19);
PS2_PROFILE_DEFINE_EVENT(Overlay,     "Overlay",     kScreenOverlay, 20);
PS2_PROFILE_DEFINE_EVENT(Sound,       "Sound",       kScreenOverlay, 21);
PS2_PROFILE_DEFINE_EVENT(Server,      "Server",      kScreenOverlay, 22);
PS2_PROFILE_DEFINE_EVENT(ClParse,     "ClParse",     kScreenOverlay, 23);
PS2_PROFILE_DEFINE_EVENT(ClScene,     "ClScene",     kScreenOverlay, 24);
PS2_PROFILE_DEFINE_EVENT(ClParticles, "ClPart",      kScreenOverlay, 25);
PS2_PROFILE_DEFINE_EVENT(SndMix,      "SndMix",      kScreenOverlay, 26);
PS2_PROFILE_DEFINE_EVENT(FsIo,        "FsIo",        kScreenOverlay, 27);
PS2_PROFILE_DEFINE_EVENT(Music,       "Music",       kScreenOverlay, 28);
PS2_PROFILE_DEFINE_EVENT(Input,       "Input",       kScreenOverlay, 29);

} // namespace ps2::prof_evt

// ------------------------------------------------------------------------------------------------
// Engine probes (debug/engine_profile.h)
// ------------------------------------------------------------------------------------------------

#if PS2_QUAKE_PROFILE
namespace {

static ps2::debug::ProfileEvent * const s_engineEvents[PS2_PROF_SITE_COUNT] = {
    &ps2::prof_evt::Server,      // PS2_PROF_SERVER
    &ps2::prof_evt::ClParse,     // PS2_PROF_CL_PARSE
    &ps2::prof_evt::ClScene,     // PS2_PROF_CL_SCENE
    &ps2::prof_evt::ClParticles, // PS2_PROF_CL_PARTICLES
    &ps2::prof_evt::SndMix,      // PS2_PROF_SND_MIX
};

static ps2::debug::CpuCycles s_engineStart[PS2_PROF_SITE_COUNT];

} // namespace

extern "C" void PS2_ProfileBegin(const int site)
{
    s_engineStart[site] = ps2::debug::ReadCycles();
}

extern "C" void PS2_ProfileEnd(const int site)
{
    ps2::debug::ProfileAccumulate(s_engineEvents[site],
                                  ps2::debug::ReadCycles() - s_engineStart[site]);
}
#endif // PS2_QUAKE_PROFILE

// ------------------------------------------------------------------------------------------------
// Frame log
// ------------------------------------------------------------------------------------------------

#if PS2_QUAKE_PROFILE
namespace ps2::debug {
namespace {

using flog::ColumnKind;

// The row, in order: the profile events as raw cycles, then the draw and system counters. The
// names are the columns the frame_log scripts read; FrameLogCapture fills them in this order.
constexpr flog::Column kColumns[] = {
    { "Frame",        ColumnKind::Cycles }, { "VSync",        ColumnKind::Cycles },
    { "GsWait",       ColumnKind::Cycles }, { "DmaSend",      ColumnKind::Cycles },
    { "DmaFlush",     ColumnKind::Cycles }, { "View",         ColumnKind::Cycles },
    { "World",        ColumnKind::Cycles }, { "Vis",          ColumnKind::Cycles },
    { "TexChains",    ColumnKind::Cycles }, { "LmChains",     ColumnKind::Cycles },
    { "Entities",     ColumnKind::Cycles }, { "EntCull",      ColumnKind::Cycles },
    { "EntShade",     ColumnKind::Cycles }, { "EntGeom",      ColumnKind::Cycles },
    { "EntShadow",    ColumnKind::Cycles }, { "EntBrush",     ColumnKind::Cycles },
    { "Particles",    ColumnKind::Cycles }, { "TurbSurfs",    ColumnKind::Cycles },
    { "Sky",          ColumnKind::Cycles }, { "Ui",           ColumnKind::Cycles },
    { "Overlay",      ColumnKind::Cycles }, { "Sound",        ColumnKind::Cycles },
    { "Server",       ColumnKind::Cycles }, { "ClParse",      ColumnKind::Cycles },
    { "ClScene",      ColumnKind::Cycles }, { "ClParticles",  ColumnKind::Cycles },
    { "SndMix",       ColumnKind::Cycles }, { "FsIo",         ColumnKind::Cycles },
    { "Music",        ColumnKind::Cycles }, { "Input",        ColumnKind::Cycles },

    // rs::DrawStats
    { "tris",         ColumnKind::Count  }, { "batches",      ColumnKind::Count  },
    { "particles",    ColumnKind::Count  },

    // vram::Stats. Uploads are bursty around map transitions and each one that followed an
    // eviction also forced a GS drain, so these are the first thing to check against a
    // frame-time spike. vramUsedKB is the heap's committed VRAM as the frame ended: its peak over
    // a level is what the level asks of the texture heap, which a larger framebuffer would take
    // from. vramEvicts says whether that peak is the level's whole demand (none) or the heap's
    // cap (some).
    { "vramUploads",  ColumnKind::Count  }, { "vramOomSyncs", ColumnKind::Count  },
    { "vramResident", ColumnKind::Count  }, { "vramUsedKB",   ColumnKind::Count  },
    { "vramEvicts",   ColumnKind::Count  },

    // The chain. It is built front to back across a whole frame and only moves to the other half
    // when it runs out, so chainKB against cmdbuf::kHalfBytes says whether the capacity is right,
    // and chainDrains says it was not: each is a mid-frame kick the frame didn't ask for.
    { "chainKB",      ColumnKind::Count  }, { "chainKicks",   ColumnKind::Count  },
    { "chainDrains",  ColumnKind::Count  },

    // The background loader (fs/async_io.h): bytes it landed during the frame, and how many
    // requests were queued or running at the capture.
    { "aioBytes",     ColumnKind::Count  }, { "aioQ",         ColumnKind::Count  },

    // The sound feeder's time inside audsrv's two RPCs during the frame (audio/snd.h): the
    // free-space query and the plays. Either waits on the IOP while a file read is out there, so
    // these say how long the feeder was held, and the ring with it, by the loader's reads.
    { "sndQuery",     ColumnKind::Cycles }, { "sndPlay",      ColumnKind::Cycles },
};

constexpr u32 kNumColumns = static_cast<u32>(ArrayLength(kColumns));

// The Cycles columns at the head of the row, in kColumns' order.
static const ProfileEvent * const s_events[] = {
    &prof_evt::Frame,     &prof_evt::VSync,       &prof_evt::GsWait,    &prof_evt::DmaSend,
    &prof_evt::DmaFlush,  &prof_evt::View,        &prof_evt::World,     &prof_evt::Vis,
    &prof_evt::TexChains, &prof_evt::LmChains,    &prof_evt::Entities,  &prof_evt::EntCull,
    &prof_evt::EntShade,  &prof_evt::EntGeom,     &prof_evt::EntShadow, &prof_evt::EntBrush,
    &prof_evt::Particles, &prof_evt::TurbSurfs,   &prof_evt::Sky,       &prof_evt::Ui,
    &prof_evt::Overlay,   &prof_evt::Sound,       &prof_evt::Server,    &prof_evt::ClParse,
    &prof_evt::ClScene,   &prof_evt::ClParticles, &prof_evt::SndMix,    &prof_evt::FsIo,
    &prof_evt::Music,     &prof_evt::Input,
};

constexpr u32 kNumEvents = static_cast<u32>(ArrayLength(s_events));

static u32  s_frameIndex  = 0;
static bool s_startFailed = false; // until the cvar goes back to 0: one warning, not one a frame

static cvar_t s_frameLog = ps2::MakeCvar("ps2_frame_log", "0", CVAR_NONE); // <-- ENABLE FRAME LOG HERE

// Files opened since the last row, named in the log as they open. A file opened while a level
// runs is a synchronous read inside whatever frame asked for it, and without a name the log can
// only show the spike. A demo's map load opens about 40 (the perf run, 2026-10-09): past
// kMaxOpenNotes in a row only the count is kept, which bounds what a load appends.
constexpr int kMaxOpenNotes = 64;
static int  s_openCount = 0;     // including the ones past the limit
static bool s_noteOpens = false; // FrameLogNoteOpens: on for the perf runs only

void Finish()
{
    // The vsync wait's worst wake latency over the run (gs.h): the DISPFB write has to land inside
    // the blanking interval, about 1500 us. Once a run, so the formatting is fine here.
    const ps2::gs::PresentClock & clock = ps2::gs::GetPresentClock();
    char text[96];
    std::snprintf(text, sizeof(text), "present: worst stamp-to-DISPFB %u us over %u presents",
                  static_cast<unsigned>((static_cast<u64>(clock.worstWriteTicks) * 1000000u) / ps2::gs::kPresentTicksPerSec),
                  static_cast<unsigned>(clock.frames));
    flog::Note(flog::NoteKind::Text, s_frameIndex, text);

    // The End record lets the reader tell a completed capture from one cut short.
    flog::Stop(s_frameIndex);
    s_openCount = 0;
}

// Follows ps2_frame_log: starts the log when it goes on, finishes it when it goes off. Returns
// whether the log is running. A float compare when nothing changes.
bool SyncWithCvar()
{
    if (s_frameLog.value == 0.0f)
    {
        if (flog::Active())
        {
            Finish();
        }
        s_startFailed = false;
        return false;
    }

    if (flog::Active())
    {
        return true;
    }
    if (s_startFailed || !flog::Start(kColumns, kNumColumns))
    {
        s_startFailed = true;
        return false;
    }

    // What the columns mean beyond their names; the decoder adds that timings are microseconds.
    flog::Note(flog::NoteKind::Text, s_frameIndex,
               "aioBytes is what the background loader landed during the frame; aioQ its requests in flight at the capture");
    flog::Note(flog::NoteKind::Text, s_frameIndex,
               "sndQuery and sndPlay are the sound feeder's time inside audsrv's free-space and play RPCs during the frame, in microseconds");
    flog::Note(flog::NoteKind::Text, s_frameIndex,
               "logBusy: a frame-log flush was being written at the capture; logFlush: one started since the row before");
    return true;
}

Q_ALWAYS_INLINE u32 AsU32(const int value)
{
    return static_cast<u32>(value);
}

} // namespace

void FrameLogInit()
{
    Cvar_RegisterVariable(&s_frameLog);
}

void FrameLogCapture()
{
    if (!SyncWithCvar())
    {
        return;
    }

    ++s_frameIndex;

    // Opens past the per-row limit, counted only, charged to this row as the named ones were.
    if (s_openCount > kMaxOpenNotes)
    {
        flog::NoteCount(flog::NoteKind::OpensSkipped, s_frameIndex, static_cast<u32>(s_openCount - kMaxOpenNotes));
    }
    s_openCount = 0;

    // Written in place: the row is the appender's bytes, no copy of a sample in between. Dropped
    // (both halves taken) is counted, and the decoder says how much at the next record.
    u32 * const row = flog::ReserveRow(s_frameIndex, flog::RowFlags());
    if (row == nullptr)
    {
        return;
    }

    u32 * v = row;
    for (u32 i = 0; i < kNumEvents; ++i)
    {
        *v++ = s_events[i]->lastFrameCycles;
    }

    // These still hold the finished frame's values here: rs::BeginFrame, which clears the
    // submission counters, has not run yet for the new frame.
    const rs::DrawStats & r = rs::GetStats();
    *v++ = AsU32(r.trisDrawn);
    *v++ = AsU32(r.drawBatches);
    *v++ = AsU32(r.particles);

    const vram::Stats vs = vram::GetStats();
    *v++ = AsU32(vs.uploadsThisFrame);
    *v++ = AsU32(vs.oomSyncsThisFrame);
    *v++ = AsU32(vs.residentTextures);
    *v++ = AsU32((vs.totalWords - vs.freeWords) * 4 / 1024);
    *v++ = AsU32(vs.evictionsThisFrame);

    // cmdbuf::EndFrame has not run for the new frame either, so these are still the finished
    // frame's. Rounded to KB because the interesting comparison is against a half, which is
    // cmdbuf::kHalfBytes.
    *v++ = cmdbuf::BytesLastFrame() / 1024u;
    *v++ = AsU32(cmdbuf::KicksLastFrame());
    *v++ = AsU32(cmdbuf::EmergencyDrainsLastFrame());

    const aio::Stats aioStats = aio::TakeFrameStats();
    *v++ = aioStats.bytesLanded;
    *v++ = aioStats.queueDepth;

    u32 queryCycles = 0;
    u32 playCycles  = 0;
    audio::TakeFeederRpcCycles(queryCycles, playCycles);
    *v++ = queryCycles;
    *v++ = playCycles;

    PS2_AssertMsg(static_cast<u32>(v - row) == kNumColumns, "Frame log row doesn't match its columns!");
    flog::CommitRow();
}

void FrameLogUpdate()
{
    if (SyncWithCvar())
    {
        flog::Update();
    }
}

void FrameLogFinish()
{
    if (flog::Active())
    {
        Finish();
    }
}

void FrameLogNoteOpens(const bool enable)
{
    s_noteOpens = enable;
}

static void NoteFile(const flog::NoteKind kind, const char * const fileName)
{
    if (!s_noteOpens || !SyncWithCvar())
    {
        return;
    }

    // The row the note is charged to: the frame being measured now, which FrameLogCapture will
    // number one past the last row it wrote.
    if (s_openCount < kMaxOpenNotes)
    {
        flog::Note(kind, s_frameIndex + 1, (fileName != nullptr) ? fileName : "?");
    }
    ++s_openCount;
}

void FrameLogNoteOpen(const char * fileName)
{
    NoteFile(flog::NoteKind::Open, fileName);
}

void FrameLogNoteReady(const char * fileName)
{
    NoteFile(flog::NoteKind::Ready, fileName);
}

void FrameLogMarkMap(const char * mapName)
{
    if (SyncWithCvar())
    {
        flog::Note(flog::NoteKind::Map, s_frameIndex, (mapName != nullptr) ? mapName : "?");
    }
}

void FrameLogMarkView(const char * what)
{
    if (SyncWithCvar())
    {
        flog::Note(flog::NoteKind::View, s_frameIndex, (what != nullptr) ? what : "?");
    }
}

} // namespace ps2::debug
#endif // PS2_QUAKE_PROFILE
