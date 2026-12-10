# Paired sensor batches, protocol v3

All integers are little endian. Every custom sensor notification uses v3 and
the same UUIDs. Slot 0 is the transmitting glove. Slot 1 is the relayed glove.
Presence masks 1, 2 and 3 are valid for decoding. Every frame physically includes
both slots. Absent slot metadata and sample bytes MUST be zero.

Firmware 2.0.0 Host builds receive mask 1 from the Slave and forward its sensor
batches as mask 2 while continuing to send local sensor batches as mask 1. The
Host sends status with mask 3 when it has a Slave snapshot and mask 1 until a
snapshot arrives or after the Slave disconnects. Each BLE link fragments for its
own ATT MTU. Glove clocks, sample rates and sequences are independent.

## Sensor frames (raw=1, quaternion=2, AUX=3)

Common 28-byte header:

| Offset | Bytes | Field |
|---|---:|---|
| 0 | 1 | version=3 |
| 1 | 1 | kind: 1 raw, 2 quaternion, 3 AUX |
| 2 | 1 | present slots: bit0 local, bit1 relayed peer; other bits zero |
| 3 | 1 | sample row count, 1..8 |
| 4 | 12 | slot 0 metadata |
| 16 | 12 | slot 1 metadata (zero while absent) |

Each slot metadata is: base sequence u32 at +0, base device timestamp_ms u32 at
+4, measured acquisition rate_hz u16 at +8, format metadata u8 at +10, reserved
zero u8 at +11. Raw format metadata packs accel range in bits0..1 and gyro range
in bits2..3 (upper bits zero). AUX metadata is active channel count 1..8.
Quaternion metadata is zero. Metadata is constant within a batch.

Rows start at offset28; each row is slot0 then slot1. Every slot starts with
sequence_delta u8 (+0), timestamp_delta_ms u16 (+1), sample flags u8 (+3).
Reconstruct sequences/timestamps modulo 2^32 using that slot's bases. First-row
deltas are zero. Later sequence deltas strictly increase; time deltas are
nondecreasing. Encoding must split before a delta exceeds its field width or
metadata changes; it must never silently fabricate evenly spaced times.

| Kind | Slot bytes | Slot payload after 4-byte delta/flags prefix |
|---|---:|---|
| raw 1 | 24 | accel XYZ, gyro XYZ, mag XYZ, temperature: ten i16 |
| quaternion 2 | 22 | q0/q1/q2/q3 Q30: four i32; accuracy u16 |
| AUX 3 | 20 | eight i16 ADC counts; unused channels zero |

Raw and quaternion flags retain their existing full v1 bit definitions. AUX
flag bit0 means valid; all other bits zero. Slot 1 has the same fixed width as
slot0 even when absent. Exact frame length is 28 + rows * 2 * slot_bytes.
Malformed frames are rejected atomically before emitting any sample.

## Status frame (kind=4)

Status is a current snapshot. The header is `[3,4,presence_mask,1]`, followed by
two fixed 52-byte status slots. Older v3 firmware ends here at 108 bytes.
Firmware 1.5.0 appends two little-endian u16 ADC notification rates, one per
slot, for a total of 112 bytes. Each absent slot and its appended rate are zero.
The original slot fields retain their offsets.

| Offset | Type | Field |
|---|---|---|
| 0 | u32 | uptime_ms |
| 4 | u16 | requested IMU acquisition rate_hz |
| 6 | u16 | actual sensor rate_hz (raw when enabled, otherwise DMP) |
| 8 | u16 | IMU notification packet rate_hz (not sample rate) |
| 10 | u16 | battery_mV |
| 12 | u16 | ATT MTU |
| 14 | u8 | board ID: C3=1, S3=2 |
| 15 | u8 | IMU state |
| 16 | u8 | battery_percent |
| 17 | u8 | existing device flags (connected/advertising/pairing/etc.) |
| 18 | 3*u8 | firmware major/minor/patch |
| 21 | u8 | PHY (0 unknown) |
| 22 | u16 | feature flags. Bit 0 marks batching, bit 1 marks fixed peer slots, bit 2 marks a supported ADC notification rate |
| 24 | u32 | free_heap_bytes |
| 28 | u32 | permanently dropped notifications |
| 32 | u32 | FIFO recoveries/overflows counter (existing meaning) |
| 36 | u32 | I2C errors |
| 40 | u32 | discarded sensor samples due to buffer/retry expiry |
| 44 | u32 | raw samples acquired |
| 48 | i32 | last_error |

| Absolute offset | Type | Field |
|---|---|---|
| 108 | u16 | Slot 0 ADC notification packets per second |
| 110 | u16 | Slot 1 ADC notification packets per second |
| 112 | i8 | Slot 0 RSSI in dBm |
| 113 | i8 | Slot 1 RSSI in dBm |

For a 108-byte frame, each present slot has flags `0x0003`. In 112- and
114-byte frames, a present slot with flags `0x0007` reports an ADC notification
rate, including a genuine zero. A present slot with flags `0x0003` has an
unavailable rate and its appended value is zero. At least one present slot
reports the rate in frames with the ADC extension. The notification rate
counts successful AUX notification submissions, including fragments. A
notification can carry multiple ADC samples.

Firmware 2.1.0 adds the 114-byte format. Each present slot reports a signed
RSSI from −127 to +20 dBm or `0x7F` when unavailable. An absent slot has a zero
RSSI byte. Slot 0 in a Host snapshot measures the app-to-Host link at the Host.
Slot 1 measures the Host-to-Slave link at the Slave.
[Bluetooth Core Specification, HCI §7.5.4](https://www.bluetooth.com/wp-content/uploads/Files/Specification/HTML/Core-61/out/en/host-controller-interface/host-controller-interface-functional-specification.html)

A central opts into the RSSI extension by writing the one-byte command
`0A` to Control. Acknowledgement enables the extension for status reads and
notifications on that connection. A reconnect starts in the 112-byte format.
A 2.1.0 Host requests the extension from its Slave as well. Host-to-Slave
diagnostics carry 114 bytes after acknowledgement when ATT MTU is at least
117. The 112-byte write is used when it is the supported format or is the
largest format that fits. Legacy peer status still supplies the existing
fields.

Standard Bluetooth Battery Level (0x2A19) remains its specified one-byte value;
battery measurements are also present in the paired v3 status snapshot.
Existing control commands remain unchanged. Firmware 1.4.1 additionally accepts
`08 rate_lo rate_hi` for an independent AUX ADC rate of 1–200 Hz when AUX is
enabled. The app enables this control for firmware 1.4.1 or later. Measured ADC
rate is reported in AUX metadata. Legacy firmware is still decoded by the app.

Firmware 2.0.1 accepts the one-byte command `09` to request motion-sensor
recovery on the connected glove. In relay mode the app sends it to the Host.
The one-byte command `06` resets the DMP FIFO on DMP builds. A successful
write acknowledges the request. A resumed hardware sample confirms recovery.

## MTU and fragmentation

Preferred ATT MTU is 247. Characteristic value capacity is min(MTU-3,512).
Batches use the largest whole row count fitting that capacity, capped at8,
and flush after at most80ms so low acquisition rates remain responsive.
Raw frames carry 2 rows at MTU128 (124 bytes) or4 rows at MTU247 (220 bytes).
Quaternion carries 2/4 rows; AUX carries2/5 rows respectively.

If even a single-row frame does not fit (e.g. ATT MTU23), transmit ordered
application fragments, retaining the same complete frame layout:

| Offset | Type | Field |
|---|---|---|
| 0 | u8 | marker0xF3 |
| 1 | u8 | original frame kind |
| 2 | u16 | frame ID, wrapping |
| 4 | u8 | fragment index, starting0 |
| 5 | u8 | fragment count |
| 6 | u16 | total unfragmented frame length, <=512 |
| 8 | bytes | frame bytes |

Nonfinal fragments have equal payload lengths; final payload is positive and
no larger. Reassembly is bounded to one frame per stream, expires after1s, and
resets at disconnect/unsubscribe/new frame0. Reject missing/out-of-order parts,
changed metadata, oversized frames and length mismatches. A partially received
frame never emits samples. Small-MTU links cannot provide the same throughput
as negotiated larger-MTU links; bounded overflow counters make losses visible.
GATT reads return one complete v3 frame (long reads are handled by ATT).

## Sampling and backpressure

Capture accepted acquisition records in bounded queues, rather than sampling
only latest caches from the notification task. Keep latest caches for reads.
Queue depth64 per stream, oldest unread sample discarded on overflow with an
explicit sample-drop counter. Send bounded work fairly across enabled streams.
Retain a prepared frame/fragment on transient enqueue failure; advance only
when NimBLE accepts it. Expire a pending batch after500ms with counters. Clear
queues/pending fragments at connection and subscription boundaries so old data
is not replayed into another session. Never hold sensor locks while sending.

App ingestion expands every batch entry into history, analysis and CSV using
the original device timestamp and sequence. Preserve true callback arrival
separately from a derived chart time; do not collapse a batch onto one chart X
coordinate. Glove IDs keep histories, analysis, and exports separate. Absent
slots contribute no samples.
