# Media3 1.11.1 FFmpeg Decoder (Audio + Video, LGPL-2.1 estricto)

Este repositorio contiene **únicamente** la receta, parches y el flujo de GitHub Actions para compilar el módulo oficial `decoder_ffmpeg` de **AndroidX Media3 1.11.1** con decodificación de **audio y video** bajo licencias compatibles con apps de código cerrado (**Apache-2.0 + BSD-3-Clause + LGPL-2.1-or-later**):

- **Módulo `decoder_ffmpeg` de `androidx/media` `1.11.1`** (Apache-2.0).
- **PR oficial [`androidx/media#1591`](https://github.com/androidx/media/pull/1591)** (`ExperimentalFfmpegVideoRenderer`, Apache-2.0).
- **`libyuv`** (BSD-3-Clause) compilado como `.so` dinámica.
- **FFmpeg 6.0** compilado **estrictamente LGPL-2.1** (`--disable-gpl --disable-nonfree --enable-shared`), enlazado dinámicamente (`libavutil.so`, `libswresample.so`, `libavcodec.so`, `libswscale.so`) y con `patches/ffmpeg-lgpl-only.patch` para excluir el ensamblador GPL de AC-3 en `aarch64`.
- **Auditoría automática en CI:**
  1. `CONFIG_GPL=0`, `CONFIG_NONFREE=0`, `CONFIG_GPLV3=0`.
  2. Escaneo de cada archivo objeto `.o` compilado de FFmpeg para comprobar cero archivos fuente GPL.
  3. Validación de `DT_NEEDED` (sin dependencias `.so.60` versionadas ni librerías faltantes).
  4. Validación de alineación ELF de **16 KB** en `arm64-v8a` y `x86_64` (Android 15+ / Google Play).
