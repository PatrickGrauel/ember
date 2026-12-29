# Ember

A personal macOS menu bar app that warms and dims the screen.

- Warmth from 6500K down to 500K, with seven presets
- Software dimming below the system minimum
- Evening schedule that ramps warmth gradually, at set times or following sunset and sunrise. Ember asks for your approximate location for this, keeps it on this Mac, and falls back to your time zone if you say no
- Evening dimming that eases in with the warmth, down to a night brightness you set. Change the brightness in the evening and your choice holds until morning
- Gentle mornings: warmth and brightness ease back to day over 45 minutes from sunrise, or from the time you set
- Learn My Brightness: notes the levels you pick through the day (on this Mac only) and, after about a week, eases brightness along the curve they form. The curve follows local sunrise and sunset, so it shifts with season and place. Your own changes always hold until the next evening or morning. Needs Flicker-Free
- Day and night map in Schedule: your sunrise and sunset, with land and bars in the warmth and brightness Ember will use at each hour
- Pause warmth for an hour or until morning, or keep normal colours in chosen apps (right-click the icon, or use the "…" button)
- Light, dark and glass looks, or match your Mac (in the "…" menu, under Appearance)
- Shortcuts: ⌃⌥⌘E turns Ember on or off, ⌃⌥⌘P pauses warmth for an hour
- Flicker-Free mode: holds the backlight near full and dims in software. The brightness keys and Control Center adjust Ember's brightness; auto-brightness is switched off while it holds and restored afterwards
- Anti-Dithering: switches off temporal dithering on Apple Silicon

Flicker-Free and Anti-Dithering use undocumented macOS calls and may break with a macOS update.

A short setup guide opens the first time you run Ember. You can reopen it from the "…" menu.

## Build

```bash
./build.sh            # builds build/Ember.app
./build.sh --install  # also copies it to /Applications
```

Requires Xcode command line tools and macOS 13 or later.

## License

[MIT](LICENSE)
