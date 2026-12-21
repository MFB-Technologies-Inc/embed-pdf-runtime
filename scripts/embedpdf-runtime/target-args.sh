#!/usr/bin/env bash
# Copyright 2026 CloudPDF LTD
# SPDX-License-Identifier: Apache-2.0

# Prints the args.gn of a runtime target. build-target.sh writes it to the
# target's out folder; tests/target-args.test.sh checks it without a build.

set -euo pipefail

TARGET="${1:-}"
PDF_IS_COMPLETE_LIB=true
# EmbedPDF: thread-confined runtime. Off by default; enabled below for every
# non-wasm target. wasm isolates globals per-instance, so it stays off there.
EMBEDPDF_TLS_GLOBALS=false

# The oldest systems the app libraries are built for. Each is set here and
# nowhere else.
IOS_DEPLOYMENT_TARGET="17.0"
ANDROID_API_LEVEL=29
MAC_DEPLOYMENT_TARGET="13.0"

if [[ -z "$TARGET" ]]; then
  echo "usage: $0 <target>" >&2
  exit 1
fi

case "$TARGET" in
  wasm32 | wasm32-eh)
    # wasm32-eh's exception handling is in its emscripten config
    # (patches/embedpdf-runtime/wasm/config-eh.gn, rule wasm-exceptions), not
    # in its gn args: they are wasm32's.
    GN_TARGET_OS="emscripten"
    GN_TARGET_CPU="wasm"
    # No libyuv: emsdk 3.1.72's clang crashes on its WASM SIMD rows
    # (I422ToARGBRow_WASMSIMD, from the Oct 27 2026 roll). PDFium keeps its
    # own loops for pdf_use_libyuv=false; they write the same colors, and
    # leave the unused byte of a BGRx pixel as it was instead of 0xFF.
    # wasm32-eh builds with emsdk 4.0.0 instead (emsdk-version.sh), and keeps
    # pdf_use_libyuv=false too: its pixels, pad byte included, match wasm32's,
    # and its args stay identical to wasm32's, which
    # tests/fork-targets.test.sh asserts. libyuv under emsdk 4.0.0 is untested.
    EXTRA_ARGS=$'\nis_clang=false\nuse_custom_libcxx=false\npdf_use_libyuv=false'
    # build/ reads the macOS SDK whenever the host is a Mac (gn_logs.gni), but
    # PDFium's build_overrides/build.gni decides use_system_xcode only for mac
    # and iOS targets.
    if [[ "$(uname -s)" == "Darwin" ]]; then
      EXTRA_ARGS+=$'\nuse_system_xcode=true'
    fi
    ;;
  darwin-static-arm64 | darwin-static-x64)
    GN_TARGET_OS="mac"
    GN_TARGET_CPU="${TARGET##*-}"
    # SwiftPM embeds a complete archive linked against the SDK's libc++.
    # Xcode's host linker handles SDK TAPI inputs the pinned lld cannot read.
    # The fork's own floor, 14.0, not MAC_DEPLOYMENT_TARGET: the Swift package
    # that links this archive declares macOS 14.
    EXTRA_ARGS=$'\nmac_deployment_target="14.0"\nuse_custom_libcxx=false\nuse_clang_modules=false\nuse_lld=false'
    ;;
  darwin-arm64 | darwin-x64)
    # mac_deployment_target is also //build's default: stated here, the floor
    # is ours, and the archive's args.gn names it for package-xcframework.sh
    # and run-target.sh.
    GN_TARGET_OS="mac"
    GN_TARGET_CPU="${TARGET#darwin-}"
    PDF_IS_COMPLETE_LIB=false
    EXTRA_ARGS=$'\nmac_deployment_target="'"$MAC_DEPLOYMENT_TARGET"'"'
    ;;
  linux-x64)
    GN_TARGET_OS="linux"
    GN_TARGET_CPU="x64"
    PDF_IS_COMPLETE_LIB=false
    ;;
  linux-arm64)
    GN_TARGET_OS="linux"
    GN_TARGET_CPU="arm64"
    PDF_IS_COMPLETE_LIB=false
    EXTRA_ARGS=$'\narm_control_flow_integrity="none"'
    ;;
  linuxmusl-x64)
    GN_TARGET_OS="linux"
    GN_TARGET_CPU="x64"
    EXTRA_ARGS=$'\nis_musl=true\nis_clang=false\nuse_sysroot=false\nuse_custom_libcxx=false\nuse_custom_libcxx_for_host=false\nuse_glib=false'
    ;;
  linuxmusl-arm64)
    GN_TARGET_OS="linux"
    GN_TARGET_CPU="arm64"
    # No libyuv: its arm64 sources use dot-product, SVE2 and SME instructions,
    # and the musl GCC toolchain's assembler rejects them. PDFium keeps its own
    # loops for pdf_use_libyuv=false.
    EXTRA_ARGS=$'\nis_musl=true\nis_clang=false\nuse_sysroot=false\nuse_custom_libcxx=false\nuse_custom_libcxx_for_host=false\nuse_glib=false\npdf_use_libyuv=false'
    ;;
  win32-x64)
    GN_TARGET_OS="win"
    GN_TARGET_CPU="x64"
    PDF_IS_COMPLETE_LIB=false
    ;;
  win32-arm64)
    GN_TARGET_OS="win"
    GN_TARGET_CPU="arm64"
    PDF_IS_COMPLETE_LIB=false
    ;;
  ios-arm64 | ios-sim-arm64)
    # Static, unlike upstream's shared iOS library: the fork links PDFium into
    # one Rust binary (EmbedPDFBindings.xcframework), so pdf_is_complete_lib
    # keeps the default set above.
    GN_TARGET_OS="ios"
    GN_TARGET_CPU="arm64"
    IOS_ENVIRONMENT="device"
    if [[ "$TARGET" == ios-sim-* ]]; then
      IOS_ENVIRONMENT="simulator"
    fi
    # use_blink=true: PDFium decodes JPEG with libjpeg_turbo, whose BUILD.gn
    # asserts use_blink, and build/config/features.gni turns it off for iOS.
    # The library is the same without it (docs/embedpdf/fork-ledger.md, rule
    # mobile-targets). No signing: an app signs the library when it embeds it.
    # use_custom_libcxx=false: a static target that pulls in Chromium's
    # bundled libc++ ships an archive nobody can link, because that libc++ is
    # a separate target under the std::__Cr namespace that complete_static_lib
    # does not fully absorb. wasm32 and linuxmusl-x64 already set this for the
    # same reason; darwin doesn't need it only because it's a shared library
    # that resolves libc++ into itself at link time. The iOS SDK supplies
    # libc++ here instead.
    # use_clang_modules=false: Chromium's explicit libc++ header modules
    # (std_core et al., build/config/c++/modules.gni) are always built from
    # Chromium's vendored libc++ headers regardless of use_custom_libcxx. With
    # the system libc++ selected above, that vendored copy and Apple's SDK
    # copy disagree on macro definitions (_LIBCPP_ALIGNOF) and redeclare the
    # same types (integral_constant), and module compilation fails outright.
    # Confirmed by building obj/buildtools/third_party/libc++/std_core/module.pcm
    # with and without this flag on 2026-09-04.
    EXTRA_ARGS=$'\ntarget_environment="'"$IOS_ENVIRONMENT"$'"\nios_deployment_target="'"$IOS_DEPLOYMENT_TARGET"$'"\nios_enable_code_signing=false\nuse_blink=true\nuse_custom_libcxx=false\nuse_clang_modules=false'
    ;;
  android-arm64 | android-x64)
    # Static, unlike upstream's shared Android library: the fork links PDFium
    # into one Rust binary (the uniffi .so), so pdf_is_complete_lib keeps the
    # default set above. android_ndk_api_level sets the compiler's
    # --target=<abi><level>.
    # use_custom_libcxx=false: a static target that pulls in Chromium's
    # bundled libc++ ships an archive nobody can link, because that libc++ is
    # a separate target under the std::__Cr namespace that complete_static_lib
    # does not fully absorb. wasm32 and linuxmusl-x64 already set this for the
    # same reason; darwin doesn't need it only because it's a shared library
    # that resolves libc++ into itself at link time. The NDK supplies libc++
    # here instead.
    # use_clang_modules=false: needed here for the same reason as on iOS, and
    # CONFIRMED on Linux rather than assumed. Chromium builds explicit libc++
    # header modules from its own vendored copy regardless of
    # use_custom_libcxx, and with that copy no longer staged the generated
    # module map points at headers that are not there:
    #   FAILED: obj/build/modules/android-arm64/std_core/module.pcm
    #   While building module 'std_core':
    #   __cstddef/byte.h:13:10: fatal error: '__fwd/byte.h' file not found
    # The NDK's libc++ turned out to hit this too, so being closer to upstream
    # LLVM than Apple's fork does not help.
    GN_TARGET_OS="android"
    GN_TARGET_CPU="${TARGET#android-}"
    EXTRA_ARGS=$'\nandroid_ndk_api_level='"$ANDROID_API_LEVEL"$'\nuse_custom_libcxx=false\nuse_clang_modules=false'
    ;;
  *)
    echo "unknown target: $TARGET" >&2
    exit 1
    ;;
esac

# EmbedPDF: enable per-thread PDFium globals everywhere except wasm, where each
# instance already isolates globals via its own linear memory. This is a prefix
# match, not an equality test, so that every wasm variant is covered.
if [[ "$TARGET" != wasm32* ]]; then
  EMBEDPDF_TLS_GLOBALS=true
fi

# pdf_enable_brotli=false: /BrotliDecode needs a config at start-up, and
# EPDF_InitThread passes none, so the decoder (about 165 KB) would never run.
cat <<EOF
is_debug=false
treat_warnings_as_errors=false
pdf_use_skia=false
pdf_enable_xfa=false
pdf_enable_v8=false
is_component_build=false
clang_use_chrome_plugins=false
pdf_is_standalone=true
use_debug_fission=false
pdf_is_complete_lib=$PDF_IS_COMPLETE_LIB
pdf_use_partition_alloc=false
pdf_enable_brotli=false
embedpdf_thread_local_globals=$EMBEDPDF_TLS_GLOBALS
symbol_level=0
target_os="$GN_TARGET_OS"
target_cpu="$GN_TARGET_CPU"${EXTRA_ARGS:-}
EOF
