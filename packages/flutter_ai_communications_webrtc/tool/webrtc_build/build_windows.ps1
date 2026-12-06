# Own-host build of UNMODIFIED Google libwebrtc for Windows (A6a, ADR-0036).
#
# STUB. This script is intentionally NOT implemented. It is the hand-off for the
# later task that runs on JamieAIWindows; nothing here has ever been executed.
# The Linux script (build_linux.sh) is the reference. This stub fails fast so it
# can never produce an archive by accident.
#
# What the Windows script must do, mirroring build_linux.sh:
#   1. Preflight: free memory >= 16 GiB, free disk >= 25 GiB on the build volume
#      (outside the git worktree), one heavy job at a time (a lock file).
#   2. Fetch depot_tools at DEPOT_TOOLS_COMMIT and sync WEBRTC_COMMIT, both from
#      pin.env (parse the KEY="value" lines; do not edit the pins here).
#      Windows needs DEPOT_TOOLS_WIN_TOOLCHAIN=0 and Visual Studio 2022 with the
#      Windows 11 SDK and Debugging Tools for Windows installed.
#   3. Write gn/windows-x64.gn as out\win-<cpu>\args.gn (@TARGET_CPU@ = x64 or
#      arm64), `gn gen`, then `ninja -C out\win-<cpu> webrtc`. gn args only.
#      Re-verify the pin before building and packaging, as build_linux.sh does
#      (HEAD == WEBRTC_COMMIT, every dependency clean: gclient recurse git status).
#   4. Package webrtc.lib (obj\webrtc.lib) with the public headers (same
#      directory list as build_linux.sh), BUILD_INFO.txt, args.gn, gclient revinfo -a
#      and licences (tools_webrtc/libs/generate_licenses.py, same rule: a section for
#      every third-party library with objects in the archive)
#      into fac-libwebrtc-<ver>-r<rev>-windows-<cpu>.zip, plus a .sha256 file and
#      a manifest.json with the same fields as the Linux manifest.
#      No libc++ headers: use_custom_libcxx=false, so the shim uses the MSVC STL.
#   5. Report the same numbers as the Linux run: checkout size, wall time, peak
#      memory, archive size and sha256. Record them in README.md.
#   6. Verify with a Windows variant of check_archive.sh (dumpbin /symbols).
#
# Do not apply any patch. If a gn arg is rejected by the pinned checkout, change
# the arg in gn/windows-x64.gn and say why in README.md.

param(
    [ValidateSet('x64', 'arm64')] [string] $Cpu = 'x64'
)

throw "build_windows.ps1 is a stub (A6a phase 1 ran on Linux only). Implement it from the steps in this file's header on JamieAIWindows."
