# BLE project handoff

Last updated: 2026-12-11. Update this file after each meaningful test or change,
including the result, relevant commit, and remaining work. Share the updated
file through the repository's normal Git workflow so other checkouts receive it.

The app and sensor firmware are separate repositories. Mac and Windows also use separate checkouts: verify each checkout's repository, branch, commits, and local changes before transferring work. A commit in one checkout does not automatically update another.

## Status and heat map options, app 2.2.1+13

- The Dashboard and Analysis app bars show uptime for each glove. Details
  shows the local time of the latest received status frame as HH:mm:ss.
- **Heat map options** controls palm or back view, panel order, and which
  hand is assigned to each glove. The three settings are independent and
  persist across Analysis visits for the app session.
- The combined section shows the mean of the two fresh fused vibration
  estimates alongside the percussion sums. The Nyquist explanation appears
  once under **Frequency bands**.
- All 195 Flutter tests and 27 focused Chrome tests passed, including the
  heat map popup at 320 px with 200% text scaling. Static analysis, the web
  release build, and the macOS debug build passed. Sensor input was simulated.

## App version and glove action targets

- The dashboard and Analysis app bars display the installed release version
  from `package_info_plus`. This dependency requires Flutter 3.38.1 and Dart
  3.10 or later.
- **Device actions** has its own Host or Slave target, with Host selected
  on a new connection. Stream settings continue to apply to the Host.
  Slave actions use the Host's optional `0023` relay characteristic and
  report success only after a matching Slave acknowledgement.
- The companion `Glove_Firmware` checkout contains the relay implementation.
  ESP-IDF 6.1 builds passed for ESP32-S3 Host and Slave, and the firmware
  packet and result lifecycle regression passed. To use the selector on
  hardware, install the updated firmware on the Host. The Slave can keep its
  current firmware if it supports the requested action.
- All 193 Flutter tests and 6 focused Chrome tests passed. Static analysis,
  the web release build, and the macOS debug build passed. The simulated BLE
  tests cover acknowledgement, rejection, legacy Host compatibility, and loss
  of the selected Slave during Power Off confirmation. Physical relay action
  testing is pending.

## Paired glove analysis, app 2.2.0+12

- Analysis subscribes to both glove slots independently of the dashboard
  selection. Heat maps and readouts clear per glove when its stream resets.
  Both panes share the chosen IMU signal and frequency bands. ADC channels and
  vibration gates remain per glove.
- Heat maps default to Host right hand and Slave left hand. **Swap glove hands**
  reverses both drawings while keeping sensor slots and channel assignments.
  The choice persists across Analysis visits during the app session.
- Combined ADC and fused percussion add the two valid individual estimates.
  History compares both glove slots on a shared frequency scale. The glove
  selection applies to timed recording and buffer export, with one CSV
  identifying each row by `glove_slot`.
- After adding handedness, all 187 Flutter tests and 17 focused Chrome tests
  passed, along with static analysis. Paired analysis tests use simulated
  sensor data. They cover desktop and narrow layouts, summed rates, peer
  interruption, selective CSV export, and swapping hands across Analysis
  visits. The web release and macOS debug builds passed before the handedness
  change.

## Glove status and RSSI, app 2.1.0+11

- The dashboard and analysis top bars show both connected gloves in a relay
  session. The glove picker continues to select the plotted data. Device
  Details uses fixed columns for live status.
- App 2.1.0 requests the RSSI status extension when status notifications are
  enabled. The Host icon shows the app link and the Slave icon shows the
  inter-glove link. Older firmware continues to supply legacy status fields.
  On Windows, turn on **Status** in Stream Settings to see these readings.
  [Status packet layout](docs/BATCH_PROTOCOL_V3.md#status-frame-kind4)
- All 181 Flutter tests passed, and 7 of them also passed in Chrome.
  Static analysis and the web release build passed. The BLE tests use
  simulated devices.

## IMU recovery actions, app 2.0.1+10

- **Recover IMU stall** sends `0x09`, which schedules sensor reconfiguration on
  firmware 2.0.1 or later. **Reset DMP FIFO** keeps the existing `0x06` command
  for DMP builds. The two controls target the Host in a relay session.
- The panel shows the result of the BLE write. Fresh motion samples confirm
  that the hardware recovered.

## Dual-glove relay, app 2.0.0+9

- Connect to the firmware 2.0.0 Host (`XIAO-IMU-RAW-H-xxxx`). Firmware relays
  the configured Slave's existing sensor data over the same connection.
- The dashboard and analysis keep each glove's history, sample sequence and
  status separate. CSV can identify the source glove slot. The app's control
  commands apply to the Host. [Protocol v3](docs/BATCH_PROTOCOL_V3.md)
- Verified with 171 Flutter tests, three focused Chrome tests, static analysis,
  and a web release build. A separate macOS BLE client verified both IMU and
  AUX streams plus paired status on two ESP32-S3 gloves, with dummy sensors on
  the Slave. The Flutter UI was exercised with simulated relay packets.

## Glove heat map and stable readouts, 2026-12-03

- App **1.2.3+8** on `codex/v1.2.3` maps the eight logical ADC channels to the
  supplied glove diagram. The analysis view coalesces map updates at 50 ms and
  clears expired data using the existing analysis freshness check. Frequency
  analysis keeps its one-second cadence.
- The map uses a fixed logarithmic 0–4095 color scale with a midpoint at 63
  counts and shows exact raw counts. Analysis cards reserve space for a value
  and its availability message. Battery, raw counters, and export counts keep
  stable widths.
- Verified the desktop and phone layouts with sample data. The patch passed
  168 Flutter tests, 20 focused Chrome tests, static analysis, and the web
  release build.

## Shared device status bar, 2026-11-26

- App patch **1.2.2+7** starts from `322f7ea`, published as app **1.2.1+6** on
  `codex/v1.2.1` after 158 Flutter tests passed. The status bar patch is on
  `codex/v1.2.2`.
- Both connected views use the same live status state. The top bar shows
  battery charge, IMU state and sample rates separately from BLE notification
  rates. **Details** provides board, firmware, and diagnostic counters.
  Disabling Device status clears its telemetry while rates carried in enabled
  raw IMU and ADC streams can still appear.
- The status bar passed 163 Flutter tests and 17 focused Chrome tests,
  including live packet updates while analysis is open and a disconnect on
  that route. Static analysis and the web release build passed.

## ADC notification telemetry, 2026-11-26

- App **1.2.0+5** reports separate IMU and ADC notification rates in
  packets per second. Firmware **1.5.0** provides the ADC rate through a
  112-byte v3 status frame. The app also accepts 108-byte status frames
  and displays the ADC rate as unavailable for those devices.
- The C-generated fixture covers the new frame and MTU 23 reassembly.
  [Status format](docs/BATCH_PROTOCOL_V3.md#status-frame-kind4)

## Piston fixture percussion, 2026-11-26

- Analysis opens with **Angular velocity** selected. The dashboard retains
  applied bands, IMU signal, ADC channel and per-channel gates, plot series,
  display window, history buffer size, and CSV recording duration across
  analysis page visits during the app session. The navigation regression
  passed on the Flutter VM and in Chrome.
- App patch **1.2.1+6** improves percussion readout consistency. When an
  acceleration spectral peak is marginal, the analyzer checks for repeated
  motion at the same period. After a short IMU interruption, percussion can
  resume with two seconds of continuous samples when the band is resolvable.
  The usual eight-second window preserves resolution when samples are
  continuous. The early estimate interpolates between frequency bins.
- Fused percussion still requires ADC contacts and IMU events at a consistent
  offset on the device clock. Short groups of IMU changes and IMU level peaks
  provide additional contact evidence when sharp peaks alone miss a tap.
  Computing cadence from adjacent corroborated ADC contacts avoids counting an
  unmatched contact as part of a longer cycle.
- Validation replays live BLE packets from three runs of `XIAO-IMU-RAW-75F2`
  mounted on the piston. Two runs used approximately 100 Hz for both IMU and
  ADC. A third used the app's default 45 Hz IMU request with 100 Hz ADC. The
  replay uses the app's packet decoders and production frequency analyzers.
  The fixture had no independent frequency reference in these runs.
- Comparing one-second readouts after the initial second, the count of readings
  increased with the patch in each run. All four tested timer offsets showed
  the same direction of improvement. The idle control produced no percussion
  readings across the tested offsets.

| IMU capture rate | IMU percussion, old → new | Fused percussion, old → new |
| --- | ---: | ---: |
| 100 Hz, run 1 | 42/46 → 46/46 | 39/46 → 46/46 |
| 100 Hz, run 2 | 46/56 → 54/56 | 53/56 → 55/56 |
| 45 Hz | 35/46 → 40/46 | 36/46 → 46/46 |

The second run had 29 ms and 40 ms timing stalls near the 7.3-second mark.
IMU percussion was available again at the 10-second readout, six seconds
earlier than in the previous version's replay. Across four timer offsets on
the 45 Hz run, including startup, fixed four- and six-second windows produced
98 and 142 of 185 readings respectively. The eight-second window with short-gap
recovery produced 159 of 185 readings.

Verification passed with 154 Flutter VM tests, 62 focused Chrome tests, clean
static analysis, and a web release build.

### Timing follow-up

- All 12,614 IMU and 15,155 ADC records in the three piston captures had
  consecutive sequence numbers within each capture. The six unavailable IMU
  readouts in the 45 Hz replay came from the spectral confidence check, which
  accepted the spacing of the received samples.
- At 45 Hz, the piston capture contained 235 intervals of 40 ms, exactly nine
  samples and 200 ms apart. A live capture on the same C3 running firmware
  **1.4.3** repeated the pattern 445 times. The 100 Hz FreeRTOS tick makes the
  acquisition task check every 20 ms at a 45 Hz request. Its 22.2 ms deadline
  periodically falls after the next check, giving eight 20 ms intervals and
  one 40 ms interval per 200 ms. The 50 Hz control aligned the deadline with
  the check and all 2,356 steady-state intervals were 20 ms.
- The 29 ms and 40 ms intervals in the 100 Hz piston run occurred once, at
  7.25 and 7.31 seconds. ADC continued through both gaps. The IMU
  magnetometer flag dropped at 7.20 seconds for about five seconds while
  acceleration and gyro stayed valid. That matches the firmware's five-second
  magnetometer retry interval. The synchronous magnetometer read and retry
  path can postpone the next IMU acquisition. The cause of the magnetometer
  event needs a coincident firmware log or acquisition timing trace.
- The later 100 Hz status capture delivered 6,057 IMU records over 68.2 device
  seconds, averaging 88.8 Hz. All intervals were at most 19 ms and magnetic
  data stayed valid. In the live 45, 50, and 100 Hz captures, the I²C error
  counter held at 10 and the notification-drop, queue-drop, and FIFO counters
  held at zero. Firmware assigns sequences after successful reads, so a
  contiguous stream can still under-run its requested acquisition rate.

## ADC and fused frequency analysis, 2026-11-24

- App patch **1.1.1+3** adds standalone ADC percussion and two fused ADC + IMU
  estimates to the live analysis page, frequency history, and CSV.
- Enable **Auxiliary sensor** in the dashboard subscriptions, then choose the
  input under **ADC analysis channel**. ADC percussion uses the median of tap
  intervals in the configured band. Fused percussion allows a short consistent
  offset when matching ADC taps to IMU impacts using glove timestamps. Fused
  vibration tolerates short dips during ADC highs. The optional per-channel
  **Vibration gate** uses a fixed ADC count when no recent low reference is
  available. Isolated missing and invalid samples leave usable data in the
  analysis, while a long interruption starts a shorter window.
- The dashboard regression feeds v3 IMU and ADC batches at unequal rates and
  verifies a 2 Hz percussion cadence and an 8 Hz gated vibration in the readouts
  and plot. The model tests also exercise shifted impacts, vibration outside
  the gate, absent inputs, gaps, and device clock rollover.
- An eight-second idle CoreBluetooth capture from `XIAO-IMU-RAW-75F2` decoded
  830 ADC and 547 IMU samples and produced no motion estimates. A subsequent
  30-second capture during user movement decoded 3,120 ADC and 2,723 IMU
  samples. Repeated ADC threshold crossings made the initial percussion
  detector intermittent. The revised detector smooths noise, requires a
  release between contacts, and corroborates noisy taps with rapid IMU changes.
- Replaying the motion packets produced ADC and fused percussion estimates
  near 2.6 Hz and 2.8 Hz on the two tap sequences. The two sustained presses
  produced fused vibration in the 8.8–9.8 Hz range. The replay uses the app's
  production decoders and analysis model. No independent vibration frequency
  reference was used.
- Verification passed with 141 Flutter VM tests, 28 focused Chrome tests,
  clean static analysis, and a successful web release build.

## Stable V3 publication, 2026-11-20

- App version **1.1.0+2**, branch `codex/stable-v3-fw-v1.4.1`.
  Companion firmware release **1.4.1**, branch `codex/v1.4.1`, release commit
  `67b2436`. That firmware commit already includes the fixed-slot v3 batches.
- The app includes the independent ADC sample-rate control (`0x08`, 1–200 Hz),
  enabled for firmware 1.4.1 or later with AUX available. It retains the selected
  rate across rebuilds and restores it on reconnect. IMU rate remains independent.
- A cross-repository check found matching v3 layouts, flags, deltas, status and
  fragment encoding. Status firmware versions are decoded dynamically; the
  original 1.4.0 golden fixture remains a valid compatibility test.
- Original board results below apply to firmware 1.4.0 on 2026-11-16. This
  publication does not add a new hardware test or change the platform limitations.
- Publication checks on 2026-11-20: **112 Flutter tests passed** and
  `flutter analyze --no-pub` reported no issues.
- The existing local `pubspec.lock` edits are excluded from this release commit.

## Batched protocol v3 release documentation, 2026-11-16

- Release versions: firmware **1.4.0**, app **1.1.0+2**. Production C firmware
  working tree: `/Users/kt/Github_IC/Glove_Firmware`, on
  the original `codex/batched-sensor-packets-v1.4.0` development branches.
  Current publication branches are listed above. The
  authoritative wire contract is [docs/BATCH_PROTOCOL_V3.md](docs/BATCH_PROTOCOL_V3.md).
- Every v3 raw/quaternion/AUX sensor frame and status snapshot physically
  carries two fixed-width slots. Only local slot 0 is present (`0x01` mask);
  all absent slot 1 metadata and sample/status payload bytes are zero-filled.
  Reserved space consumes actual bandwidth. There is no second-glove discovery,
  pairing, relay, or synchronization implementation.
- App compatibility retains raw/status v1/v2 and AUX v1 alongside v3. All
  accepted local batch samples expand into history/charts; raw samples also
  feed analysis and each receive their own CSV row. Glove IDs are retained;
  absent slots do not generate samples or enter local analysis.
- Raw CSV appends `device_id`, `session_id`, `glove_slot`, `sample_iso8601` to
  existing columns. Callback arrival (`received_iso8601` and `elapsed_ms`) stays
  separate from sample time derived from original device timestamp deltas.
  Charts preserve sample spacing within batches. A fragmented frame's arrival
  is its completing callback; derived sample time is not synchronized acquisition
  wall time. Retained raw history keeps device/session provenance across reconnects.
- Preferred ATT MTU 247 fits four raw rows in 220 bytes, including reserved
  slot bytes. Android requests 247; other platforms negotiate independently.
  If a single row cannot fit, ordered `0xF3` fragments retain the complete frame
  layout. App reassembly is bounded to one frame per stream, at most 512 bytes,
  with a one-second expiry; invalid/incomplete frames emit no samples. Reset
  reassembly at disconnect/unsubscribe/new fragment 0.
- Firmware uses 64-sample queues per stream, an 80 ms maximum batch flush wait,
  and bounded retry of the same prepared frame/fragment on transient enqueue
  failure; pending batches expire after 500 ms. Overflow discards oldest unread
  samples with counters. Connection/subscription boundaries clear pending data.
  Sampling Hz and notification packet Hz are separate: command `01` requests
  IMU acquisition rate; the app labels this control **IMU Sample Rate**.
- Verification: all **110 Flutter tests** pass; static analysis is clean and
  the web release builds. Production C codec, queue, sender, ADC and raw/DMP
  magnetometer suites pass ASan/UBSan; all ten firmware syntax variants pass.
  C-generated packet fixtures decode identically in Dart, including MTU23
  fragment reassembly. Native sender tests reproduce and prevent MTU/expiry
  completion races; queue tests prevent mixed measured-rate batch rejection.
- Final raw image was flashed to `XIAO-IMU-RAW-75F2` (XIAO ESP32-C3). A macOS
  CoreBluetooth/Bleak run negotiated MTU247 and requested 45/90/200/45 Hz for
  15 seconds each. It received **3,632 raw samples / 963 notifications** and
  **5,870 dummy ADC samples / 1,174 notifications**, plus status snapshots.
  There were no sequence gaps, malformed frames, disconnections, magnetic
  invalidity/overflow, or increments in notification/sample/FIFO/I2C loss
  counters. Physical acquisition remained below requested 200 Hz; this is
  reported separately from packet rate, rather than hidden by batching.
- Unsubscribe/resubscribe and reconnect checks passed with fresh samples and
  no stale replay. Standard battery reads remain one byte. Second-slot metadata
  and payload and inactive ADC channels were zero in every checked frame.
- Validation details and limits: [docs/VALIDATION_V3.md](docs/VALIDATION_V3.md).
  Firmware stores the exact counters and flashed binary SHA256 in
  `tests/hardware/batch_v3_1.4.0_2026-11-16.json`. AUX was a dummy source, not
  electrical input. These hardware checks used a Bleak harness, not Flutter UI.
- macOS release compilation is blocked in Flutter/Xcode framework architecture
  verification (`lipo`); Windows, Android, iOS and Linux builds/hardware were
  not verified for this release. Physical DMP and hardware MTU23 links remain
  untested. Earlier native crashes/Windows radio issues are not declared fixed.
  The app's existing `pubspec.lock` edits were preserved. These validation
  notes describe the original working changes; publication is recorded above.

## Known work

- App `8f3296c` stabilized Mac Chrome BLE streaming and controls; `f086047` subsequently attempted to improve the Windows BLE connection lifecycle. The latter is **not verified on Windows native or Chrome hardware**.
- The firmware repository on this Mac currently has HEAD `f97e7c83cabda4158e3f3f6879b34a17116fdc50` (`Refactor sensor firmware and stabilize BLE streaming`). An earlier session reported firmware commit `6b8093b`; it exists locally, but check the destination checkout's history rather than assuming its state.
- Mac Chrome testing with the board nearby succeeded at 10 Hz: a recovery command completed, streaming continued for a minute, and the reported drop counter did not increase. Earlier tests saw radio timeouts and BLE buffer exhaustion; 25 Hz still showed occasional drops. The app now requests 45 Hz by default; that rate has not been verified in this hardware session.
- Firmware changes include requesting a longer BLE supervision timeout and clearing stale subscriptions on disconnect. Build and flash state on another machine or board must be checked independently.

## Next session

1. Inspect both checkouts and bring the intended app and firmware commits into the Windows environment using the project's normal workflow. Preserve any local changes.
2. With the sensor nearby, test Windows native and Chrome separately: scan, connect, discover services, stream, send a command, and confirm the connection remains stable. Record duration, stream rate, sequence gaps, and drop-counter changes. Exercise disconnect and reconnect as well.
3. If a disconnect or loss recurs, collect app logs and firmware serial logs, including disconnect reason, negotiated connection parameters, and notification errors. Compare results at 10 Hz and 25 Hz before changing defaults. Fix the observed cause and repeat both client tests.
4. Run the relevant Flutter analysis/build and firmware checks for any changes. Record tested versions, results, and remaining limitations here for the next session.

## Windows investigation, 2026-10-30

- Checkout: Windows app branch `NO_DMP`, starting commit `038250c`; subsequent changes are recorded in Git.
  Flutter 3.47.5, universal_ble 3.1.1, Windows 10.0.26200.9168.
  Sensor firmware version and serial logs were not available.
- A native Flutter probe found the powered XIAO-IMU-RAW. One connection attempt
  timed out after 30 seconds while the plugin waited in WinRT
  `BluetoothLEDevice.GetGattServicesAsync(Uncached)`. A later attempt connected,
  discovered seven services and received 152 raw notifications over 15 seconds
  at approximately 10 Hz, then disconnected. Reconnect stalled at the same
  uncached service query and timed out after 90 seconds. No command or 25 Hz
  run was tested. A longer timeout alone did not solve reconnect reliability.
- universal_ble invalidates a pending connection on disconnect, but a timed-out
  underlying WinRT service query may remain in flight; investigate the plugin,
  Windows Bluetooth adapter and firmware serial disconnect logs before retrying
  repeatedly or attributing the failure to subscriptions.
- The app now prevents overlapping subscription changes per stream, ignores
  stale completions after disconnect, and blocks further changes to a stream
  after a timeout until reconnect. Chrome scan UI now releases its scanning
  state when the device chooser closes and does not queue a stop behind it.
  These address distinct lifecycle defects; neither proves the Windows link
  failure is fixed.
- Flutter Windows and web release builds passed. The three subscription-gate
  unit tests passed. The Chrome widget test runner stalled before loading, and
  the computer-use runtime failed to start with Windows error 1385, so Windows
  Chrome hardware testing remains outstanding. Flutter analysis retains six
  pre-existing lint findings.
- Next: gather firmware serial logs and Windows/plugin logs during the stalled
  WinRT query; reproduce on another Windows Bluetooth adapter if available.
  Then verify Windows native and Chrome scan, connection, streaming at 10 and
  25 Hz, command, disconnect and reconnect, recording durations and drops.
  Test the Chrome chooser widget test on a working browser test runner.

## Follow-up Windows hardware test, 2026-10-30

- The Windows command sandbox and computer-use runtime still failed to start
  with CreateProcessWithLogonW error 1385; elevated commands worked. The
  browser widget-test runner again stalled while loading.
- With COM4 monitoring open (opening it reset the ESP32-C3), a fresh native
  connection succeeded in 2.63 seconds. At 10 Hz it delivered 27 raw
  notifications and then stopped after about 3 seconds. Firmware repeatedly
  logged raw notification enqueue failure rc=6 (BLE_HS_ENOMEM); raw drop count
  reached 168 and firmware reported supervision timeout reason 0x0208 around
  22 seconds after connection. Windows had not emitted a disconnect event
  by 45 seconds. A later scan did not find the device within 20 seconds, so
  25 Hz was not verified. Do not assume this was a UI-only freeze.
- The Windows firmware checkout at
  C:/Users/ckchow/Desktop/Project_local/@DEV/ESP-IDF/xiao_imu_ble is on main
  at eacc082, with an existing modified sdkconfig.defaults. It does not contain
  the observed enqueue-failure log and is not the handoff's f97e7c8 revision.
  Remote main points to 92468d5; f97e7c8 is not in this checkout. Obtain the
  matching source before modifying or flashing firmware; preserve local edits.
- The app now warns after 10 seconds without raw notifications while the
  stream is enabled, without assuming disconnect or automatically retrying.
  The rate control distinguishes the rate to send from a rate actually sent.
  Opt-in diagnostics (`--dart-define=BLE_DIAGNOSTICS=true`; use two ASCII
  hyphens) report raw notifications, inferred gaps and last-packet age.
  These changes improve diagnosis and recovery but do not fix NimBLE
  buffer exhaustion.
- Flutter tests: 10 VM tests passed; web and Windows release builds passed (Windows passed after stopping an abandoned probe build). Chrome hardware testing was handed to the user via a local
  diagnostic server; capture its result and firmware logs when available.
  Existing Flutter analysis has six pre-existing diagnostics.

- The user identified C:/Users/ckchow/Desktop/Glove_Firmware as an imported
  repository. It is a different repository at 848bcc7; f97e7c8 and the exact
  enqueue-failure log are absent. Existing edits to main/Kconfig.projbuild and
  main/imu/imu_manager.c were preserved. Its source cannot be assumed to
  match the flashed sensor. See the Chrome retest below.

## Chrome connection log follow-up, 2026-10-30

- User reported Chrome `UniversalBleException` with `Could not connect to device ... for unknown reason`, before physical-connection, discovery or subscription logs. A previous `connected=true packets=0` line alone does not prove setup completed.
- universal_ble 3.1.1 uses flutter_web_bluetooth 1.2.0 for `gatt.connect()`. That dependency replaces a browser DOM NetworkError with a generic message and drops the original details. The specific cause is unknown. A fresh attempt after a sensor restart, paired with firmware logs, is needed. Avoid modifying the Pub cache.

## Chrome retest, 2026-10-30

- After the user selected XIAO-IMU-RAW in Chrome's Bluetooth picker, the app connected and completed setup. Raw IMU streaming continued for over one minute at a requested 25 Hz; the displayed buffer grew from 111 to 1,888 samples, and the displayed raw rate was 25–26 Hz. No stall was observed during this run.
- Device status notifications were disabled; dashboard drop counters were not live and must not be interpreted as zero drops. No serial log, sequence-gap total, command, disconnect or reconnect test was captured. Native reliability and the previously observed firmware buffer exhaustion remain unresolved.

## AUX ADC visualization

- Added an AUX v1 decoder and an eight-channel raw-count chart to the dashboard. Enable the auxiliary subscription; notifications require an ATT MTU of at least 25. The 22-byte firmware packet uses signed 16-bit channel values.
- IMU history duration and ADC history sample limits are selectable. Control selections survive dashboard rebuilds and are reapplied on reconnect.
- On macOS Chrome, a live sensor delivered all eight ADC channel values; selection and both buffer controls worked. A 14 Hz setting survived scrolling and reconnect, and ADC notifications resumed. The reported drop counter stayed at zero during the observed session. A resized IMU buffer CSV download completed; its contents were not inspected because macOS denied access to Downloads.
- Android requests a larger MTU before enabling AUX; this and Windows/native BLE remain unverified on hardware. Web, Windows and macOS manage MTU outside the app.
- Ten automated tests and the web build passed after the MTU and partial slow-mode failure fixes. On the final build, the identified ADC test sensor connected after a fresh scan, displayed all eight ADC channels, and stayed connected while slow mode was toggled on and off. The rate returned to 10 Hz and the drop counter remained zero. Two XIAO-IMU-RAW devices appeared in Chrome, so verify the selected device. The ADC values observed were static; electrical input changes were not tested.

## Windows and Mac integration, 2026-10-30

- Integrated Windows app commit `47e79cb` with the Mac ADC, buffer and persistent-control changes. The last successfully sent rate now survives dashboard rebuilds and resets for each new connection. A timed-out raw unsubscribe resumes stall monitoring while blocking further changes until reconnect.
- On the Mac, 23 VM tests passed, including a simulated unsubscribe-timeout regression, as did the Chrome chooser test. The web release build passed. Flutter analysis reports the same six pre-existing warning/info findings.
- The combined build has not been tested with BLE hardware. Windows native disconnects and the firmware buffer exhaustion documented above remain unresolved; the tests do not establish Windows hardware stability.

## Windows native crash reproduction, 2026-10-30

- User reported that the native window closes during connection in VS Code debug mode. No corresponding Application Error or Windows Error Reporting event or local crash dump was found.
- At app commit 5b778a6, flutter run -d windows --dart-define=BLE_DIAGNOSTICS=true connected to the sensor, streamed 2,062 raw packets over about 82 seconds with zero inferred gaps, disconnected and reconnected successfully. The session was stopped normally with exit code 0. The reported intermittent crash was not reproduced.
- Flutter emitted repeated AXTree accessibility update errors after computer-use accessibility inspection. The client remained open; whether those errors relate to the reported crash is unknown. Capture a failing VS Code Debug Console log and the exact trigger before making a targeted fix.
- flutter test --no-pub: 23 tests passed. This does not establish that the native crash is fixed.

- Further native debug stress testing on 2026-10-30: two reconnects succeeded; with raw, auxiliary and status enabled and a requested 98 Hz, the app remained open for over 30 seconds, then reconnected successfully at high load. The firmware drop counter rose to 236 and app diagnostics showed 31 inferred gaps before reconnect. This demonstrates packet loss at high load; it did not reproduce the reported window-close crash.

## Windows crash investigation, 2026-11-01

- User supplied VS Code output showing Flutter accessibility_bridge.cc(114) AXTree update errors (orphan nodes and nodes left pending), followed by `Lost connection to device` and `Exited`. No exception code or stack was provided. Earlier controlled runs showed the same AXTree errors without a process exit, so causality remains unconfirmed.
- Flutter upstream issues #182444 and #190357 describe related Windows accessibility tree failures; the app does not match their exact reproductions. Do not disable accessibility as a speculative fix.
- No matching Windows Application Error/WER events or local crash dumps found. On 2026-10-30 a native stress run with three streams and requested 98 Hz stayed open and reconnected; firmware drop counter rose to 236 and 31 sequence gaps were inferred. On 2026-11-01 the Windows debug executable built, but native computer-use was unavailable and no new hardware run completed. The crash remains unresolved.

## Single-glove live IMU analysis, 2026-11-01

- Added a live analysis page, accessible from the connected dashboard. It
  receives a separate session-scoped raw stream, clears on connection changes
  and hides estimates when samples stop. The user can choose accelerometer or
  gyroscope data and edit two exploratory search bands.
- Frequency candidates use an 8-second device-timestamp window, linear
  resampling for minor timing variation, per-axis mean removal and Hann
  windowing, and combined XYZ spectral power. Long gaps and invalid samples
  are rejected. Peak-visibility guards are heuristic, not clinical thresholds.
  No diagnostic, technique-quality or treatment-effectiveness claim is made.
- Displayed sample rate and Nyquist limit refer to the received data. The
  search stops below Nyquist; physical aliasing, firmware filtering, harmonics
  and measurement accuracy remain unvalidated. Default bands are exploratory
  placeholders, not clinically established frequency ranges.
- 37 Flutter VM tests passed, including synthetic signals and a mocked BLE
  connection-to-analysis flow. The web release build passed. Flutter analysis
  reported the same six pre-existing diagnostics. The user declined live
  hardware testing for this run; accuracy and the native crash remain unverified.
- Windows release build was attempted but did not complete; it was stopped after
  stalling. No hardware run was performed. Re-run the Windows build and test
  with the sensor when available.

## Frequency history and recording, 2026-11-02

- The live analysis page plots candidate peaks for selected percussion and
  vibration search bands, initially 1–5 Hz and 6.5–10 Hz respectively.
  Display duration (10 s to 5 min) and retained
  frequency-history duration (1 to 60 min, capped at 3600 estimates) are
  independently selectable. Plot lines break across missing estimates,
  timing gaps, sensor changes and band changes. History is page/session scoped.
- Each point is an overlapping 8-second frequency estimate, logged at most
  once per second when a new raw sample arrived. Gaps are not replaced by zero.
  CSV exports store estimate time, sensor, band settings, sample rate, quality
  and unavailable reasons. Timed recordings can be stopped early; partial
  data is retained on the page when the connection ends.
- Full Flutter VM suite passed 44 tests; the subsequent automatic-recording
  test and related page/CSV tests also passed. Web release build passed.
  Analysis has the same six pre-existing lint findings. Physical glove and
  Windows-native crash behavior were not re-tested in this change.
- Frequency candidates now appear in large result tiles above the band
  settings, side by side on wide layouts and stacked on narrow screens.
  Waiting and unavailable states remain explicit. Targeted layout and
  mocked BLE integration tests passed; no new hardware run was performed.

## Stable V2

- `Stable-V2` starts from `NO_DMP` at `e13ac45`. The dashboard, controls, and
  frequency analysis share a Material 3 theme that follows the system
  appearance. The main screens support larger text and expose labels for
  controls, chart summaries, and connection states.
- Removed the unused quaternion demo and retired widget-test backup. The
  simulated BLE, ADC, control, analysis, and CSV checks still pass.
- The native scanner lists sensors by the `XIAO-IMU-RAW` name prefix or a
  supported service UUID. After this change, 59 Flutter VM tests and the
  Chrome chooser test passed. Native discovery used simulated advertisements.
- Verification on the Mac: 54 Flutter VM tests, 16 Chrome tests, clean static
  analysis, web release, Android and macOS debug builds, and unsigned iOS
  device and arm64 simulator builds. Windows and Linux native runs and
  physical BLE testing remain open.
