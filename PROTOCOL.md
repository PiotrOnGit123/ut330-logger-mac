# UNI-T UT330THC – USB protocol notes

Determined from captures, the official Windows/Android software (static analysis only) and testing
on a real UT330THC (firmware of 2022, S/N C23255xxxx). "Verified" = tested on hardware.

## USB device

VID 0x5656, PID 0x4608, product "UT330THC Device". Composite device:

| Interface | Class | Use |
|---|---|---|
| IF0/IF1 | CDC ACM | serial port `/dev/cu.usbmodem…` – "PC protocol" of the Windows software |
| IF2 | Mass storage | FAT12 volume "DATA LOGGER" with the CSV (GB18030) + PDF report the firmware writes at plug-in |
| IF3 | Vendor 0xFF | bulk EP 0x04 OUT / 0x84 IN, 64 B – "phone protocol" of the Android app |

macOS needs no driver or entitlement: IOUSBHost for IF3, POSIX termios for the serial port.

## Framing

`5A A5 len body… cs_lo cs_hi`, cs = len + Σbody + 0xFF (little endian). The logger does not check the
checksum. Answers echo `cmd rw value…`. Firmware quirk: some vendor answers (B4) have a length byte one
too small – take the body as everything up to the end of the transfer minus 2.

## Vendor channel (IF3)

Read: `[cmd,0,0]` / `[cmd,0,0,0]`; write: `[cmd,1,val]` / `[cmd,1,lo,hi]` (LE). All verified.

| Cmd | Meaning |
|---|---|
| 04 00 DF 00 | connection check |
| A1 | serial number (len + ASCII) |
| A2 | description – read `[A2,0]`, write `[A2,1,len,bytes]` (≤ 32 ASCII) |
| B2 `[B2,0,B3,1]` | record report: 0–3 count u32; 6–11 start Y M D h m s; 12–17 stop (stale while recording); 18/20/22 T max/min/avg i16/100; 24/26/28 H max/min/avg u16/10; 30 MKT i16/100 (firmware approximation); 32 start mode; 33 status; 34–35 interval/5; 36 delay min |
| B3 | marks: count + 10 × (Y M D h m s, T i16/100, H u16/10) |
| B4 | alarm results: 0–3 modes; 4–11 delays u16 s; 12–19 counts; 20–35 durations u32 (samples); 36–39 status; 40–47 thresholds |
| B5 `[B5,0,page]` | data page, **unframed**: total pages, page, byte count LE, then 1024 × (T i16/100, H u16/10) |
| E0 / E1 / E2 | unit / report language / ID |
| E3 | clock: read `[E3,0×8]` → Y M D h m s tz; write `[E3,1,Y,M,D,h,m,s,tz]` (tz not writable here) |
| E4–EF | alarm triplets mode / limit / delay: E4–E6 T high, E7–E9 T low, EA–EC H high, ED–EF H low (T in °C×100, H ×10, delay s) |
| F0 / F1 | temperature / humidity adjust, int8 /10, −6…6 |
| F2 | recording mode 0 normal, 1 circulatory |
| F3 | interval / 5 (u16) |
| F4 | start delay (min) |
| F5 | start mode 0 key, 1 software (on unplug), 2 scheduled |
| F6 | scheduled start Y M D h m s (`30 00 00 FF FF FF` = unset) |
| F7 `[F7,1,1]` | stop recording |
| F8 | stop with key: 0 allowed, 1 not allowed, FF = allowed |
| F9 | setting time (read only) |

Status codes (B2 offset 33): 3 recording, 4 stopped by software (verified); 1 stopped by key,
2 memory full, 5 low battery (from captures / guessed). 0 = no record.

**Start now from the PC**: write F6 = logger clock + a few seconds, then F5 = 2. The logger starts a new
record at that time (erasing the old one) – works while plugged in. The logger keeps recording while
connected to USB. There is no live/realtime sensor command (A0–DF and 01–10 probed).

## Serial channel (IF0/IF1, 115200 8N1)

| Cmd | Meaning |
|---|---|
| 01 00 / 01 01 | 33-byte parameter block: 0 model (1 TH?, 2 THC, 3 T), 1 unit, 2–9 thresholds, 10–11 interval/5, 12 delay, 13 recording flag, 14 recording mode, 15 ID, 16 tz int8, 17 write flag (1 when writing), 18–23 clock, 25 stop key, 26 start mode, 27–32 scheduled time. Writing sets tz, clock and setting time atomically without interrupting a recording (verified). |
| 02 00 / 02 01 | 14-byte alarm block: modes ×4, delays ×4, temperature adjust, humidity adjust |
| 03 00 / 03 01 | language `[lang, DF, 0×12]` |
| A2 01 | description |
| B5 | configuration time |

Serial B2 returns a cached report – use the vendor channel for the report and data.
