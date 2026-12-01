# LinktoMac — Cross-Stack Protocol & Integration Audit (allcode pair)

Scope: `allcode/LinkToMac-macOS/Sources/LinkToMac/` (Swift server) vs
`allcode/LinkToMac-Android/app/src/main/java/com/linktomac/android/` (Kotlin client).
All paths relative to repo root. Audit date: 2026-11-20.
Machine-verified end-to-end by `tests/integration/test_allcode_pair_loopback.py`.

NOTE ON VOLATILITY: the pair was actively refactored *while this audit ran* (the
main agent applied fixes between reads). Findings below are re-verified against
the final working-tree state; items fixed mid-audit are marked **(fixed mid-audit)**.
Line numbers refer to the working tree at audit end; the Mac binary tested was
`swift build` output from that same state.

---

## 1. Wire framing (binary layer)

| Item | macOS (Swift) | Android (Kotlin) | Verdict |
|---|---|---|---|
| Header | `[UInt32 BE length][UInt8 type]` — `ProtocolModels.swift:110-123` (`WireFramer.packFrame`) | `[Int32 BE length][Byte type]` — `ProtocolModels.kt:14-20` (`WireProtocol.packFrame`) | MATCH |
| Frame types | `WireFrameType`: 0x01 jsonControl, 0x02 fileChunk, 0x03 videoFrame, 0x04 audioFrame — `ProtocolModels.swift:4-9` | `FRAME_JSON=0x01, FRAME_FILE_CHUNK=0x02, FRAME_VIDEO_JPEG=0x03, FRAME_AUDIO_PCM=0x04` — `ProtocolModels.kt:9-12` | MATCH |
| Receiver framing | accumulate into `receiveBuffer`, parse `while count >= 5`, per-frame dispatch — `ConnectionManager.swift:422-459` | `DataInputStream.readInt()/readByte()/readFully()` loop — `LinkConnectionService.kt:305-331` | MATCH (different strategies, both framing-correct for partial reads) |
| Length cap | 16 MiB; over-cap → `noteDisconnected` + cancel connection — `ConnectionManager.swift:426-439` | 16 MiB (`MAX_FRAME_PAYLOAD_BYTES`, `LinkConnectionService.kt:36`); out-of-bounds → `IOException` → close — `LinkConnectionService.kt:312-314` | MATCH — **audit V-03 mitigated; proven live** (`test_11_oversized_length_prefix_drops_only_that_connection`) |
| length == 0 | **Accepted** (empty payload skipped; `ConnectionManager.swift:441-447`) | **Rejected** — `length <= 0` throws → connection killed (`LinkConnectionService.kt:312`) | ASYMMETRY (LOW) — Swift senders never emit length 0, but a bridge sender using a bare 0x02 with no payload would silently kill the Android link while the Mac shrugs |
| Unknown frame type | `guard let frameType = WireFrameType(rawValue:) else { continue }` — skipped, stream stays aligned (`ConnectionManager.swift:447`) | `when (type)` has no binary `else` → unknown types skipped, stream stays aligned (`LinkConnectionService.kt:318-321`) | MATCH (forward-compatible; verified live `test_09`) |
| Int overflow on length | `Int(b[0]) << 24 \| …` on 64-bit Int — no overflow; 0xFFFFFFFF caught by cap (`ConnectionManager.swift:429-432`) | `readInt()` is signed; ≥0x80000000 reads negative → caught by `length <= 0` (`LinkConnectionService.kt:312`) | MATCH (both safe) |
| Partial header/payload reads | Handled — buffered accumulator waits for `totalFrameSize` (`ConnectionManager.swift:443-445`) | Handled — `DataInputStream.readFully` blocks until complete (`LinkConnectionService.kt:315-316`) | MATCH |
| Chunk framing (0x02) | First 36 bytes = transferId (UTF-8, space-padded), rest = raw bytes; requires `payload.count > 36` (`ConnectionManager.swift:675-679`) | Same 36-byte tid convention; requires `payload.size > 36` (`LinkConnectionService.kt:480-483`) | MATCH |
| UTF-8 boundary splits | tid is fixed 36 ASCII bytes sliced before decode; JSON decoded only from fully-buffered frames (`ConnectionManager.swift:449-450`) | Same (`LinkConnectionService.kt:319-320`) | MATCH |
| Per-frame error isolation | JSON decode failure → envelope skipped silently (`ConnectionManager.swift:530`) | Per-envelope `try/catch` keeps the connection alive (`LinkConnectionService.kt:333-342,346-477`) — **hardened mid-audit** | Android now STRICTER than Mac (Mac still silently drops whole undecodable envelopes, INT-08) |

## 2. Envelope JSON truth table

Envelope root keys: Swift `LinkEnvelope` (`ProtocolModels.swift:12-21`) = `type` (required),
`timestamp` (Int64, default now), `payload` ([String:String] — synthesized Codable requires the
key to be present even though a default exists), optional arrays `notifications`, `smsThreads`,
`contacts`, `files`, `photos`.
Kotlin `WireProtocol.packJson` (`ProtocolModels.kt:22-33`) = `type`, `timestamp`,
`payload` (all-string map), extra root blocks via `extraBlock`.
**Neither side carries a `deviceId` field anywhere** (single-peer by design — the Mac keeps one
`activeConnection`, `ConnectionManager.swift:75`). The `timestamp` field is written by both sides
but read by neither — dead field (LOW).

Producer = sender, Consumer = receiver.

| Envelope `type` | Producer (Android) | Consumer (Mac) | Producer (Mac) | Consumer (Android) | Payload field comparison |
|---|---|---|---|---|---|
| `HELLO` | `LinkConnectionService.kt:284-291` (fields `statusPayload` `:267-282` + `pairToken`) | `ConnectionManager.swift:533-548` (trust gate), apply `:491-527` | `ConnectionManager.swift:702-711` | `LinkConnectionService.kt:366-382` | Android→Mac: `deviceName,battery,charging,transport,pairToken,mediaTitle,mediaArtist,screenWidth,screenHeight` (all strings); Mac reads every one (`ConnectionManager.swift:494-526`) ✅. Mac→Android: `deviceName` + `pairToken` (only when trusted, `:707-711`); Android reads both ✅. Loopback is trusted before HELLO, so loopback HELLO always carries the token |
| `STATUS_UPDATE` | `LinkConnectionService.kt:293-303` — every 8 s (`HEARTBEAT_INTERVAL_MS`, `:38`) | `ConnectionManager.swift:533,548` (same `applyHelloPayload`) | never sent by Mac | n/a | ✅ (Mac now also runs a 30 s silence watchdog on the received stream — see §3) |
| `PAIR_ACCEPTED` | never sent | n/a | `ConnectionManager.swift:372-385` (`acceptPairingRequest`, payload `pairToken`,`macName`) | `LinkConnectionService.kt:383-400` — stores token, replies ACK ✅ |
| `PAIR_ACCEPTED_ACK` | `LinkConnectionService.kt:396-399` (`ok`="true") | `ConnectionManager.swift:550-552` (explicit no-op) ✅ | never sent by Mac | n/a | ✅ |
| `CLIPBOARD_SYNC` | `LinkConnectionService.kt:954-961` (`content`,`isUrl`) | `ConnectionManager.swift:589-593` — reads `content` only; `isUrl` ignored ✅ | `ClipboardSyncManager.swift:51-59` (`content`,`isUrl`) | `LinkConnectionService.kt:424-427` — reads `content` only ✅ | ✅ (loop protection symmetric: `lastSyncedString` Mac `ClipboardSyncManager.swift:62-69`, `lastClipboardText` Android `LinkConnectionService.kt:963-970`) |
| `URL_HANDOFF` | `MainActivity.kt:1283-1287` (`url`) | `ConnectionManager.swift:594-597` — `NSWorkspace.open` ✅ | `ClipboardSyncManager.swift:83-88` (`url`) | `LinkConnectionService.kt:428-436` — ACTION_VIEW ✅ | ✅ |
| `NOTIFICATION_POSTED` | `LinkNotificationService.kt:90-113` | `ConnectionManager.swift:554-563` | never sent by Mac | n/a | Array `notifications[]` at root. Item fields Android: `id,packageName,appName,title,body,timestamp,canReply,otpCode`. Swift `AndroidNotificationItem` (`ProtocolModels.swift:24-34`) additionally has optional `otpCode` (present, may be `""`) and optional `replySentText` (absent → nil, decode OK) ✅ |
| `NOTIFICATION_REMOVED` | `LinkNotificationService.kt:115-122` (`id`) | `ConnectionManager.swift:564-567` ✅ | `ConnectionManager.swift:727-735` (`id`) | `LinkConnectionService.kt:406-409` ✅ | ✅ — same type flows both directions; both sides want local removal — consistent |
| `NOTIFICATION_REPLY` | never sent | n/a | `ConnectionManager.swift:713-725` (`id`,`replyText`) | `LinkConnectionService.kt:401-405` → `performInlineReply` ✅ |
| `SMS_THREADS_REQ` | never sent | n/a | `ConnectionManager.swift:800-802` (empty payload) | `LinkConnectionService.kt:410-412` → re-sync ✅ |
| `SMS_THREADS_SYNC` | `SmsContactsCallBridge.kt:21-122` (root arrays `smsThreads`,`contacts`) | `ConnectionManager.swift:569-575` | never sent by Mac | n/a | `SmsThreadItem`: Android `id,contactName,address,lastMessage,timestamp,messages[]` vs Swift `ProtocolModels.swift:44-51` ✅. `SmsMessageItem`: Android `id,address,body,date,isIncoming` vs Swift `:36-42` ✅. `AndroidContactItem`: Android `id,name,phoneNumber` vs Swift `:53-57` ✅. Types: `date`/`timestamp` Long↔Int64 ✅ |
| `SMS_SEND` | never sent | n/a | `ConnectionManager.swift:735-750` (`address`,`body`) | `LinkConnectionService.kt:413-417` → `SmsContactsCallBridge.sendSms` ✅ |
| `CALL_STATE` | `LinkConnectionService.kt:870-900` (receiver; payload `state`,`number`,`contactName`) | `ConnectionManager.swift:577-587` — also reads `isMuted`, never sent → always false (benign) | never sent by Mac | n/a | ✅ (minor: `isMuted` dead on the inbound path) |
| `CALL_ACTION` | never sent | n/a | `ConnectionManager.swift:767-788` (`action` = ANSWER/DECLINE/END/DECLINE_WITH_SMS/DIAL; `smsReply`,`number` for SMS variant; `PairingCallHUDView.swift:440` sends MUTE) | `LinkConnectionService.kt:418-423` → `SmsContactsCallBridge.handleCallAction` (`SmsContactsCallBridge.kt:138-160`) | ✅ **MUTE now handled on Android (`:158` → `toggleCallMute`) — fixed mid-audit** (was silently ignored) |
| `MEDIA_ACTION` | never sent | n/a | `ConnectionManager.swift:939-959` (`action` = RING_PHONE/STOP_RING/PLAY_PAUSE/NEXT/PREV/VOL_UP/VOL_DOWN) | `LinkConnectionService.kt:482-485` → `handleMediaAction` (`:493-520`) — handles all seven + legacy `"STOP_RINGING"` alias ✅ |
| `FILE_LIST_REQ` | never sent | n/a | `ConnectionManager.swift:789-794` (`path`) | `LinkConnectionService.kt:437-440` ✅ |
| `FILE_LIST_RES` | `FilePhotosBridge.kt:20-39` (`path` payload + root `files[]`) | `ConnectionManager.swift:599-608` | never sent by Mac | n/a | Item fields Android `name,path,sizeBytes,isDirectory,lastModified` vs Swift `RemoteFileItem` (`ProtocolModels.swift:59-66`; `id` computed from `path`, not decoded) ✅ |
| `PHOTOS_LIST_REQ` | never sent | n/a | `ConnectionManager.swift:796-798` (empty payload) | `LinkConnectionService.kt:441-443` ✅ |
| `PHOTOS_LIST_RES` | `FilePhotosBridge.kt:41-100` (root `photos[]`) | `ConnectionManager.swift:610-613` | never sent by Mac | n/a | Item fields Android `id,name,path,dateTaken,sizeBytes,isVideo,thumbnailBase64` vs Swift `RemotePhotoItem` (`ProtocolModels.swift:68-76`) ✅ |
| `FILE_PULL_REQ` | never sent | n/a | `ConnectionManager.swift:804-813` (`path`,`fileName`,`revealInFinder`) | `LinkConnectionService.kt:444-454` — **now streams on a worker coroutine (fixed mid-audit; was inline on readLoop)** ✅ |
| `FILE_TRANSFER_START` | `FilePhotosBridge.kt:102-133,167-199` (`transferId`,`fileName`,`totalBytes`) | `ConnectionManager.swift:615-647` — reads same three, writes to fixed `~/Downloads/LinkToMac/` (failure now logged + marked failed) | `ConnectionManager.swift:~840-850` (adds `destFolder`) | `LinkConnectionService.kt:455-470` — reads `destFolder`, error-isolated ✅ | ⚠️ Asymmetric-but-compatible: Android→Mac START has no `destFolder` (Mac ignores); `totalBytes` string-encoded on both ✅ |
| `FILE_TRANSFER_END` | `FilePhotosBridge.kt:135-146,201-209` (`transferId`,`fileName`,`revealInFinder`) | `ConnectionManager.swift:649-667` — reads `transferId` + `revealInFinder` ✅ | `ConnectionManager.swift:~905-915` (`transferId`,`fileName`) | `LinkConnectionService.kt:471-481` — reads `transferId` only, flush+close ✅ | ✅ |
| `STREAM_CONTROL` | never sent | n/a | `ConnectionManager.swift:961-1024` (`mode` = NONE/MIRROR/WEBCAM_FRONT/WEBCAM_BACK/MIC_STREAM — `MirrorCameraView.swift:109-111`; REMOTE_TAP `x,y`; REMOTE_TOUCH `phase,x,y`; REMOTE_SCROLL `x,y,dy`; REMOTE_KEY `keyCode`, all string-encoded) | `LinkConnectionService.kt:486-488` → `ScreenCameraStreamer.handleStreamControl` (`ScreenCameraStreamer.kt:41-96`) — handles every mode incl. MIC_STREAM ✅ |

### Sent-but-never-handled / handled-but-never-sent
- None at the envelope level (MUTE mismatch fixed mid-audit).
- `CALL_STATE.isMuted`: read by Mac (`ConnectionManager.swift:587`), never sent by Android. LOW.

### Trust/pairing state machine (QR + knock)
- QR payload produced by Mac: JSON `{host, port, token, macName, mode?}` — `PairingCallHUDView.swift:44-80`
  (Local Wi-Fi: `conn.localIPAddress` + 54921; Remote Relay: Pinggy `publicHost:publicPort` + `mode:"remote"`).
  Parsed by Android `MainActivity.kt:~180-200` — reads exactly `host`,`port`,`token`,`macName`,`mode`,
  sanitizes `tcp://`/`http://` prefixes and embedded ports. ✅ Exact symmetry.
- Token: 6-digit string persisted in UserDefaults `LinkToMacPairingToken`
  (`ConnectionManager.swift:110-116`), presented by Android as HELLO `pairToken`
  (`LinkConnectionService.kt:288`), verified by Mac at `ConnectionManager.swift:538-546`; on Accept the
  Mac hands the same token via `PAIR_ACCEPTED` (`:372-385`) and Android persists it
  (`LinkConnectionService.kt:383-400`) — loop closes correctly.
- First-time (untrusted, non-loopback) HELLO → held (`heldHelloEnvelope`, `ConnectionManager.swift:400,543-545`),
  pairing card shown (`MainDashboardView.swift:70-78`), 45 s auto-decline (`:348-368`),
  `declinePairingRequest` cancels the socket (`:387-392`). ✅ Verified live (§7, `test_13`).
- 🚨 **CRITICAL (INT-01, unfixed): the relay path bypasses the entire trust gate.** Pinggy forwards the
  public endpoint to `localhost:54921` (`PinggyTunnelManager.swift:152` `-R0:localhost:54921`), so
  connections arriving over the internet relay terminate on the Mac listener *from the local ssh process*
  and match the loopback test `ConnectionManager.swift:237-241` → `isPeerTrusted = true` with **no token
  ever checked** (`:538` is skipped entirely). Anyone who learns the tunnel host:port (the QR is meant to
  be shared; the endpoint is printed in the UI) gets full trusted access — clipboard, file drops into
  `~/Downloads/LinkToMac`, SMS sending, remote control. The `pairToken` gate is only effective on direct
  LAN connections. Harness documents it (`test_01` assertion message).
- adb-reverse USB path (`ADBBridge.swift:60`, Android probe `LinkConnectionService.kt:664-697`) also lands
  on loopback → auto-trusted by the same rule. That direction is intentional (cable = physical presence).

## 3. Heartbeat / liveness symmetry
- Android → Mac: `STATUS_UPDATE` every 8 s (`LinkConnectionService.kt:38,293-303`), same fields as HELLO
  minus `pairToken`; re-sent immediately on network changes (`kickImmediateReconnect`, `:641-654`).
- Mac → Android: **no heartbeat at all.**
- Mac deadline enforcement: **now YES** — a 30 s silence watchdog (`heartbeatDeadlineSeconds`,
  `ConnectionManager.swift:89`, started `:251`, `checkHeartbeatDeadline` `:334-343`) declares half-open
  connections dead and cancels them. **(fixed mid-audit)** — regression-checked implicitly by `test_14`
  (a dropped peer must not block the next connect).
- Android dead-Mac detection: `readLoop` (`LinkConnectionService.kt:305-331`) still blocks on `readInt()`
  with **no `setSoTimeout`** (INT-05). Mitigations now present: heartbeat writes into a dead socket fail →
  `closeSocket` (`:253-265`), TCP keepAlive set (`:178`), and the ConnectivityManager callback re-probes on
  any network change (`:606-654`). Still no timer-based detection while idle. MED → LOW-MED.

## 4. File-chunk interleaving & transfer tracking
- Mac receive: per-transfer state lives in `incomingFileHandles[tid]`
  (`ConnectionManager.swift:76`, populated `:627`, consumed `:681-692`); video frames go to
  `pendingEncodedFrame` coalescing (`:477-489`), audio straight to the engine (`:1028-1051`). All dispatch
  happens from the single `processReceiveBuffer` loop on the main actor, so file chunks, JPEG frames and
  PCM frames interleave arbitrarily without cross-contamination. ✅ Verified live (`test_06`).
- Android receive: same design — `incomingFiles[tid]` (`LinkConnectionService.kt:66,455-470,480-491`),
  single-threaded `readLoop`, chunk-write failures now isolated per transfer (`:484-490`). ✅
- transferIds are independent UUIDs per direction; interleaving is safe on both stacks.
- A duplicate `FILE_TRANSFER_START` for the same tid still leaks the previous `FileOutputStream` on
  Android (`LinkConnectionService.kt:465` overwrites the map entry without closing). LOW (INT-10).
- Mac still never verifies received bytes against `expectedBytes` (`ConnectionManager.swift:627,684-692`);
  a truncated upload is finalized as a short file. LOW (INT-11).
- 🚨 Path traversal on both ends: Mac writes `~/Downloads/LinkToMac/<fileName>` via
  `appendingPathComponent(fileName)` (`ConnectionManager.swift:621-625`) and Android writes
  `File(dir, fileName)` (`LinkConnectionService.kt:442-447`) — a `fileName` like `../../x` escapes the
  sandbox folder on both platforms. MED (INT-07).
- Disconnect cleanup: Mac `noteDisconnected` closes mid-flight handles and marks rows failed
  (`ConnectionManager.swift:281-311`); Android `closeSocketInternal` closes + clears `incomingFiles`
  (`LinkConnectionService.kt:699-711`). ✅ (both added mid-audit)

## 5. Concurrency / write-path mutex audit

### Android (`LinkConnectionService.kt`)
- **Single serialized write path** ✅: every sender funnels through `sendRawFrame`
  (`LinkConnectionService.kt:253-265`), which writes+flushes the whole frame under
  `synchronized(this@LinkConnectionService)` on `Dispatchers.IO`; whole-frame writes mean two coroutines
  can never interleave halves of a frame. `socket`/`outputStream` are `@Volatile` (`:61-62`).
- `connectionGeneration` (`:79,172,305-331`) ensures a dying readLoop tears down only its own session —
  the stale-writer race (old INT-14) is **fixed mid-audit**.
- Residual: `closeSocketInternal` (`:699-711`) still closes/nulls the streams without the write lock; a
  writer holding a stale reference writes to a closed socket → `IOException` → caught (`:260-263`) →
  benign close. LOW.
- `statusMessage`/`isConnectedState` remain plain companion vars written from IO threads (`:42-43`) —
  visibility lag only. LOW.

### macOS (`ConnectionManager.swift`)
- Control envelopes: `sendEnvelope` is `@MainActor` (`:696-700`) — serialized against all UI sends.
- Bulk file upload: `sendFileToAndroid` runs a detached task calling `connection.send` directly
  (`:852-930`), interleaved with main-actor sends. NWConnection.send is internally serialized
  per-connection and each call carries a complete frame; ordering between concurrent sends from two
  threads is nondeterministic but harmless for self-delimited frames. `FILE_TRANSFER_END` is sent from a
  `MainActor.run` hop that strictly follows the last chunk send → happens-before holds. ✅ Send failures
  now flip a lock-guarded `SendState` so vanished phones aren't reported "Completed" (`:876-899`).
- 🚨 **Receive-path cross-connection race (HIGH, INT-02, unfixed):** `readNextChunk`'s completion appends
  to the shared `receiveBuffer` **without checking the data came from the current connection**
  (`ConnectionManager.swift:402-420`, append at `:406-409`; identity is checked only for the disconnect
  path `:411-415`). `acceptConnection` cancels the old peer and clears the buffer (`:230-232`), but a
  cancelled connection can still deliver one final buffered read *after* the new session starts — those
  bytes are spliced into the new session's stream (worst case: framing desync on the healthy session).
  Empirically observed benign variant during harness development: a superseded connection's late `.ready`
  fires `sendHello()` (`:263`) against the *current* `activeConnection`, producing a duplicate HELLO on
  the new session. Fix: `guard self.activeConnection === connection else { return }` before appending and
  before `sendHello`, or per-connection buffers.
- JSON decode failures are swallowed silently (`ConnectionManager.swift:530`) — a malformed or
  field-incompatible envelope vanishes with no log (Android now logs and isolates). LOW/MED (INT-08).
- Swift `Codable` strictness: `LinkEnvelope.payload` is `[String:String]` — any non-string payload value
  fails the whole decode and the envelope is dropped silently (`:530`; `ProtocolModels.swift:15`).
  All current senders emit all-string payloads; one `put("count", 5)` away from silent breakage. MED.
  A JSON envelope without a `payload` key also fails Swift synthesis (default values don't participate in
  `init(from:)`) — Kotlin always includes `payload`, so OK today. LOW.

### Blocking-read hazards on Android
- `FILE_PULL_REQ` now streams on a worker coroutine (`LinkConnectionService.kt:444-454`) — **readLoop
  blocking fixed mid-audit**. Remaining inline-on-readLoop work: `FILE_LIST_REQ` directory listing
  (`:437-440` → `FilePhotosBridge.kt:20-39`) and `PHOTOS_LIST_REQ` thumbnail generation
  (`:441-443` → up to 40 thumbnails, `FilePhotosBridge.kt:41-100`) — a slow SD-card listing still delays
  Mac→Android frames for that duration. LOW-MED.
- Mac's `handleVideoFramePayload` decodes off-thread with coalescing — good. `playPCMFrame` runs on the
  main actor (`ConnectionManager.swift:1028-1051`) including engine start + per-sample conversion loop —
  jitter risk at streaming rates. LOW (INT-15).

## 6. Regression cross-checks vs `docs/audit_report.md`
| Claim | Status in current allcode code |
|---|---|
| V-03 framing desync (raw length word) | **MITIGATED** — both sides enforce a 16 MiB cap and abort the desynced connection (`ConnectionManager.swift:426-439`, `LinkConnectionService.kt:36,312-314`). Proven live by harness test_11 |
| V-02 no WakeLock/WifiLock | **FIXED** — `LinkConnectionService.kt:842-861` holds `PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_HIGH_PERF` for the service lifetime |
| V-06 concurrent `resolveService` | **STILL PRESENT** — `LinkConnectionService.kt:534-562` resolves inside `onServiceFound` with no serialization; dual-band routers can hit `FAILURE_ALREADY_ACTIVE` (now logged, `:537-539`). LOW on this stack (discovery is best-effort; saved-token auto-connect + ReconnectPlanner cover recovery) |
| V-08 stale USB reconnect target | **FIXED** — reconnect now re-plans via `ReconnectPlanner.selectTarget` (`LinkConnectionService.kt:728-770`, `ReconnectPlanner.kt:13-88`) with `lastWifiHost` fallback |
| V-04 wake DHCP race | **FIXED** — `NWPathMonitor` debounced re-detection (`ConnectionManager.swift:203-227`) + wake observer |

## 7. Harness coverage map (`tests/integration/test_allcode_pair_loopback.py`)
| Test | Proves |
|---|---|
| `test_01_server_opens_port_and_sends_trusted_hello` | Server boots; loopback HELLO carries `pairToken` (documents INT-01 trust bypass) |
| `test_02_android_hello_triggers_file_photo_sms_requests` | Mac parses phone HELLO and fires FILE_LIST_REQ/PHOTOS_LIST_REQ/SMS_THREADS_REQ |
| `test_03_status_update_heartbeat_accepted` | Heartbeat parse path + stream stays framed |
| `test_04_clipboard_sync_phone_to_mac_pasteboard` | CLIPBOARD_SYNC → NSPasteboard (pbpaste), original clipboard restored |
| `test_05_file_transfer_phone_to_mac_downloads` | Chunked 0x02 upload → `~/Downloads/LinkToMac/`, byte-exact |
| `test_06_file_chunks_interleave_with_video_and_audio_frames` | Chunk/0x03/0x04 interleaving safety |
| `test_07_notification_sms_call_envelopes_parse` | NOTIFICATION_POSTED/REMOVED, SMS_THREADS_SYNC, CALL_STATE, MEDIA_ACTION parse without desync |
| `test_08_remote_tap_stream_control_direction` | Skipped: REMOTE_TAP originates from Mac GUI — needs human interaction (Android consumption covered by Kotlin unit tests) |
| `test_09_unknown_frame_type_is_skipped` | Forward-compat framing |
| `test_10_zero_length_frame_mac_tolerates` | length==0 asymmetry documented |
| `test_11_oversized_length_prefix_drops_only_that_connection` | V-03 regression: garbage header kills only that connection; listener keeps accepting |
| `test_12_undersized_declared_length_then_reconnect` | Under-cap bogus length doesn't wedge the listener |
| `test_13_untrusted_lan_knock_is_held_not_accepted` | Pairing knock over LAN IP is held — no PAIR_ACCEPTED, no silent HELLO application, socket not dropped. Inconclusive-skip if a human interacts with the pairing card during the window |
| `test_14_reconnect_after_server_side_drop` | New connections work after server-initiated close (30 s watchdog + single-peer takeover) |

Harness runtime notes: the debug binary is wrapped in a disposable `.app` bundle because
`UNUserNotificationCenter.current()` raises `NSInternalInconsistencyException` in a bare executable
(`ConnectionManager.swift` `requestMacNotificationPermission`) — reported as BUG-9. If a LinkToMac
instance already owns port 54921, the harness attaches to it and never kills it; otherwise it launches
its own subprocess and terminates exactly that subprocess.

## 8. Findings index (ranked, current state)
| ID | Sev | Summary | Where |
|---|---|---|---|
| INT-01 | CRITICAL | Pinggy relay connections terminate on loopback → auto-trusted; token gate bypassed for internet peers | `PinggyTunnelManager.swift:152`, `ConnectionManager.swift:237-241,538` |
| INT-02 | HIGH | `readNextChunk` appends data from any connection into the shared buffer (cross-connection stream splice / duplicate HELLO after reconnect) | `ConnectionManager.swift:402-420` (append `:406-409`), late-`.ready` `sendHello` `:263` |
| INT-07 | MED | fileName path traversal on both file-transfer receivers | `ConnectionManager.swift:621-625`, `LinkConnectionService.kt:442-447` |
| INT-08 | MED | Mac silently drops any envelope whose payload contains a non-string value or lacks `payload` (strict Swift decode, no log) — Android is now tolerant+logged | `ConnectionManager.swift:530`, `ProtocolModels.swift:15` |
| INT-05 | LOW-MED | Android readLoop has no SO_TIMEOUT/deadline (write-failure teardown + network watcher mitigate) | `LinkConnectionService.kt:305-331,179` |
| INT-11 | LOW | Mac never validates received byte count vs `totalBytes` (silent truncated files) | `ConnectionManager.swift:627,684-692` |
| INT-12 | LOW | Mac decode failures logged nowhere; `timestamp` field dead on both sides; `CALL_STATE.isMuted` never sent | `ConnectionManager.swift:530`, `ProtocolModels.kt:25`, `:587` |
| INT-13 | LOW | Concurrent NSD resolve (audit V-06) still unserialized | `LinkConnectionService.kt:534-562` |
| INT-14 | LOW | Android writer/close race → benign IOException → spurious reconnect (greatly reduced by connectionGeneration) | `LinkConnectionService.kt:253-265,699-711` |
| INT-15 | LOW | PCM playback on main actor (engine start + sample loop) | `ConnectionManager.swift:1028-1051` |
| INT-16 | LOW | Unbundled debug binary crashes at launch (UNUserNotificationCenter needs bundle id) — blocks all CLI/dev runs of the app | `ConnectionManager.swift` `requestMacNotificationPermission` (called `:127`) |
| INT-09 | LOW | length==0 frame: Mac tolerates, Android kills connection (asymmetric) | `ConnectionManager.swift:441-447`, `LinkConnectionService.kt:312` |
| INT-10 | LOW | Duplicate `FILE_TRANSFER_START` tid leaks previous FileOutputStream on Android | `LinkConnectionService.kt:465` |

Fixed mid-audit by the main agent (no longer findings): CALL_ACTION `MUTE` unhandled on Android;
FILE_PULL_REQ blocking the readLoop; no Mac-side heartbeat deadline (30 s watchdog added);
stale-writer race (connectionGeneration); stale readLoop teardown; disconnect leaving half-received
file handles open on both stacks; dead TLS branch removed from Android.
