#!/usr/bin/env python3
# ================================================================================================
# File: make_usb_image.py
# Brief: Packages existing debug/release builds and game data into a PCSX2 USB test image.
#
# Uses macOS hdiutil to make a writable, raw MBR/FAT32 image, rather than a CD ISO. Both ELF
# configurations sit beside one id1 copy at the volume root. Only the stripped ELFs are copied.
# The game loads a compressed pakN.pkz in place of pakN.pak (ps2/fs/pkz_pack.cpp), so of a pair
# only the pkz is copied, or only the pak with --uncompressed-paks, for comparing the two on a
# console. Music includes the ADP tracks, and a track's WAV only when it has no ADP (the game plays
# the WAV then); hidden files (macOS's .DS_Store) are left out. No build is run by this script.
#
# This source code is released under the GNU GPL v2 license.
# Check the accompanying LICENSE file for details.
# ================================================================================================

"""Create build/quake-usb.img on macOS from the current builds and id1.

Image layout:
    quake_debug.elf
    quake_release.elf
    id1/                      (working copy, including config.cfg and any autoexec.cfg;
                               ADP music, and the WAV of a track without one; of a
                               pakN.pak/pakN.pkz pair, the pkz unless --uncompressed-paks)

Build the debug and release presets first (cmake --workflow --preset debug, then release). In PCSX2, select this .img as the USB Mass Storage
Device backing image, then launch either ELF from uLaunchELF. Exit PCSX2 before replacing
an image it has attached.
"""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


MIB = 1024 * 1024
MIN_SIZE_MIB = 256
MAX_FAT32_FILE_BYTES = (1 << 32) - 1


def ParseArgs(argv=None):
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("-o", "--output", type=Path,
                        help="output image (default: <repo>/build/quake-usb.img)")
    parser.add_argument("--size-mib", type=int,
                        help="image size in MiB; default: payload plus free space, at least 256")
    parser.add_argument("-f", "--force", action="store_true",
                        help="replace an existing image after successful creation")
    parser.add_argument("--uncompressed-paks", action="store_true",
                        help="of a pakN.pak/pakN.pkz pair, copy the pak rather than the pkz")
    return parser.parse_args(argv)


def ValidateSources(repoRoot):
    gameData = repoRoot / "id1"
    if not gameData.is_dir():
        raise ValueError(f"game data directory is missing: {gameData}")
    for config in ("debug", "release"):
        elf = repoRoot / "build" / config / "quake.elf"
        if not elf.is_file():
            raise ValueError(f"{elf} is missing; run 'cmake --workflow --preset {config}' first")
    return gameData


def OmittedPacks(gameData, uncompressedPaks):
    # The game loads pakN.pkz instead of pakN.pak when both are there, so one of a pair is dead
    # weight: the pak by default, the pkz when the image is to load uncompressed.
    omitted = []
    for index in range(10):
        pak = gameData / f"pak{index}.pak"
        pkz = gameData / f"pak{index}.pkz"
        if pak.is_file() and pkz.is_file():
            omitted.append(pkz.name if uncompressedPaks else pak.name)
    return omitted


def StageFiles(repoRoot, gameData, staging, uncompressedPaks=False):
    musicDirectory = gameData / "music"
    omittedPacks = OmittedPacks(gameData, uncompressedPaks)

    def IgnoreSourceFiles(directory, names):
        directory = Path(directory)
        ignored = [name for name in names if name.startswith(".")]
        if directory == gameData:
            ignored.extend(name for name in names if name in omittedPacks)
            # A frame log a PCSX2 run left behind: a run from the stick writes its own.
            ignored.extend(name for name in names if name == "frame_log.qflg")
        if directory == musicDirectory or musicDirectory in directory.parents:
            # A track's .adp, or its .wav when it has no .adp: the game plays the .wav then.
            lowerNames = {name.lower() for name in names}
            def MusicFileWanted(name):
                path = Path(name.lower())
                return path.suffix == ".adp" or (path.suffix == ".wav" and path.stem + ".adp" not in lowerNames)
            ignored.extend(name for name in names
                           if not (directory / name).is_dir() and not MusicFileWanted(name))
        return ignored

    shutil.copytree(gameData, staging / "id1", ignore=IgnoreSourceFiles)
    for config in ("debug", "release"):
        source = repoRoot / "build" / config / "quake.elf"
        shutil.copy2(source, staging / f"quake_{config}.elf")
    return omittedPacks


def MeasurePayload(staging):
    totalBytes = 0
    entries = 0
    for path in staging.rglob("*"):
        entries += 1
        if path.is_file():
            size = path.stat().st_size
            if size > MAX_FAT32_FILE_BYTES:
                raise ValueError(f"file exceeds FAT32's 4 GiB limit: {path.relative_to(staging)}")
            totalBytes += size
    return totalBytes, entries


def ImageSizeMib(payloadBytes, entries, requestedSize):
    # Include directory/cluster overhead and FAT metadata before reserving free space. The
    # per-entry allowance also covers small loose assets, whose allocated size exceeds their bytes.
    overhead = entries * 4096 + max(16 * MIB, payloadBytes // 20)
    minimumSize = max(MIN_SIZE_MIB, (payloadBytes + overhead + MIB - 1) // MIB)
    if requestedSize is not None:
        if requestedSize < minimumSize:
            raise ValueError(f"--size-mib is too small; this payload needs at least {minimumSize} MiB")
        return requestedSize

    reserve = max(32 * MIB, payloadBytes // 5)
    desiredSize = max(MIN_SIZE_MIB, (payloadBytes + overhead + reserve + MIB - 1) // MIB)
    return ((desiredSize + 31) // 32) * 32


def CreateImage(repoRoot, output, requestedSize=None, force=False, uncompressedPaks=False):
    gameData = ValidateSources(repoRoot)
    # The image must not become part of the game-data copy on subsequent invocations.
    if output == gameData or gameData in output.parents:
        raise ValueError("output must be outside the id1 directory")
    if output.exists() or output.is_symlink():
        if not force:
            raise ValueError(f"{output} already exists; pass --force to replace it")
        if output.is_dir():
            raise ValueError(f"output is a directory: {output}")
    if requestedSize is not None and requestedSize < MIN_SIZE_MIB:
        raise ValueError(f"--size-mib must be at least {MIN_SIZE_MIB}")
    hdiutil = shutil.which("hdiutil")
    if hdiutil is None:
        raise ValueError("hdiutil is required; this script creates images on macOS")

    output.parent.mkdir(parents=True, exist_ok=True)
    # Staging and the finished image share the destination filesystem, so publishing is atomic.
    # Failed hdiutil runs remove their temporary files and leave an existing output untouched.
    with tempfile.TemporaryDirectory(prefix=".quake-usb-", dir=output.parent) as temporary:
        working = Path(temporary)
        staging = working / "files"
        omittedPacks = StageFiles(repoRoot, gameData, staging, uncompressedPaks)
        for name in omittedPacks:
            kept = name[:-4] + (".pak" if name.endswith(".pkz") else ".pkz")
            print(f"Omitting id1/{name}: the image carries id1/{kept} instead.", flush=True)
        payloadBytes, entries = MeasurePayload(staging)
        sizeMib = ImageSizeMib(payloadBytes, entries, requestedSize)
        rawImage = working / "usb.cdr"
        print(f"Creating {sizeMib} MiB FAT32 image ({payloadBytes / MIB:.1f} MiB of files)...",
              flush=True)
        subprocess.run([hdiutil, "create", "-size", f"{sizeMib}m", "-fs", "MS-DOS FAT32",
                        "-layout", "MBRSPUD", "-volname", "Q1PS2", "-srcfolder", str(staging),
                        "-format", "UDTO", "-nospotlight", str(rawImage)],
                       check=True, capture_output=True, text=True)
        if rawImage.stat().st_size != sizeMib * MIB:
            raise ValueError("hdiutil output is not the requested raw image size")
        rawImage.chmod(0o644)
        if force:
            os.replace(rawImage, output)
        else:
            # An atomic no-overwrite operation also protects against an image created while
            # hdiutil was running. TemporaryDirectory removes our remaining link afterwards.
            os.link(rawImage, output)
    print(f"Created {output}")
    print("ELFs: quake_debug.elf and quake_release.elf; adjacent game data: id1/")


def Main(argv=None):
    args = ParseArgs(argv)
    repoRoot = Path(__file__).resolve().parents[3]
    output = (args.output or repoRoot / "build" / "quake-usb.img").expanduser().absolute()
    # Resolve the parent only: --force replaces a destination symlink rather than its target.
    output = output.parent.resolve() / output.name
    try:
        CreateImage(repoRoot, output, args.size_mib, args.force, args.uncompressed_paks)
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or error.stdout or "no diagnostic output").strip()
        print(f"error: hdiutil failed (exit {error.returncode}): {detail}", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(Main())
