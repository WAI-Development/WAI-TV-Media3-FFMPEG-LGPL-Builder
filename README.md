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

> Este repositorio **no contiene código fuente de WAI TV** y se publica de forma independiente para cumplir con la oferta de código fuente de **LGPL-2.1** (`COPYING.LGPL-2.1`).

---

## Cómo compilar en GitHub Actions (~5–8 minutos)

1. Crea un **repositorio público nuevo** en GitHub (por ejemplo: `wai-tv-media3-ffmpeg-lgpl`).
   - *Mantén el repositorio de WAI TV 100% privado; solo sube el contenido de esta carpeta `media3-ffmpeg-lgpl-builder/`.*
2. Abre PowerShell dentro de `media3-ffmpeg-lgpl-builder/` y sube los archivos:
   ```powershell
   git init
   git branch -M main
   git add .
   git commit -m "Initial Media3 1.11.1 FFmpeg LGPL-2.1 builder"
   git remote add origin https://github.com/TU_USUARIO/wai-tv-media3-ffmpeg-lgpl.git
   git push -u origin main
   ```
3. En GitHub, entra a **Actions → Build Media3 1.11.1 FFmpeg LGPL-2.1 AAR → Run workflow**:
   - **`include_x86_64`**: déjalo en `true` si quieres probar también en el emulador Android de Windows; para producción pura ARM (APK más liviano) puedes correrlo con `false`.
   - **`create_release`**: actívalo (`true`) si quieres publicar un Release permanente con el `.aar`.
4. Cuando termine en verde (~5–8 min), descarga el artefacto **`media3-decoder-ffmpeg-lgpl-1.11.1`** y copia `media3-decoder-ffmpeg-lgpl-1.11.1.aar` dentro de `app/libs/` en WAI TV.
