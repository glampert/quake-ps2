# ================================================================================================
# Build configuration: which config this tree is, and the EE compiler and linker flags for it.
#
#   CMAKE_BUILD_TYPE  Debug | Release | Profile
#   Q1_LTO            link-time optimization (Release and Profile only)
#   Q1_ISO            the disc build: game data off a CD/DVD image (PS2_QUAKE_ISO=1)
#
# The presets (CMakePresets.json) name every combination that is built: debug, release,
# profile, profile_lto, release_lto, and the iso_* variants of debug, release, release_lto,
# profile and profile_lto. README.md, "Build configurations", says what each is for.
#
# The flags are kept as plain lists, in the order the Makefile (and ps2sdk's
# Makefile.eeglobal_cpp under it) passed them, and set as compile options rather than through
# CMAKE_<LANG>_FLAGS, so nothing CMake adds by default ends up among them. Debug and Release
# then build ELFs byte-identical to the Makefile's.
#
# PS2_QUAKE_DEBUG, PS2_QUAKE_ASSERTS, PS2_QUAKE_PROFILE and PS2_QUAKE_ISO are always defined to
# 0 or 1, never undefined (-Wundef catches a typo in an #if).
# ================================================================================================

include_guard(GLOBAL)

# ------------------------------------------------------------------------------------------------
# Config selection
# ------------------------------------------------------------------------------------------------

set(Q1_CONFIGS Debug Release Profile)
if(NOT CMAKE_BUILD_TYPE)
    set(CMAKE_BUILD_TYPE Debug CACHE STRING "Debug, Release or Profile" FORCE)
endif()
set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS ${Q1_CONFIGS})
if(NOT CMAKE_BUILD_TYPE IN_LIST Q1_CONFIGS)
    message(FATAL_ERROR "CMAKE_BUILD_TYPE must be one of ${Q1_CONFIGS}, got '${CMAKE_BUILD_TYPE}'")
endif()

option(Q1_LTO "Link-time optimization (Release and Profile)" OFF)
option(Q1_ISO "Disc build: load the game data from the CD/DVD drive (PS2_QUAKE_ISO=1)" OFF)
option(Q1_STRIP_ELF "Strip quake.elf (the symbols stay in quake_unstripped.elf)" ON)

if(Q1_LTO AND CMAKE_BUILD_TYPE STREQUAL "Debug")
    message(FATAL_ERROR "Q1_LTO is for the Release and Profile builds only")
endif()

# Overrides for experiments. Each is a ;-list (or a space-separated string on the command line).
#   Q1_EXTRA_DEFINES  more -D's for every source, e.g. -DQ1_EXTRA_DEFINES=PS2_QUAKE_IO_LOG=1
#   Q1_FPFLAGS        the floating-point semantics, for an A/B of them (see below)
set(Q1_EXTRA_DEFINES "" CACHE STRING "Extra preprocessor definitions (NAME or NAME=VALUE) for every source")
set(Q1_FPFLAGS "-fno-math-errno;-fno-trapping-math;-fno-signed-zeros" CACHE STRING
    "Floating-point flags for QuakeSpasm's C and the backend C++")

# ------------------------------------------------------------------------------------------------
# Per-config switches
# ------------------------------------------------------------------------------------------------

#            opt   debug info        DEBUG ASSERTS PROFILE NDEBUG
# Debug      -O2   -gdwarf-2 -gz     1     1       1       no
# Release    -O3   none              0     0       0       yes
# Profile    -O3   none              0     0       1       yes
#
# Profile is the release build with the profiler, the frame log and the perf runs in (all
# behind PS2_QUAKE_PROFILE): what a performance capture runs. Release keeps every debug tool out.
if(CMAKE_BUILD_TYPE STREQUAL "Debug")
    set(Q1_OPTFLAGS -O2)
    set(Q1_DBGINFOFLAGS -gdwarf-2 -gz)
    set(Q1_CONFIG_DEFS -DPS2_QUAKE_DEBUG=1 -DPS2_QUAKE_ASSERTS=1 -DPS2_QUAKE_PROFILE=1)
elseif(CMAKE_BUILD_TYPE STREQUAL "Profile")
    set(Q1_OPTFLAGS -O3)
    set(Q1_DBGINFOFLAGS "")
    set(Q1_CONFIG_DEFS -DPS2_QUAKE_DEBUG=0 -DPS2_QUAKE_ASSERTS=0 -DPS2_QUAKE_PROFILE=1 -DNDEBUG)
else()
    set(Q1_OPTFLAGS -O3)
    set(Q1_DBGINFOFLAGS "")
    set(Q1_CONFIG_DEFS -DPS2_QUAKE_DEBUG=0 -DPS2_QUAKE_ASSERTS=0 -DPS2_QUAKE_PROFILE=0 -DNDEBUG)
endif()

foreach(_define IN LISTS Q1_EXTRA_DEFINES)
    list(APPEND Q1_CONFIG_DEFS "-D${_define}")
endforeach()

if(Q1_ISO)
    set(Q1_ISO_VALUE 1)
else()
    set(Q1_ISO_VALUE 0)
endif()

# PS2_QUAKE_ISO comes after the config's own defines, as it did in the Makefile.
set(Q1_COMMON_DEFS -DPS2_QUAKE ${Q1_CONFIG_DEFS} -DPS2_QUAKE_ISO=${Q1_ISO_VALUE})

# GCC compiles each object to its own GIMPLE and leaves the code generation to the link. =auto
# runs the link's partitions in parallel, one per core.
if(Q1_LTO)
    set(Q1_LTOFLAGS -flto=auto)
else()
    set(Q1_LTOFLAGS "")
endif()

# ------------------------------------------------------------------------------------------------
# Paths
# ------------------------------------------------------------------------------------------------

set(Q1_SRC_DIR       "${CMAKE_SOURCE_DIR}/src")
set(Q1_VU_OUT_DIR    "${CMAKE_BINARY_DIR}/vu")
set(Q1_MINIZ_DIR     "${Q1_SRC_DIR}/tools/miniz")
set(Q1_MINIZ_CFG_DIR "${Q1_SRC_DIR}/ps2/save/miniz_cfg")
set(Q1_LINKFILE      "${PS2SDK}/ee/startup/linkfile")

# ------------------------------------------------------------------------------------------------
# Flags
# ------------------------------------------------------------------------------------------------

# What ps2sdk's Makefile.eeglobal_cpp puts in front of every compile: the EE define, no small
# data section, then the optimization, its -Wall and the debug info.
#
# -fmacro-prefix-map: CMake hands the compiler absolute source paths, so __FILE__ (in assert(),
# the SDK's packet2 headers, miniz) would carry this checkout's path into the ELF. Mapped, it
# reads src/quake/host.c, as it did when make compiled from the repository root.
set(Q1_SDK_FLAGS -D_EE -G0 ${Q1_OPTFLAGS} ${Q1_LTOFLAGS} -Wall ${Q1_DBGINFOFLAGS}
    "-fmacro-prefix-map=${CMAKE_SOURCE_DIR}/=")

# The include path of QuakeSpasm's C and the backend C++: the SDK's headers, the repository root
# (the SDK's -I., from the directory make ran in), src/, and the VU programs' generated headers,
# which vu1.h includes by bare name.
set(Q1_INCS
    "-I${PS2SDK}/ee/include"
    "-I${PS2SDK}/common/include"
    "-I${CMAKE_SOURCE_DIR}"
    "-I${Q1_SRC_DIR}"
    "-I${Q1_VU_OUT_DIR}")

# Floating-point semantics (Q1_FPFLAGS), for QuakeSpasm's C and the backend C++ alike. GCC
# already models the EE FPU as having no NaN or Inf (sqrtf is a bare sqrt.s, fabsf an abs.s), so
# what is left to give up is the sign of zero: -fno-signed-zeros lets GCC turn each float clamp
# (x < lo ? lo : x) into a branchless min.s/max.s and fold x + 0.0f away. Here the perf test
# moved only Sky (-4.9%); Quake II's per-particle clamp gained 13.7% from it. The other two are
# near no-ops kept for intent: -fno-math-errno is already implied, -fno-trapping-math moves a few
# instructions. Soft-float double math keeps its signed zeros and NaNs in libgcc, so this changes
# little there. The EE has no FP exceptions either way. Nothing may depend on the sign of a zero
# result: x / -0.0f saturates to -FLT_MAX, x / 0.0f to +FLT_MAX.

# The C side of the build is QuakeSpasm, the vendored dlmalloc and the bin2c IRX blobs;
# everything of ours is C++. QuakeSpasm is C11: common.h's q_min/q_max/CLAMP use _Generic there,
# and GCC 15 would otherwise compile it as C23. It keeps the SDK's -Wall and is not held to the
# backend's -Werror set.
#
# -fsingle-precision-constant: QuakeSpasm writes its float constants unsuffixed (x * 0.5), which
# C makes double, and the EE has no double FPU, so every one of those would turn a float
# expression into libgcc soft-float calls. The backend's C++ needs no such flag: it uses f
# suffixes, and -Wdouble-promotion enforces them.
set(Q1_C_FLAGS
    ${Q1_SDK_FLAGS}
    -std=gnu11 -fno-strict-aliasing -fsingle-precision-constant ${Q1_FPFLAGS} ${Q1_COMMON_DEFS})

# Strict, portable, warnings-as-errors for the C++ backend (only our .cpp: QuakeSpasm's C above
# stays lenient). The set targets portability and undefined behaviour: value-changing, alignment
# and format hazards, accidental float->double promotion (the EE has no hardware doubles),
# shadowing, VLAs, and GCC's near-zero-false-positive logic and duplicate-branch checks.
# -Wconversion/-Wsign-conversion flag every implicit value-, sign- or precision-changing
# conversion (all backend code must cast intentionally); the SDK's and the STL's own conversions
# are silenced by the -isystem below, so only our code is held to it.
set(Q1_CXX_WARNFLAGS
    -Wall -Wextra -Werror
    -Wshadow -Wdouble-promotion -Wconversion -Wsign-conversion
    -Wformat=2 -Wno-format-nonliteral -Wundef -Wpointer-arith
    -Wcast-align -Wwrite-strings -Wredundant-decls -Wnull-dereference
    -Wnon-virtual-dtor -Woverloaded-virtual -Wvla
    -Wlogical-op -Wduplicated-cond -Wduplicated-branches)

# The PS2SDK headers (and miniz's) count as system headers for the C++, so their own warnings
# (e.g. redundant redeclarations in kernel.h) don't trip our -Werror. The SDK dirs are also on
# the -I list; GCC then ignores the -I copy and treats them as system. Our own headers stay
# under -I, warnings enforced. SHELL: keeps each -isystem with its path: CMake would otherwise
# merge the repeated -isystem tokens into one.
set(Q1_CXX_SYSINCS
    "SHELL:-isystem ${PS2SDK}/ee/include"
    "SHELL:-isystem ${PS2SDK}/common/include"
    "SHELL:-isystem ${Q1_MINIZ_DIR}"
    "SHELL:-isystem ${Q1_MINIZ_CFG_DIR}")

# Lean, embedded C++ for the backend.
set(Q1_CXX_FLAGS
    ${Q1_SDK_FLAGS}
    -std=gnu++20 -fno-exceptions -fno-rtti -fno-threadsafe-statics
    -fno-strict-aliasing ${Q1_FPFLAGS} ${Q1_COMMON_DEFS}
    ${Q1_CXX_WARNFLAGS} ${Q1_CXX_SYSINCS})

# The link, as the SDK rule ran it: the linkfile, the optimization level (which matters under
# LTO, where the code is generated at the link), the objects, then the SDK's library path and
# page size, then the libraries.
#
# -leedebug supplies the level 1 exception vector that src/ps2/debug/exception_handler.cpp
# hangs its post-mortem off. It contributes nothing to a release build (the whole handler is
# behind PS2_QUAKE_DEBUG), but the linker only pulls in what is referenced, so leaving it on the
# line for every config costs nothing. The disc builds read the drive through libcdvd; fileXio
# stays on the line, as they call none of it, so none of it is linked.
set(Q1_LIBS -lkernel -ldraw -lgraph -lpacket2 -ldma -lpad -lkbd -laudsrv -lpatches -lfileXio -lmc -leedebug)
if(Q1_ISO)
    list(APPEND Q1_LIBS -lcdvd)
endif()

list(JOIN Q1_OPTFLAGS " " _q1_opt_string)
list(JOIN Q1_LTOFLAGS " " _q1_lto_string)
set(CMAKE_CXX_LINK_EXECUTABLE
    "<CMAKE_CXX_COMPILER> -T${Q1_LINKFILE} ${_q1_opt_string} ${_q1_lto_string} -o <TARGET> <OBJECTS> -L${PS2SDK}/ee/lib -Wl,-zmax-page-size=128 <LINK_LIBRARIES>")

# None of CMake's own per-config flags (-O3 -DNDEBUG, -g and the rest): the lists above are the
# whole command line. Normal variables, so they shadow the cache entries CMake made.
foreach(_lang C CXX)
    foreach(_suffix "" _DEBUG _RELEASE _PROFILE _RELWITHDEBINFO _MINSIZEREL)
        set(CMAKE_${_lang}_FLAGS${_suffix} "")
    endforeach()
endforeach()
foreach(_suffix "" _DEBUG _RELEASE _PROFILE _RELWITHDEBINFO _MINSIZEREL)
    set(CMAKE_EXE_LINKER_FLAGS${_suffix} "")
endforeach()

if(Q1_LTO)
    set(_q1_lto_desc "on")
else()
    set(_q1_lto_desc "off")
endif()
message(STATUS "Quake PS2: ${CMAKE_BUILD_TYPE}, LTO ${_q1_lto_desc}, PS2_QUAKE_ISO=${Q1_ISO_VALUE}")
