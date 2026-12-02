#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${1:-/tmp/media3-ffmpeg-work}"
DIST="${2:-$ROOT/dist}"
INCLUDE_X86_64="${INCLUDE_X86_64:-true}"

MEDIA_TAG="1.11.1"
FFMPEG_VERSION="6.0"
FFMPEG_SHA256="57be87c22d9b49c112b6d24bc67d42508660e6b718b3db89c44e47e289137082"
LIBYUV_COMMIT="2dd4257364d39c38d79465c4ddc4b93137fe729b"
PR1591_PATCH_URL="https://raw.githubusercontent.com/Hawkynt/MediaDroyd/6c2b84f4825b4d205a987503b1d2bb321e8e929e/tools/ffmpeg/patches/0001-androidx-media-1591-ffmpeg-video-renderer.patch"
PR1591_PATCH_SHA256="ee3d1c885e59990cb53769612a51b742e58f73bfd42fbf67aa34dd4573287509"

NDK_VERSION="28.2.13676358"
ANDROID_API=23

: "${ANDROID_HOME:?ANDROID_HOME must be set}"
NDK_PATH="$ANDROID_HOME/ndk/$NDK_VERSION"
if [ ! -d "$NDK_PATH" ]; then
  echo "ERROR: Expected NDK at $NDK_PATH" >&2
  exit 1
fi

if [ "$INCLUDE_X86_64" = "true" ]; then
  ABI_LIST="arm64-v8a armeabi-v7a x86_64"
else
  ABI_LIST="arm64-v8a armeabi-v7a"
fi

# Strictly LGPL-2.1 IPTV decoders (Video + Audio)
VIDEO_DECODERS="h264 hevc mpeg2video mpeg1video mpeg4 vp8 vp9 h263"
AUDIO_DECODERS="mp2 mp1 mp3 aac ac3 eac3 dca opus vorbis flac alac pcm_s16le pcm_s16be pcm_s24le pcm_u8 pcm_mulaw pcm_alaw"
ENABLED_DECODERS="$VIDEO_DECODERS $AUDIO_DECODERS"

JOBS="$(nproc 2>/dev/null || echo 4)"
TOOLCHAIN_PREFIX="$NDK_PATH/toolchains/llvm/prebuilt/linux-x86_64/bin"
READELF_BIN="$TOOLCHAIN_PREFIX/llvm-readelf"

echo "=== Media3 $MEDIA_TAG FFmpeg LGPL-2.1 Builder ==="
echo "ABIs: $ABI_LIST"
echo "NDK:  $NDK_PATH"
echo "Jobs: $JOBS"

mkdir -p "$WORK" "$DIST"
cd "$WORK"

# 1. Clone androidx/media 1.11.1 (Apache-2.0) and apply verified PR #1591 (Apache-2.0)
if [ ! -d media ]; then
  git clone --depth 1 --branch "$MEDIA_TAG" https://github.com/androidx/media.git
fi

PR_PATCH="$WORK/0001-androidx-media-1591-ffmpeg-video-renderer.patch"
if [ ! -f "$PR_PATCH" ]; then
  curl -fsSL "$PR1591_PATCH_URL" -o "$PR_PATCH"
fi
echo "$PR1591_PATCH_SHA256  $PR_PATCH" | sha256sum -c -

cd "$WORK/media"
if ! git log -1 --format=%s | grep -q "PR1591"; then
  git apply "$PR_PATCH"
  # Ensure FfmpegLibrary loads dynamic LGPL shared libraries explicitly in dependency order
  python3 - <<'PY'
from pathlib import Path
p = Path("libraries/decoder_ffmpeg/src/main/java/androidx/media3/decoder/ffmpeg/FfmpegLibrary.java")
src = p.read_text(encoding="utf-8")
old = 'new LibraryLoader("ffmpegJNI")'
new = 'new LibraryLoader("avutil", "swresample", "avcodec", "swscale", "yuv", "ffmpegJNI")'
assert old in src, "Expected LibraryLoader(\"ffmpegJNI\") in FfmpegLibrary.java"
src = src.replace(old, new, 1)
# Media3 1.11.1 MimeTypes does not define VIDEO_PRORES constant yet (added post-1.11.1)
src = src.replace("case MimeTypes.VIDEO_PRORES:", 'case "video/prores":')
p.write_text(src, encoding="utf-8")

# Render to ANativeWindow using WINDOW_FORMAT_RGBA_8888 + libyuv SIMD color-space conversion
# (U420ToABGR / H420ToABGR / I420ToABGR). HAL_PIXEL_FORMAT_YV12 via ANativeWindow_lock is not
# guaranteed by the Android NDK contract and produces a solid green screen on Android Emulators
# (minigbm/gfxstream), TextureView, and several Android TV SoCs.
jni_path = Path("libraries/decoder_ffmpeg/src/main/jni/ffmpeg_jni.cc")
jni = jni_path.read_text(encoding="utf-8")

replacements = [
    (
        "#include <libyuv/scale.h>",
        "#include <libyuv/convert_argb.h>\n#include <libyuv/scale.h>",
    ),
    (
        "// Android YUV format. See:\n"
        "// https://developer.android.com/reference/android/graphics/ImageFormat.html#YV12.\n"
        "const int kImageFormatYV12 = 0x32315659;\n",
        "",
    ),
    (
        "    jfieldID pts_field;\n"
        "    jmethodID init_for_yuv_frame_method;",
        "    jfieldID pts_field;\n"
        "    jfieldID colorspace_field;\n"
        "    jmethodID init_for_yuv_frame_method;",
    ),
    (
        "constexpr int AlignTo16(int value) { return (value + 15) & (~15); }\n",
        "",
    ),
    (
        "codecContext->extradata = (uint8_t *) av_malloc(size + AV_INPUT_BUFFER_PADDING_SIZE);",
        "codecContext->extradata = (uint8_t *) av_mallocz(size + AV_INPUT_BUFFER_PADDING_SIZE);",
    ),
    (
        '    jniContext->pts_field = env->GetFieldID(outputBufferClass, "timeUs", "J");\n'
        '    jniContext->init_for_yuv_frame_method =',
        '    jniContext->pts_field = env->GetFieldID(outputBufferClass, "timeUs", "J");\n'
        '    jniContext->colorspace_field = env->GetFieldID(outputBufferClass, "colorspace", "I");\n'
        '    jniContext->init_for_yuv_frame_method =',
    ),
    (
        '        LOGD("init_for_yuv_frame_method! wh [%d,%d], buffer wh [%d,%d]", output_width, output_height, width, height);\n'
        '    }',
        '        LOGD("init_for_yuv_frame_method! wh [%d,%d], buffer wh [%d,%d]", output_width, output_height, width, height);\n'
        '    }\n'
        '    env->SetIntField(jOutputBuffer, jniContext->colorspace_field, color_space);',
    ),
    (
        "        int rst = ANativeWindow_setBuffersGeometry(\n"
        "                jniContext->native_window,\n"
        "                displayedWidth,\n"
        "                displayedHeight,\n"
        "                kImageFormatYV12);",
        "        int rst = ANativeWindow_setBuffersGeometry(\n"
        "                jniContext->native_window,\n"
        "                displayedWidth,\n"
        "                displayedHeight,\n"
        "                WINDOW_FORMAT_RGBA_8888);",
    ),
    (
        "    auto data_object = env->GetObjectField(jOutputBuffer, jniContext->data_field);\n"
        "    auto *data = reinterpret_cast<uint8_t *>(env->GetDirectBufferAddress(data_object));\n"
        "\n"
        "    auto frame_width = env->GetIntField(jOutputBuffer, jniContext->width_field);\n"
        "    auto frame_height = env->GetIntField(jOutputBuffer, jniContext->height_field);\n"
        "    int src_stride_y = frame_width;\n"
        "    int src_stride_uv = (frame_width + 1) / 2;\n"
        "    const int32_t height_uv = (frame_height + 1) / 2;\n"
        "    const uint64_t src_length_y = src_stride_y * frame_height;\n"
        "    const uint64_t src_length_uv = src_stride_uv * height_uv;\n"
        "\n"
        "    const int window_y_plane_size = native_window_buffer.stride * native_window_buffer.height;\n"
        "    const int32_t window_uv_plane_height = (native_window_buffer.height + 1) / 2;\n"
        "    const int window_uv_plane_stride = AlignTo16(native_window_buffer.stride / 2);\n"
        "    const int window_v_plane_height = std::min(window_uv_plane_height, native_window_buffer.height);\n"
        "    const int window_v_plane_size = window_v_plane_height * window_uv_plane_stride;\n"
        "    const auto window_bits = reinterpret_cast<uint8_t *>(native_window_buffer.bits);\n"
        "\n"
        "    int copy_result = libyuv::I420Copy(\n"
        "            data, src_stride_y,\n"
        "            data + src_length_y, src_stride_uv,\n"
        "            data + src_length_y + src_length_uv, src_stride_uv,\n"
        "            window_bits, native_window_buffer.stride,\n"
        "            window_bits + window_y_plane_size + window_v_plane_size, window_uv_plane_stride,\n"
        "            window_bits + window_y_plane_size, window_uv_plane_stride,\n"
        "            native_window_buffer.width, native_window_buffer.height\n"
        "    );\n"
        "    if (copy_result != 0) {\n"
        "        ANativeWindow_unlockAndPost(jniContext->native_window);\n"
        "        LOGE(\"I420Copy failed: %d\", copy_result);\n"
        "        return VIDEO_DECODER_ERROR_OTHER;\n"
        "    }",
        "    auto data_object = env->GetObjectField(jOutputBuffer, jniContext->data_field);\n"
        "    auto *data = data_object ? reinterpret_cast<uint8_t *>(env->GetDirectBufferAddress(data_object)) : nullptr;\n"
        "    if (!data) {\n"
        "        ANativeWindow_unlockAndPost(jniContext->native_window);\n"
        "        LOGE(\"Output buffer data is null or not direct.\");\n"
        "        return VIDEO_DECODER_ERROR_OTHER;\n"
        "    }\n"
        "\n"
        "    auto frame_width = env->GetIntField(jOutputBuffer, jniContext->width_field);\n"
        "    auto frame_height = env->GetIntField(jOutputBuffer, jniContext->height_field);\n"
        "    auto colorspace = env->GetIntField(jOutputBuffer, jniContext->colorspace_field);\n"
        "    int src_stride_y = frame_width;\n"
        "    int src_stride_uv = (frame_width + 1) / 2;\n"
        "    const int32_t height_uv = (frame_height + 1) / 2;\n"
        "    const uint64_t src_length_y = static_cast<uint64_t>(src_stride_y) * frame_height;\n"
        "    const uint64_t src_length_uv = static_cast<uint64_t>(src_stride_uv) * height_uv;\n"
        "\n"
        "    const int copy_width = std::min<int32_t>(frame_width, native_window_buffer.width);\n"
        "    const int copy_height = std::min<int32_t>(frame_height, native_window_buffer.height);\n"
        "    if (copy_width <= 0 || copy_height <= 0) {\n"
        "        ANativeWindow_unlockAndPost(jniContext->native_window);\n"
        "        return VIDEO_DECODER_SUCCESS;\n"
        "    }\n"
        "\n"
        "    const int dst_stride = native_window_buffer.stride * 4;\n"
        "    const auto window_bits = reinterpret_cast<uint8_t *>(native_window_buffer.bits);\n"
        "\n"
        "    // Convert I420 YUV to RGBA_8888 (libyuv ABGR = little-endian [R, G, B, A]).\n"
        "    int copy_result;\n"
        "    if (colorspace == 3) {\n"
        "        copy_result = libyuv::U420ToABGR(\n"
        "                data, src_stride_y,\n"
        "                data + src_length_y, src_stride_uv,\n"
        "                data + src_length_y + src_length_uv, src_stride_uv,\n"
        "                window_bits, dst_stride,\n"
        "                copy_width, copy_height\n"
        "        );\n"
        "    } else if (colorspace == 2 || (colorspace == 0 && frame_height >= 720)) {\n"
        "        copy_result = libyuv::H420ToABGR(\n"
        "                data, src_stride_y,\n"
        "                data + src_length_y, src_stride_uv,\n"
        "                data + src_length_y + src_length_uv, src_stride_uv,\n"
        "                window_bits, dst_stride,\n"
        "                copy_width, copy_height\n"
        "        );\n"
        "    } else {\n"
        "        copy_result = libyuv::I420ToABGR(\n"
        "                data, src_stride_y,\n"
        "                data + src_length_y, src_stride_uv,\n"
        "                data + src_length_y + src_length_uv, src_stride_uv,\n"
        "                window_bits, dst_stride,\n"
        "                copy_width, copy_height\n"
        "        );\n"
        "    }\n"
        "    if (copy_result != 0) {\n"
        "        ANativeWindow_unlockAndPost(jniContext->native_window);\n"
        "        LOGE(\"YUV->RGBA conversion failed: %d\", copy_result);\n"
        "        return VIDEO_DECODER_ERROR_OTHER;\n"
        "    }",
    ),
]
for old_s, new_s in replacements:
    assert old_s in jni, f"Expected snippet not found in ffmpeg_jni.cc:\n{old_s}"
    jni = jni.replace(old_s, new_s, 1)
jni_path.write_text(jni, encoding="utf-8")
PY
  git add -A
  git -c user.name="Builder" -c user.email="builder@localhost" -c commit.gpgsign=false \
    commit -qm "Apply Apache-2.0 PR1591 FfmpegVideoRenderer"
fi

MODULE_MAIN="$WORK/media/libraries/decoder_ffmpeg/src/main"

# 2. Fetch FFmpeg 6.0 (LGPL-2.1-or-later, unmodified upstream tarball)
if [ ! -d "$MODULE_MAIN/jni/ffmpeg" ]; then
  FFMPEG_TAR="$WORK/ffmpeg-$FFMPEG_VERSION.tar.xz"
  curl -fsSL "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" -o "$FFMPEG_TAR"
  echo "$FFMPEG_SHA256  $FFMPEG_TAR" | sha256sum -c -
  tar -xJf "$FFMPEG_TAR" -C "$MODULE_MAIN/jni"
  mv "$MODULE_MAIN/jni/ffmpeg-$FFMPEG_VERSION" "$MODULE_MAIN/jni/ffmpeg"
fi

# 3. Fetch libyuv (BSD-3-Clause)
if [ ! -d "$MODULE_MAIN/jni/libyuv" ]; then
  git clone https://chromium.googlesource.com/libyuv/libyuv "$MODULE_MAIN/jni/libyuv"
  git -C "$MODULE_MAIN/jni/libyuv" checkout "$LIBYUV_COMMIT"
fi

# 4. Build libyuv.so (shared, 16 KB aligned) for selected ABIs
echo "=== Building libyuv.so ==="
cd "$MODULE_MAIN/jni/libyuv"
for abi in $ABI_LIST; do
  rm -rf "build-$abi"
  mkdir -p "build-$abi" "android-libs/$abi"
  cmake -S . -B "build-$abi" \
    -G "Unix Makefiles" \
    -DCMAKE_TOOLCHAIN_FILE="$NDK_PATH/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$abi" \
    -DANDROID_PLATFORM="$ANDROID_API" \
    -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=ON \
    -DBUILD_STATIC_LIBS=OFF \
    -DANDROID_STL=c++_shared \
    -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-z,max-page-size=16384"
  cmake --build "build-$abi" -j"$JOBS"
  cp -L "build-$abi/libyuv.so" "android-libs/$abi/libyuv.so"
done

# 5. Build FFmpeg 6.0 shared libraries (strictly LGPL-2.1, zero GPL, 16 KB aligned)
echo "=== Building FFmpeg $FFMPEG_VERSION (LGPL-2.1 shared) ==="
COMMON_OPTIONS="
  --target-os=android
  --enable-cross-compile
  --disable-static
  --enable-shared
  --disable-doc
  --disable-programs
  --disable-everything
  --disable-avdevice
  --disable-avformat
  --disable-postproc
  --disable-avfilter
  --disable-symver
  --enable-swresample
  --enable-swscale
  --enable-pic
  --disable-v4l2-m2m
  --disable-vulkan
  --extra-ldexeflags=-pie
"
for dec in $ENABLED_DECODERS; do
  COMMON_OPTIONS="$COMMON_OPTIONS --enable-decoder=$dec"
done

audit_ffmpeg_build() {
  local abi="$1"
  echo "--- Auditing FFmpeg LGPL compliance for $abi ---"
  grep -q "^#define CONFIG_GPL 0$" config.h || { echo "AUDIT FAILED: CONFIG_GPL != 0 ($abi)" >&2; exit 1; }
  grep -q "^#define CONFIG_NONFREE 0$" config.h || { echo "AUDIT FAILED: CONFIG_NONFREE != 0 ($abi)" >&2; exit 1; }
  grep -q "^#define CONFIG_GPLV3 0$" config.h || { echo "AUDIT FAILED: CONFIG_GPLV3 != 0 ($abi)" >&2; exit 1; }
  if find libavcodec/aarch64 -name 'ac3dsp_*.o' 2>/dev/null | grep -q .; then
    echo "AUDIT FAILED: GPL aarch64 AC-3 NEON object was compiled ($abi)" >&2
    exit 1
  fi
  # Scan every compiled .o source file for GPL-only headers
  local bad_sources=""
  while IFS= read -r obj; do
    local base="${obj%.o}"
    for ext in c S asm; do
      if [ -f "${base}.${ext}" ]; then
        if grep -q -E 'GNU General Public License|GNU GPL' "${base}.${ext}" && \
           ! grep -q -E 'Lesser General Public|Library General Public|LGPL' "${base}.${ext}"; then
          bad_sources="${bad_sources} ${base}.${ext}"
        fi
      fi
    done
  done < <(find libavcodec libavutil libswresample libswscale -name '*.o')
  if [ -n "$bad_sources" ]; then
    echo "AUDIT FAILED: GPL-only source compiled into $abi:$bad_sources" >&2
    exit 1
  fi
  echo "LGPL object audit PASSED for $abi."
}

cd "$MODULE_MAIN/jni/ffmpeg"
for abi in $ABI_LIST; do
  echo "--- Configuring & building FFmpeg for $abi ---"
  case "$abi" in
    arm64-v8a)
      ./configure \
        --libdir="android-libs/$abi" \
        --arch=aarch64 \
        --cpu=armv8-a \
        --cross-prefix="$TOOLCHAIN_PREFIX/aarch64-linux-android${ANDROID_API}-" \
        --cc="$TOOLCHAIN_PREFIX/aarch64-linux-android${ANDROID_API}-clang" \
        --cxx="$TOOLCHAIN_PREFIX/aarch64-linux-android${ANDROID_API}-clang++" \
        --nm="$TOOLCHAIN_PREFIX/llvm-nm" \
        --ar="$TOOLCHAIN_PREFIX/llvm-ar" \
        --ranlib="$TOOLCHAIN_PREFIX/llvm-ranlib" \
        --strip="$TOOLCHAIN_PREFIX/llvm-strip" \
        --extra-cflags="-Wno-incompatible-function-pointer-types" \
        --extra-ldflags="-Wl,-z,max-page-size=16384" \
        $COMMON_OPTIONS
      ;;
    armeabi-v7a)
      ./configure \
        --libdir="android-libs/$abi" \
        --arch=arm \
        --cpu=armv7-a \
        --cross-prefix="$TOOLCHAIN_PREFIX/armv7a-linux-androideabi${ANDROID_API}-" \
        --cc="$TOOLCHAIN_PREFIX/armv7a-linux-androideabi${ANDROID_API}-clang" \
        --cxx="$TOOLCHAIN_PREFIX/armv7a-linux-androideabi${ANDROID_API}-clang++" \
        --nm="$TOOLCHAIN_PREFIX/llvm-nm" \
        --ar="$TOOLCHAIN_PREFIX/llvm-ar" \
        --ranlib="$TOOLCHAIN_PREFIX/llvm-ranlib" \
        --strip="$TOOLCHAIN_PREFIX/llvm-strip" \
        --extra-cflags="-march=armv7-a -mfloat-abi=softfp -Wno-incompatible-function-pointer-types" \
        --extra-ldflags="-Wl,--fix-cortex-a8 -Wl,-z,max-page-size=16384" \
        $COMMON_OPTIONS
      ;;
    x86_64)
      ./configure \
        --libdir="android-libs/$abi" \
        --arch=x86_64 \
        --cpu=x86-64 \
        --cross-prefix="$TOOLCHAIN_PREFIX/x86_64-linux-android${ANDROID_API}-" \
        --cc="$TOOLCHAIN_PREFIX/x86_64-linux-android${ANDROID_API}-clang" \
        --cxx="$TOOLCHAIN_PREFIX/x86_64-linux-android${ANDROID_API}-clang++" \
        --nm="$TOOLCHAIN_PREFIX/llvm-nm" \
        --ar="$TOOLCHAIN_PREFIX/llvm-ar" \
        --ranlib="$TOOLCHAIN_PREFIX/llvm-ranlib" \
        --strip="$TOOLCHAIN_PREFIX/llvm-strip" \
        --disable-asm \
        --extra-cflags="-Wno-incompatible-function-pointer-types" \
        --extra-ldflags="-Wl,-z,max-page-size=16384" \
        $COMMON_OPTIONS
      ;;
  esac
  make -j"$JOBS"
  audit_ffmpeg_build "$abi"
  make install-libs
  make clean
done

# 6. Copy dereferenced shared .so libraries into jniLibs so AGP packages them into the AAR
echo "=== Staging dynamic .so libraries into jniLibs ==="
rm -rf "$MODULE_MAIN/jniLibs"
for abi in $ABI_LIST; do
  mkdir -p "$MODULE_MAIN/jniLibs/$abi"
  for lib in libavutil.so libswresample.so libavcodec.so libswscale.so; do
    cp -L "$MODULE_MAIN/jni/ffmpeg/android-libs/$abi/$lib" "$MODULE_MAIN/jniLibs/$abi/$lib"
  done
  cp -L "$MODULE_MAIN/jni/libyuv/android-libs/$abi/libyuv.so" "$MODULE_MAIN/jniLibs/$abi/libyuv.so"
done

# 7. Configure Gradle ABI filters, NDK 28, and c++_shared in libraries/decoder_ffmpeg/build.gradle.kts
cd "$WORK/media"
ABI_FILTERS_KT="$(python3 -c 'import sys; print(", ".join(f"\"{a}\"" for a in sys.argv[1].split()))' "$ABI_LIST")"
python3 - "$ABI_FILTERS_KT" "$NDK_VERSION" <<'PY'
import sys
from pathlib import Path
abi_filters, ndk_version = sys.argv[1], sys.argv[2]
p = Path("libraries/decoder_ffmpeg/build.gradle.kts")
src = p.read_text(encoding="utf-8")
injection = f"""android {{
  ndkVersion = "{ndk_version}"
  defaultConfig {{
    externalNativeBuild {{
      cmake {{
        arguments("-DANDROID_STL=c++_shared")
        abiFilters({abi_filters})
      }}
    }}
  }}
"""
assert "android {" in src, "Expected android { block in decoder_ffmpeg/build.gradle.kts"
p.write_text(src.replace("android {", injection, 1), encoding="utf-8")
PY

# 8. Assemble Media3 decoder_ffmpeg release AAR
echo "=== Running Gradle :lib-decoder-ffmpeg:assembleRelease ==="
./gradlew :lib-decoder-ffmpeg:assembleRelease --no-daemon

AAR_SRC="$(find "$WORK/media/buildout" "$WORK/media/libraries/decoder_ffmpeg" -type f -name '*decoder*ffmpeg*release*.aar' 2>/dev/null | head -n 1 || true)"
if [ -z "$AAR_SRC" ]; then
  AAR_SRC="$(find "$WORK/media" -type f -name '*release*.aar' -path '*decoder*ffmpeg*' 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$AAR_SRC" ]; then
  echo "ERROR: Release AAR not found!" >&2
  find "$WORK/media" -type f -name '*.aar' >&2 || true
  exit 1
fi
echo "Found release AAR: $AAR_SRC"

OUT_AAR="$DIST/media3-decoder-ffmpeg-lgpl-$MEDIA_TAG.aar"
cp "$AAR_SRC" "$OUT_AAR"

# 9. Final AAR Audit (classes, dynamic libs, DT_NEEDED, 16 KB alignment, LGPL strings)
echo "=== Auditing final AAR: $OUT_AAR ==="
AUDIT_DIR="$(mktemp -d)"
trap 'rm -rf "$AUDIT_DIR"' EXIT
unzip -q "$OUT_AAR" -d "$AUDIT_DIR"

# 9a. Verify Java classes
for cls in FfmpegLibrary.class FfmpegAudioRenderer.class ExperimentalFfmpegVideoRenderer.class; do
  jar tf "$AUDIT_DIR/classes.jar" | grep -q "$cls" || { echo "AUDIT FAILED: Missing $cls in classes.jar" >&2; exit 1; }
done

# 9b. Verify native libs, DT_NEEDED, LGPL strings, and 16 KB alignment
SYSTEM_LIBS_RE='^(libc\.so|libm\.so|libdl\.so|liblog\.so|libandroid\.so|libz\.so|libjnigraphics\.so|libOpenSLES\.so)$'
for abi in $ABI_LIST; do
  ABI_DIR="$AUDIT_DIR/jni/$abi"
  echo "--- Auditing AAR ABI: $abi ---"
  for req in libavutil.so libswresample.so libavcodec.so libswscale.so libyuv.so libc++_shared.so libffmpegJNI.so; do
    [ -f "$ABI_DIR/$req" ] || { echo "AUDIT FAILED: Missing $req in jni/$abi" >&2; exit 1; }
  done

  # Verify LGPL license string in libavcodec.so and zero GPL/x264/x265 strings
  if strings -a "$ABI_DIR/libavcodec.so" | grep -q -E -- '--enable-gpl|--enable-nonfree|libx264|libx265'; then
    echo "AUDIT FAILED: GPL/nonfree string found in $abi/libavcodec.so" >&2
    exit 1
  fi

  for so in "$ABI_DIR"/*.so; do
    so_name="$(basename "$so")"
    # Verify DT_NEEDED entries
    while IFS= read -r needed; do
      [ -z "$needed" ] && continue
      if echo "$needed" | grep -q -E '\.so\.[0-9]+$'; then
        echo "AUDIT FAILED: Versioned SONAME dependency '$needed' in $abi/$so_name" >&2
        exit 1
      fi
      if ! echo "$needed" | grep -q -E "$SYSTEM_LIBS_RE"; then
        [ -f "$ABI_DIR/$needed" ] || { echo "AUDIT FAILED: Unresolved dependency '$needed' in $abi/$so_name" >&2; exit 1; }
      fi
    done < <("$READELF_BIN" -d "$so" | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\]/\1/p')

    # Verify 16 KB ELF LOAD alignment on 64-bit ABIs
    if [ "$abi" = "arm64-v8a" ] || [ "$abi" = "x86_64" ]; then
      BAD_ALIGN="$("$READELF_BIN" -lW "$so" | awk '$1=="LOAD" { a=$NF; if (a != "0x4000" && a != "0x10000" && a != "0x20000") print a }')"
      if [ -n "$BAD_ALIGN" ]; then
        echo "AUDIT FAILED: $abi/$so_name is NOT 16 KB aligned: $BAD_ALIGN" >&2
        "$READELF_BIN" -lW "$so" | grep LOAD >&2
        exit 1
      fi
    fi
  done
done

(cd "$DIST" && sha256sum "$(basename "$OUT_AAR")" > "$(basename "$OUT_AAR").sha256")
echo "=== ALL AUDITS PASSED ==="
ls -lh "$OUT_AAR"
cat "$OUT_AAR.sha256"
unzip -l "$OUT_AAR" | grep '\.so$'
