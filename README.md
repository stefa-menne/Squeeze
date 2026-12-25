<p align="center">
  <img src="icon.png" width="110" alt="Squeeze">
</p>

<h1 align="center">Squeeze</h1>

<p align="center">
  A small macOS utility to compress images, audio, and video without wasting time.
</p>

<p align="center">
  <a href="https://github.com/stefa-menne/Squeeze/releases/latest"><strong>Download .dmg (Apple Silicon)</strong></a>
</p>

<p align="center">
  <img src="screenshots/preview-1.png" width="820" alt="Squeeze home and image compression">
</p>

<p align="center">
  <img src="screenshots/preview-2.png" width="820" alt="Squeeze audio and video compression">
</p>

---

### What it does
- **Images** — pick a max file size (MB or KB) and it finds the highest quality that fits, with a side-by-side compare slider and zoom.
- **Audio** — M4A (Apple AAC), MP3, OPUS, and FLAC, by quality preset or max size. Blocks fake FLACs and pointless bitrate upscaling.
- **Video** — H.265 and H.264 using hardware VideoToolbox, resolution scaling down to 144p, and max-size mode.
- **Menu bar or standard window** — choose in Settings whether to keep it in the menu bar (pops open when you drag a file near it) or run it as a normal app.

### Requirements
- macOS 26+ (Apple Silicon)
- `brew install jpeg-turbo ffmpeg`
