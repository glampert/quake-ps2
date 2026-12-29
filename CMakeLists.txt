# ================================================================================================
#  Quake PS2: the build.
#
#  Produces build/<preset>/quake.elf for the PS2 EE with the ps2dev toolchain
#  (mips64r5900el-ps2-elf-*), and the host tools in build/tools/. Every build goes through a
#  preset (CMakePresets.json), which names the build directory, the config and the toolchain:
#
#    cmake --workflow --preset debug          configure + build -> build/debug/quake.elf
#    cmake --workflow --preset release        the same, optimized -> build/release/quake.elf
#    cmake --build build/debug --target run   build, then launch it in PCSX2 (VSCode: F5)
#    cmake --workflow --preset iso_release-image   a disc build and its image, quake.iso
#
#  The configs: debug, release, profile, profile_lto, release_lto, and the disc builds
#  iso_debug, iso_release, iso_release_lto, iso_profile and iso_profile_lto. README.md,
#  "Building", has what each is for and every target (run, iso, music, pkz, compiledb).
#
#  CMake tracks header dependencies and its own flags, so editing a header or changing a cache
#  variable rebuilds just what it affects; no clean is needed after either.
# ================================================================================================

cmake_minimum_required(VERSION 3.25)

if(NOT CMAKE_TOOLCHAIN_FILE)
    message(FATAL_ERROR "Configure through a preset (cmake --preset debug), or pass "
                        "-DCMAKE_TOOLCHAIN_FILE=cmake/toolchains/ps2-ee.cmake")
endif()

project(quake_ps2 LANGUAGES C CXX)

list(APPEND CMAKE_MODULE_PATH "${CMAKE_SOURCE_DIR}/cmake")
include(Q1Config)
include(Q1Vu)
include(Q1Irx)
include(Q1HostTools)

find_package(Python3 REQUIRED COMPONENTS Interpreter)

# ------------------------------------------------------------------------------------------------
#  Source files
# ------------------------------------------------------------------------------------------------

# The PS2 backend, modern C++.
set(PS2_CXX_SRC
    ps2/system/main.cpp
    ps2/system/sys.cpp
    ps2/system/iop_boot.cpp
    ps2/system/video_mode.cpp
    ps2/system/heap.cpp
    ps2/system/appender.cpp
    ps2/system/background_writer.cpp
    ps2/system/file_target.cpp
    ps2/math/vec_mat.cpp
    ps2/net/net.cpp
    ps2/input/input.cpp
    ps2/input/pad.cpp
    ps2/input/keyboard.cpp
    ps2/input/rumble.cpp
    ps2/audio/snd.cpp
    ps2/audio/audsrv_device.cpp
    ps2/audio/mix_ring.cpp
    ps2/audio/music_stream.cpp
    ps2/audio/sound_load.cpp
    ps2/audio/cd_audio.cpp
    ps2/save/save_api.cpp
    ps2/save/save_device.cpp
    ps2/save/packed_blob.cpp
    ps2/save/slot_archive.cpp
    ps2/save/memcard.cpp
    ps2/save/drive.cpp
    ps2/save/mc_icon.cpp
    ps2/save/save_notice.cpp
    ps2/fs/pkz_pack.cpp
    ps2/fs/async_io.cpp
    ps2/fs/readahead_stream.cpp
    ps2/fs/aio_pump.cpp
    ps2/renderer/gs.cpp
    ps2/renderer/vram.cpp
    ps2/renderer/texture.cpp
    ps2/renderer/scrap_atlas.cpp
    ps2/renderer/profile.cpp
    ps2/renderer/vu1.cpp
    ps2/renderer/cmd_buffer.cpp
    ps2/renderer/render_system.cpp
    ps2/renderer/vid.cpp
    ps2/renderer/gamma.cpp
    ps2/renderer/draw.cpp
    ps2/renderer/texmgr.cpp
    ps2/renderer/brush.cpp
    ps2/renderer/lightmap.cpp
    ps2/renderer/alias.cpp
    ps2/renderer/model_load.cpp
    ps2/renderer/sprite.cpp
    ps2/renderer/particles.cpp
    ps2/renderer/sky.cpp
    ps2/renderer/view.cpp
    ps2/renderer/refresh.cpp
    ps2/renderer/overlays.cpp
    ps2/renderer/loading_screen.cpp
    ps2/renderer/splash_screen.cpp
    ps2/tests/draw_cube.cpp
    ps2/tests/map_cycle.cpp
    ps2/tests/perf_run.cpp
    ps2/tests/test_quit.cpp
    ps2/tests/aio_test.cpp
    ps2/debug/scr_print.cpp
    ps2/debug/stack_trace.cpp
    ps2/debug/pipeline_dump.cpp
    ps2/debug/exception_handler.cpp
    ps2/debug/log_file.cpp
    ps2/debug/load_trace.cpp
    ps2/debug/io_log.cpp
    ps2/debug/debug_menu.cpp
    ps2/debug/profile.cpp
    ps2/debug/frame_log.cpp
    ps2/menu/about_menu.cpp
    ps2/builtin/palette.cpp
    ps2/builtin/qplaque.cpp
    ps2/builtin/menuabout.cpp
    ps2/builtin/menusplit.cpp)

# The disc builds' game data device: a read-only ISO9660 file system over the CD/DVD drive.
if(Q1_ISO)
    list(APPEND PS2_CXX_SRC ps2/fs/cdvd_device.cpp)
endif()

# Doug Lea's allocator: vendored third-party C, left as C on purpose (see the note at the top of
# dlmalloc.c). Everything else of ours is C++.
set(PS2_C_SRC ps2/system/dlmalloc/dlmalloc.c)

# QuakeSpasm's C, statically linked. Its OpenGL renderer is not here: the PS2 backend implements
# the renderer's public surface (draw.h, render.h, gl_texmgr.h, vid.h) instead. The gl_*/r_* files
# listed are the ones that hold engine logic - gl_model.c's BSP loading feeds the server too -
# built with their OpenGL halves cut out.
set(ENGINE_C_SRC
    quake/chase.c      quake/cl_demo.c    quake/cl_input.c   quake/cl_main.c
    quake/cl_parse.c   quake/cl_tent.c    quake/cmd.c        quake/common.c
    quake/console.c    quake/crc.c        quake/cvar.c       quake/cfgfile.c
    quake/host.c       quake/host_cmd.c   quake/keys.c       quake/mathlib.c
    quake/menu.c       quake/net_main.c   quake/net_loop.c   quake/pr_cmds.c
    quake/pr_edict.c   quake/pr_exec.c    quake/sbar.c       quake/snd_dma.c
    quake/snd_mem.c    quake/snd_mix.c    quake/sv_main.c    quake/sv_move.c
    quake/sv_phys.c    quake/sv_user.c    quake/view.c       quake/wad.c
    quake/world.c      quake/zone.c       quake/strlcat.c    quake/strlcpy.c
    quake/gl_model.c   quake/gl_refrag.c  quake/gl_rlight.c  quake/gl_screen.c
    quake/gl_fog.c     quake/r_part.c)

# Backend sources that run at load time or not at all in a normal frame: asset parsing, IOP
# module boot, device setup, the debug screen printer. None of them are on the per-frame path,
# so they are built for size instead of speed, which is RAM the levels get to use instead.
# Under LTO, GCC keeps -Os on these files' functions through the link.
set(SIZE_OPT_CXX_SRC
    ps2/renderer/texture.cpp
    ps2/renderer/scrap_atlas.cpp
    ps2/system/iop_boot.cpp
    ps2/system/video_mode.cpp
    ps2/system/background_writer.cpp
    ps2/system/file_target.cpp
    ps2/audio/audsrv_device.cpp
    ps2/save/save_api.cpp
    ps2/save/save_device.cpp
    ps2/save/packed_blob.cpp
    ps2/save/slot_archive.cpp
    ps2/save/memcard.cpp
    ps2/save/drive.cpp
    ps2/save/mc_icon.cpp
    ps2/save/save_notice.cpp
    ps2/fs/pkz_pack.cpp
    ps2/fs/readahead_stream.cpp
    ps2/renderer/brush.cpp
    ps2/input/keyboard.cpp
    ps2/input/pad.cpp
    ps2/renderer/vid.cpp
    ps2/renderer/gamma.cpp
    ps2/renderer/loading_screen.cpp
    ps2/renderer/splash_screen.cpp
    ps2/tests/draw_cube.cpp
    ps2/tests/map_cycle.cpp
    ps2/tests/perf_run.cpp
    ps2/tests/test_quit.cpp
    ps2/tests/aio_test.cpp
    ps2/debug/scr_print.cpp
    ps2/debug/stack_trace.cpp
    ps2/debug/pipeline_dump.cpp
    ps2/debug/exception_handler.cpp
    ps2/debug/log_file.cpp
    ps2/debug/load_trace.cpp
    ps2/debug/io_log.cpp
    ps2/debug/debug_menu.cpp
    ps2/debug/profile.cpp
    ps2/menu/about_menu.cpp)

list(TRANSFORM PS2_CXX_SRC      PREPEND "${Q1_SRC_DIR}/")
list(TRANSFORM PS2_C_SRC        PREPEND "${Q1_SRC_DIR}/")
list(TRANSFORM ENGINE_C_SRC     PREPEND "${Q1_SRC_DIR}/")
list(TRANSFORM SIZE_OPT_CXX_SRC PREPEND "${Q1_SRC_DIR}/")

# The last -O on the command line is the one GCC applies, and a source's own options come after
# its target's, so this -Os wins over the config's -O2/-O3.
set_source_files_properties(${SIZE_OPT_CXX_SRC} PROPERTIES COMPILE_OPTIONS -Os)

# dlmalloc is configured with MORECORE_CANNOT_TRIM (see dlmalloc.c), which leaves its sYSTRIm
# helper unused. Vendored code: the warning is silenced for that one file rather than for
# QuakeSpasm as well.
set_source_files_properties(${PS2_C_SRC} PROPERTIES COMPILE_OPTIONS -Wno-unused-function)

# ------------------------------------------------------------------------------------------------
#  VU microprograms (cmake/Q1Vu.cmake)
# ------------------------------------------------------------------------------------------------

set(VUSL_DIR "${Q1_SRC_DIR}/ps2/renderer/vu1progs")
# The shared include files (frame.vush). The programs include them by bare name, which the
# preprocessor finds next to the including file; they are listed so a change rebuilds them.
file(GLOB VUSL_INCS CONFIGURE_DEPENDS "${VUSL_DIR}/*.vush")

q1_add_vu_programs(q1_vu
    SOURCES "${VUSL_DIR}/textured_triangles.vusl" "${VUSL_DIR}/particles.vusl"
    DEPENDS ${VUSL_INCS})

# ------------------------------------------------------------------------------------------------
#  IOP modules (cmake/Q1Irx.cmake)
# ------------------------------------------------------------------------------------------------

# HDD/PFS and BDM USB storage, booted by ps2/system/iop_boot.cpp when the game data isn't on
# host:; the USB keyboard driver, started on demand by ps2/input/keyboard.cpp; and the sound
# driver pair (libsd under audsrv), started by ps2/audio/audsrv_device.cpp. A disc build reads
# its data through the IOP's own CD drivers (the boot ROM's, or OPL's) and has no keyboard, so it
# carries only the sound driver pair.
if(Q1_ISO)
    set(IRX_MODULES libsd audsrv)
else()
    set(IRX_MODULES
        iomanX fileXio
        ps2dev9 ps2atad ps2hdd ps2fs
        bdm bdmfs_fatfs usbd usbmass_bd
        ps2kbd libsd audsrv)
endif()
q1_embed_irx(IRX_SOURCES MODULES ${IRX_MODULES})

# ------------------------------------------------------------------------------------------------
#  Object groups
# ------------------------------------------------------------------------------------------------
#
# The objects come in groups because each group has its own command line (the Makefile's rules),
# and the ELF links them in the Makefile's order: dlmalloc and QuakeSpasm's C, the backend C++,
# the VU programs, the IRX blobs, then miniz. That keeps the image's layout, and Debug and
# Release byte-identical to the Makefile's.

# dlmalloc and QuakeSpasm.
add_library(q1_c OBJECT ${PS2_C_SRC} ${ENGINE_C_SRC})
target_compile_options(q1_c PRIVATE ${Q1_C_FLAGS} ${Q1_INCS})

# The backend. vu1.h includes the VU programs' generated headers, so none of it can build before
# them; after the first build, the depfiles name the headers each object really includes.
add_library(q1_cxx OBJECT ${PS2_CXX_SRC})
target_compile_options(q1_cxx PRIVATE ${Q1_CXX_FLAGS} ${Q1_INCS})
add_dependencies(q1_cxx q1_vu)

# The bin2c'd IOP modules, as engine C.
add_library(q1_irx OBJECT ${IRX_SOURCES})
target_compile_options(q1_irx PRIVATE ${Q1_C_FLAGS} ${Q1_INCS})

# miniz (https://github.com/richgel999/miniz), the deflate codec the save games and the
# compressed packs use. A git submodule; only the raw deflate/inflate and CRC-32 sources are
# built, straight from it. Its headers include a miniz_export.h that miniz's own CMake would
# generate: the one in ps2/save/miniz_cfg/ stands in for it and carries the build configuration,
# so the library and every file including miniz.h agree on it (struct sizes depend on
# TDEFL_LESS_MEMORY). Always -O3, in the debug config too: deflating a level's state is a few
# hundred KB of work on a slow CPU, done while the player waits. Its warnings are not ours to fix.
if(NOT EXISTS "${Q1_MINIZ_DIR}/miniz.c")
    message(FATAL_ERROR "${Q1_MINIZ_DIR} is empty - run 'git submodule update --init'")
endif()
add_library(q1_miniz OBJECT
    "${Q1_MINIZ_DIR}/miniz.c" "${Q1_MINIZ_DIR}/miniz_tdef.c" "${Q1_MINIZ_DIR}/miniz_tinfl.c")
target_compile_options(q1_miniz PRIVATE
    ${Q1_C_FLAGS} -O3 -w "-I${Q1_MINIZ_DIR}" "-I${Q1_MINIZ_CFG_DIR}")

# ------------------------------------------------------------------------------------------------
#  The ELF
# ------------------------------------------------------------------------------------------------

# The link (CMAKE_CXX_LINK_EXECUTABLE, set in cmake/Q1Config.cmake) makes quake_unstripped.elf,
# with full symbols; quake.elf, the binary that runs, is stripped out of it below.
add_executable(quake
    $<TARGET_OBJECTS:q1_c>
    $<TARGET_OBJECTS:q1_cxx>
    ${Q1_VU_OBJECTS}
    $<TARGET_OBJECTS:q1_irx>
    $<TARGET_OBJECTS:q1_miniz>)
set_target_properties(quake PROPERTIES
    OUTPUT_NAME quake_unstripped
    SUFFIX ".elf"
    LINKER_LANGUAGE CXX
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}"
    LINK_DEPENDS "${Q1_LINKFILE}")
target_link_libraries(quake PRIVATE ${Q1_LIBS})
add_dependencies(quake q1_vu)

set(GAME_ELF       "${CMAKE_BINARY_DIR}/quake.elf")
set(UNSTRIPPED_ELF "${CMAKE_BINARY_DIR}/quake_unstripped.elf")

# Stripped in every config, since the debug build is what gets iterated on and DWARF dominates
# its size. It costs nothing at runtime: the PS2 loader only reads program headers, which strip
# leaves alone. The symbols are not lost, they stay in quake_unstripped.elf beside it (feed that
# one to addr2line to resolve a crash address). Q1_STRIP_ELF=OFF ships the unstripped ELF as
# quake.elf instead.
if(Q1_STRIP_ELF)
    add_custom_command(TARGET quake POST_BUILD
        COMMAND "${CMAKE_STRIP}" --strip-all -o "${GAME_ELF}" "${UNSTRIPPED_ELF}"
        BYPRODUCTS "${GAME_ELF}"
        VERBATIM)
else()
    add_custom_command(TARGET quake POST_BUILD
        COMMAND "${CMAKE_COMMAND}" -E copy "${UNSTRIPPED_ELF}" "${GAME_ELF}"
        BYPRODUCTS "${GAME_ELF}"
        VERBATIM)
endif()

# ------------------------------------------------------------------------------------------------
#  Running it, and the disc image
# ------------------------------------------------------------------------------------------------

set(PCSX2 "/Applications/PCSX2.app/Contents/MacOS/PCSX2" CACHE FILEPATH "PCSX2 executable, for the run target")

# The game's command line, handed to the ELF through PCSX2's -gameargs, e.g.
# -DQ1_RUN_ARGS="-heapsize 20480". +commands need the registered data: on the shareware pak
# QuakeSpasm ignores them, as id's Quake did, so script a session with id1/autoexec.cfg instead.
set(Q1_RUN_ARGS "" CACHE STRING "The game's command line for the run target (PCSX2's -gameargs)")

# PCSX2 exposes the ELF's directory as host:, so the game data must be reachable as
# build/<preset>/id1. A symlink back to the repo's id1/ does it. A disc build boots its image as
# a disc; PCSX2 then serves host: from the image's directory, where a disc build writes
# quake.log, and the link takes its frame and I/O logs and screenshots to the repo's id1/, as on
# the other builds.
file(CREATE_LINK "${CMAKE_SOURCE_DIR}/id1" "${CMAKE_BINARY_DIR}/id1" SYMBOLIC)

if(Q1_ISO)
    # The disc image, from your own game data: make_iso.py picks what goes on it (the pkz over
    # its pak, the music's .adp tracks or a track's .wav without one, no saves or logs) and
    # copies it. It runs whenever the target is built, since CMake can't see a change in
    # Q1_ISO_DATA. Not part of the default build (CI and the release script have no game data):
    # the <preset>-image presets build it, and so does run.
    set(Q1_ISO_DATA "${CMAKE_SOURCE_DIR}/id1" CACHE PATH "Game data directory the disc image is made from")
    set(Q1_ISO_FLAGS "" CACHE STRING "More make_iso.py arguments, e.g. --uncompressed-paks")
    set(ISO_IMAGE "${CMAKE_BINARY_DIR}/quake.iso")
    add_custom_target(iso
        COMMAND "${Python3_EXECUTABLE}" "${Q1_SRC_DIR}/tools/scripts/make_iso.py" --force
                --elf "${GAME_ELF}" --data "${Q1_ISO_DATA}" -o "${ISO_IMAGE}" ${Q1_ISO_FLAGS}
        DEPENDS quake
        COMMENT "make_iso -> quake.iso"
        VERBATIM USES_TERMINAL)

    add_custom_target(run
        COMMAND "${PCSX2}" -batch -- "${ISO_IMAGE}"
        DEPENDS iso
        VERBATIM USES_TERMINAL)
else()
    if(Q1_RUN_ARGS)
        set(_run_gameargs -gameargs "${Q1_RUN_ARGS}")
    else()
        set(_run_gameargs "")
    endif()
    add_custom_target(run
        COMMAND "${PCSX2}" -batch -elf "${GAME_ELF}" ${_run_gameargs}
        DEPENDS quake tools
        VERBATIM USES_TERMINAL)
endif()

# ------------------------------------------------------------------------------------------------
#  Game data conversion, with the host tools
# ------------------------------------------------------------------------------------------------

# The soundtrack for the CD audio module (ps2/audio/cd_audio.cpp): every trackNN.wav in
# Q1_MUSIC_DIR, any case, is encoded to a lowercase trackNN.adp beside it, skipping the ones
# already newer than both their .wav and the encoder.
set(Q1_MUSIC_DIR "${CMAKE_SOURCE_DIR}/id1/music" CACHE PATH "Where the music target finds trackNN.wav")
add_custom_target(music
    COMMAND "${CMAKE_COMMAND}" "-DMUSENC=${Q1_TOOLS_DIR}/musenc" "-DMUSIC_DIR=${Q1_MUSIC_DIR}"
            -P "${CMAKE_SOURCE_DIR}/cmake/scripts/music.cmake"
    DEPENDS q1_host_tools
    VERBATIM USES_TERMINAL)

# The compressed game packs (ps2/fs/pkz_format.h): every pakN.pak in Q1_PAK_DIR is converted to
# the pakN.pkz beside it, skipping the ones already newer than both their .pak and the
# converter. Demos stay stored (--store-ext .dem), so the game streams them through its
# read-ahead ring (ps2/fs/readahead_stream.h): a deflated one is read on the main thread,
# inflating as it goes, which on the Quake II port froze a frame for 80 ms per 64 KB refill from
# the HDD.
set(Q1_PAK_DIR "${CMAKE_SOURCE_DIR}/id1" CACHE PATH "Where the pkz target finds pakN.pak")
set(Q1_PKZ_FLAGS "--store-ext;.dem" CACHE STRING "pakzip arguments for the pkz target")
add_custom_target(pkz
    COMMAND "${CMAKE_COMMAND}" "-DPAKZIP=${Q1_TOOLS_DIR}/pakzip" "-DPAK_DIR=${Q1_PAK_DIR}"
            "-DPKZ_FLAGS=${Q1_PKZ_FLAGS}"
            -P "${CMAKE_SOURCE_DIR}/cmake/scripts/pkz.cmake"
    DEPENDS q1_host_tools
    VERBATIM USES_TERMINAL)

# The repository's compile_commands.json, for IntelliSense/clangd: the debug build's entries,
# then the disc debug build's for the sources only it has. Configures both trees if needed.
add_custom_target(compiledb
    COMMAND "${Python3_EXECUTABLE}" "${Q1_SRC_DIR}/tools/scripts/gen_compile_commands.py"
    WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}"
    VERBATIM USES_TERMINAL)
