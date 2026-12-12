# UT330 THC Logger for Mac (unofficial)

A native macOS app (SwiftUI) for the **UNI-T UT330THC / UT330TH / UT330T** USB temperature & humidity data loggers.
The manufacturer only ships Windows software; this app does everything it does and more, with no driver needed.
Apple Silicon and Intel, macOS 14 or later.

> **Unofficial.** This project is not affiliated with or endorsed by UNI-T (Uni-Trend Technology).
> Product names are used only to describe compatibility. The USB protocol was worked out independently
> for interoperability; no code or files from the manufacturer are included.

![Screenshot](docs/screenshot.png)

## Features

- **Plug and go** – the logger is detected over USB, its status is read and all readings are downloaded
  (a full memory of 64 000 readings in about a second).
- **Live view** – the logger keeps recording while connected; new readings appear every few seconds,
  with macOS notifications when an alarm limit is crossed and the latest value in the menu bar.
- **Chart** – temperature and humidity (dual axis or separate charts), dew point, alarm limits, comfort band,
  marks; drag to zoom, overview strip to pan, hover read-out, click to jump to the table row.
- **Tabs** – data table (with dew point and absolute humidity, "only out-of-limit readings" filter), alarms
  (mode, threshold, delay, count, time outside, status), marks, logger information and notes, daily summary.
- **Statistics** – min / max / average / standard deviation, MKT (standard formula, logger value shown alongside).
- **All logger parameters** – description, ID, unit, report language, time zone, four alarms (mode / threshold / delay),
  calibration offsets, normal or circulatory recording, interval 10 s – 24 h, start delay, start mode
  (key / on unplug / scheduled), stop with key. Every write is verified by reading it back; the clock is synchronised.
- **Control** – stop recording, **start a new recording straight from the Mac**, one-click clock sync.
- **History** – every download is kept on the Mac (re-downloading the same record updates the entry);
  search, rename, notes, delete.
- **Export** – CSV (separator, decimal comma, date format), Excel .xlsx, PDF report (A4 with chart, alarms and
  readings table), chart PNG, JSON – the whole record or only the visible chart range.
- **Import** – CSV files written by the logger onto its "DATA LOGGER" drive or exported by this app
  (menu, drag & drop, "Open With").
- The PDF/CSV reports the logger writes onto its own USB drive are listed in the sidebar with a preview.
- Demo logger (no hardware needed) and a raw USB communication log for troubleshooting.

## Install

Download the zip from **Releases**, unzip and move the app to *Applications*.
The app is not notarised by Apple, so the first time **right-click → Open** (or allow it in
*System Settings → Privacy & Security*). On first use macOS asks for access to the removable "DATA LOGGER"
drive – allow it to see the logger's own PDF/CSV reports.

## Build from source

Command Line Tools are enough (no Xcode needed):

```bash
./scripts/build_app.sh            # builds build/UNI-T UT330 THC Logger.app
./scripts/build_app.sh --install  # and copies it to ~/Applications
```

If the newest SDK misses the SwiftUI macro plugin, the script falls back to an older installed SDK.

Unit tests (protocol parsers, a simulated logger, statistics, export/import, history):

```bash
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk swift test --scratch-path .build-test \
  -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

End-to-end self test with a real logger connected (it changes some parameters briefly and restores them):

```bash
"build/UNI-T UT330 THC Logger.app/Contents/MacOS/UNI-T UT330 THC Logger" --selftest /tmp/thc-selftest --quit-after
```

Hardware diagnostics: `swift run hwtest read|speed|stop|start|sync|restore [-v]`.

## Code layout

- `Sources/LoggerKit` – USB transports (vendor bulk interface + CDC serial port), protocol, client, logger simulator,
  statistics, export/import, history store. No UI dependencies.
- `Sources/THCLogger` – the SwiftUI app.
- `Sources/hwtest` – command-line hardware tests.
- `PROTOCOL.md` – the logger's USB protocol as documented during development.

## License

MIT – see [LICENSE](LICENSE).
