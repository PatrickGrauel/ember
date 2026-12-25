# Ember

A personal macOS menu bar app that warms and dims the screen.

- Warmth from 6500K down to 500K, with seven presets
- Software dimming below the system minimum
- Evening schedule that ramps warmth gradually
- Flicker-Free mode: holds the backlight at full and dims in software
- Anti-Dithering: switches off temporal dithering on Apple Silicon

Flicker-Free and Anti-Dithering use undocumented macOS calls and may break with a macOS update.

## Build

```bash
./build.sh            # builds build/Ember.app
./build.sh --install  # also copies it to /Applications
```

Requires Xcode command line tools and macOS 13 or later.
