# Porting spec: other apps (OpenCode, DeepSeek Harness, Antigravity) and capsule placement

Source: Windows overlay working tree `src/TokenOverlay/*.cs` (v0.10.13 + uncommitted edits, read 2026-12-05).
Target: `macos/Sources/**` (CodexTokenCore + CodexTokenOverlayMac, swift-tools 5.10, macOS 14, tests use `import Testing`).
All `file:line` refs are to `src/TokenOverlay/` unless a path is given.

Note on the checkout: `OverlayContext.cs:484` calls `PollPaseo` (PaseoSessions.cs) and `OverlaySettings.cs:147` has
`DockPillsEnabled` (DockPills.cs), but neither PaseoSessions.cs nor DockPills.cs exists in this tree (git ls-files too).
Paseo and the dock pills are therefore NOT specified here (see "Could not determine").

---------------------------------------------------------------------------------------------------------------------

## 0. Shared model: one turn reader for all three apps

All three app readers convert their records into `OpenCodeRow` and hand them to `OpenCodeTurns.Read`
(OpenCodeSessions.cs:14-115). Port this once in CodexTokenCore.

`OpenCodeRow(Seq, Type, At, Created?, FirstToken?, Completed?, Input, Output, Reasoning, CacheRead, CacheWrite,
Provider?, Model?, Outcome?, Streamed?)`; Type ∈ `user | synthetic | assistant | idle`. Times are Unix ms.

Algorithm `OpenCodeTurns.Read(rows)` (:30-71):
- Walk rows in order. `user`/`synthetic`: open a turn at `At` if none open (messages mid-turn do not start another).
  `assistant`: if no turn open, open one at `Created ?? At` (a compaction running by itself); add the request; if
  `Completed != nil && Input+CacheRead+CacheWrite > 0` remember it as `last`. `idle`: close the open turn,
  `End = At`, `Outcome = row.Outcome`.
- Blank turn (:57): `Outcome == "interrupted"` and every request has all five token counts 0 → dropped (unless every
  turn is blank).
- `running = open turn exists`. `finished` = kept turns with `End != nil && Requests.Count > 0`.
- Shown turn: running → last finished turn described with `Running = true` (capsule shows "직전"), or if none, the open
  turn with `shownRunning` (no seconds; capsule shows waiting). Not running → last kept turn (or last finished if the
  last kept has no requests).
- Recent = finished, newest first, max `TurnHistory.Size = 5` (TurnStatistics.cs:496).
- Context = `last.Input + last.CacheRead + last.CacheWrite` (0 if none); Provider/Model from `last`.

`Describe` (:73-114), per turn, using only requests with `Completed != nil`:
- `Seconds = (End - Start)/1000` (nil if running-shown, no end, or End ≤ Start).
- State: no requests "집계 대기"; requests but no seconds "기록 불완전" (Problem "유효한 소요 시간 없음"); shownRunning
  "진행 중"; else by outcome `interrupted`→"중단", `failed`→"오류", other→"완료".
- Total(Input) = Σ(Input+CacheRead+CacheWrite); Output = Σ(Output+Reasoning); Cached = ΣCacheRead.
- Model = last distinct model of the requests, "+" appended if more than one distinct model.
- `Restored` (↻) = any request with `CacheWrite ≥ ClaudeTurnReader.RestoreFloor` and `CacheWrite*2 > Input+CacheRead+CacheWrite`.
- `End(r) = Streamed ?? Completed`. ModelSeconds = Σ max(0, End−Created)/1000, only if every request has Created
  (else nil, ModelNote "요청 시작 시각 없음"). ModelRequests = count.
- generating = requests with FirstToken or Output+Reasoning>0; PureSeconds = Σ max(0, End−FirstToken)/1000 only if all
  have FirstToken (else PureNote "첫 응답 시각 없음").
- Rates (TurnStatistics.cs:22-36): TPS = Output/Seconds; 모델 = Output/ModelSeconds; 생성 = Output/PureSeconds.

Capsule content for these three apps (TurnStatistics.cs:550-650, `TurnPresentation.Create`):
- Row 1: app icon · [running dot] · `"직전"` (running) or `"소모"` + token count (FormatTokenCount: 만/억 rules) ·
  duration (`FormatDuration`, e.g. "1분 2초") · `"<rate> TPS"` (value bold, "TPS" after it).
- Row 2: `"모델 250.00 TPS"` (or `"모델 —"`). Row 3: `"생성 500.00 TPS"` (or `"생성 —"`).
- Waiting text when no turn: `"현재 채팅 · 집계 대기"`; first turn still running: `"작업 중 · 완료 후 표시"`.
- Context ring above the capsule's right end with `RingNote` = `"<model short>\n<limit>"` left of it, e.g.
  `"Deepseek V4.1 Flash\n850K"`, `"Flash Worker\n512K"`, `"…\n1M"` (ContextUsage.cs:28-32: K below 1M, `0.#M` above).
  Ring fill = `ContextFill = context / point`. Antigravity just compacted: last line `"압축됨"` drawn green
  (`RingNoteDone`, color #2E9E63 = CacheBarColor(Fresh), TokenStripForm.Drawing.cs:873).
- Click capsule → panel with detail rows ("채팅", "상태", "전체 소모 토큰", "입력 토큰", "입력 중 캐시", "출력 토큰",
  "소요 시간", "모델 (도구 제외)", "생성 (대기 제외)" …) and the recent-turn table ("1턴 전" …). (Rendering is the
  capsule-drawing group's spec; listed here only so the data the readers must supply is clear.)
- Error/status strings from each reader (shown as the status line / tray "채팅:" suffix) are listed per app below.

---------------------------------------------------------------------------------------------------------------------

## 1. OpenCode desktop capsule (OpenCodeSessions.cs)

What the user sees: on the OpenCode window the same capsule as Claude's: 직전/소모 tokens, seconds, TPS, 모델, 생성,
ring against where OpenCode's automatic compaction starts.

Chat in front: window title minus suffix `" · OpenCode"` (U+00B7) = session title (:191, :220-222). Title exactly
the suffix or missing → error `"현재 화면 채팅 확인 대기"` (:230).

Data: `~/.local/share/opencode/opencode.db` (SQLite WAL) — same path on Mac (exists on this Mac since 2026-12-05 02:40,
schema checked: `session_v2`, `session_message`, `kv` present; catalog row `models-dev:v2:catalog` not yet written).
Opened read-only, busy timeout 200 ms (:389-398). Only numbers/ids via `json_extract`; never message text.

SQL (verbatim):
1. Session id: `select id from session_v2 where title = ?1 and parent_id is null and time_archived is null` (:246).
   0 rows → `"현재 화면 제목과 일치하는 OpenCode 세션 없음"`; >1 → `"같은 제목의 OpenCode 세션이 여럿임"`.
   No file → `"OpenCode 기록 파일 없음"`; open fails → `"OpenCode 기록 읽기 대기"`.
2. Change probe: `select count(*), coalesce(max(time_updated), 0) from session_message where session_id = ?1` (:313).
   Unchanged probe + same compaction setting → reuse snapshot. Count dropped (revert) or other session → reread all.
3. Incremental rows (:323-329):
   `select seq, type, time_created, time_updated, json_extract(data,'$.time.created'), json_extract(data,'$.time.firstToken'),
   json_extract(data,'$.time.completed'), json_extract(data,'$.tokens.input'), json_extract(data,'$.tokens.output'),
   json_extract(data,'$.tokens.reasoning'), json_extract(data,'$.tokens.cache.read'), json_extract(data,'$.tokens.cache.write'),
   json_extract(data,'$.model.providerID'), json_extract(data,'$.model.id'), json_extract(data,'$.outcome'),
   json_extract(data,'$.time.streamed') from session_message where session_id = ?1 and type in ('user','synthetic','assistant','idle')
   and time_updated >= ?2` — rows kept in a dict by `seq`, `?2` = newest time_updated seen.
   Row → `OpenCodeRow(seq, type, At=time_created, …)`.
4. Context window: `select json_extract(json_extract(value,'$.body'), ?1) from kv where key = ?2` with
   `?1 = $."<provider>".models."<model>".limit.context`, `?2 = 'models-dev:v2:catalog'` (:360-372); body may be an object
   or JSON text; provider/model containing `"` → 0; cached 1 h per provider/model.
5. `SpentTokens(id)` (:286-306): sum of all five token fields over assistant rows (used by Paseo; port only if Paseo is ported).
6. `ReadById(id, title)` (:263): for Paseo (skip unless Paseo).

Example data row: `{"time":{"created":1000,"firstToken":2000,"streamed":3000,"completed":3500},"model":{"id":"deepseek-v4.1-flash",
"providerID":"opencode-go"},"tokens":{"input":100,"output":300,"reasoning":100,"cache":{"read":900,"write":0}}}`; idle row
`{"time":{"created":10000},"outcome":"succeeded"}`.

Compaction point (OpenCodeCompaction :122-187): global config `~/.config/opencode/opencode.json`, else `opencode.jsonc`
(comments and trailing commas allowed); reread only when mtime changes. `compaction.auto == false` → whole window.
`compaction.buffer`: string `"N%"` with 1≤N≤99 → keep N% free; positive integer tokens < window → keep that many; else
keep max(round(15%), 16 000). `Point = limit − free` (if free < limit). Project config not read.
Snapshot (:348-354): ContextUsed = context, ContextWindow = limit, ContextFill = context/point, RingNote = Note(model, point).

Version bases (used only to tell apps apart in change detection): route 1<<42, session −(1<<41) (:193-194).

---------------------------------------------------------------------------------------------------------------------

## 2. DeepSeek Harness desktop capsule (DeepSeekSessions.cs)

Chat in front: window title minus `" — DeepSeek Harness"` (U+2014 em dash) (:239, :267-269). Error strings:
`"현재 화면 채팅 확인 대기"`, `"현재 화면 제목과 일치하는 DSH 세션 없음"`, `"같은 제목의 DSH 세션이 여럿임"`,
`"DSH 세션 기록 파일 없음"`, `"DSH 기록 읽기 대기"`.

Data under `~/.dsh` (Windows `%USERPROFILE%\.dsh`; Mac `~/.dsh` — does not exist yet on this Mac):
- Title → id: every `storages/session_projcache/sessions/<id>.json`, field `record.rows.title.val` (:335-370); each file
  reparsed only when its mtime changes. Example `{"version":7,"record":{"rows":{"title":{"ver":1,"seq":3,"val":"긴 문서 요약"}}}}`.
- Log: `sessions/<workspace>/<id>/session.v4.jsonl.zstd` (first workspace folder that has it) (:373-387).
  Format: zstd frames appended, each ending on `\n`, one JSON event per line.
- Incremental read (:293-315): open shared-read; if other log or file shrank → reset. Read new bytes from `_consumed`,
  `FrameEnds` walks only whole frames (RFC 8878 headers: magic 0xFD2FB528; skippable 0x184D2A5x; block types; checksum)
  (:123-160), decompress up to the last whole frame, parse lines, advance `_consumed` by whole frames only.
- Profile `~/.dsh/profiles/desktop/cordis.patch.yml` for compaction (mtime-cached).

Event → row (`DeepSeekEvents.Row` :19-77; cheap filter: first 48 chars contain `"turn/`, `"step/start"`,
`"assistant/message"`, or `"request/context"`):
- `turn/start` → row `user` at `time`, clears step start.
- `step/start` → remember `stepStart = time`.
- `request/context` → `window = data.contextWindow` (if > 0).
- `turn/end` → `idle`; `data.reason.kind`: `aborted`→`interrupted`; contains fail/error (case-insens.)→`failed`; else `succeeded`.
- `assistant/message` → `assistant`: usage `inputTokens`, `outputTokens`, `cacheReadTokens`, `cacheWriteTokens`;
  provider/model from `data.message.source.{provider,model}`; `first = FirstPiece(data)`; Created = stepStart if
  ≤ time else first ?? time; FirstToken = first if ≤ time; Completed = Streamed = time; reasoning 0.
- `FirstPiece` (:86-107): min over `data.stream[]` of: `reasoning-chunks|text-chunks|tool-call-chunks` → `time0`;
  `chunk` whose `chunk.type` is `text-delta|reasoning-delta` with non-empty `text`, or `tool-call-delta` with non-empty
  `argumentsDelta` or a `name` → its `time`. Block start/end, usage, finish are not tokens.
- Model shown: `deepseek-flash` → `deepseek-v4.1-flash` for the ring note (:319).

Compaction point (DeepSeekCompaction :167-235): settings from the `- id: compaction-basic` entry's `thresholdRatio`
(0<r<1), `headroomTokens` (underscores allowed), `auto`; line comments `#` stripped. Default (auto, 0.8, 65 536).
`OutputCap = 384 000` for provider `opencode-go` + model `deepseek-v4.1-flash`, else 256 000.
`Point = window ≤ 0 or !auto ? window : room>0 ? min(floor(W×ratio), room) : floor(W×ratio)` with `room = W − O − headroom`.
Snapshot ContextWindow = `window` from `request/context`; ContextFill = context/point; RingNote = Note(model, point).
Version bases: route 1<<43, session −(1<<40).

---------------------------------------------------------------------------------------------------------------------

## 3. DeepSeek worker rows on the Claude capsule (DeepSeekRate.cs)

What the user sees: under the Claude capsule's two rate lines, a divider, then the worker's rows (only for a task the
Claude session on screen started, ended ≤ 10 min ago):
- `"DeepSeek V4.1 Flash 141.07 TPS"` (`Line`, :16; name at left, "TPS" aligned with Claude's), then right column
  `"모델 150.00 TPS"`, `"생성 300.00 TPS"`, `"캐시히트 96.7%"`; left column the provider routes, most used first, one per row
  (`AutoCapsule.WorkerRows` AutoCapsule.cs:146-152: rows = max(providers, right lines)).
- Settings "딥식 캐시히트 줄 표시" and "딥식 제공처 표시" switch the cache line and providers (TurnPresentation.ChooseLines).
- Not shown on a waiting capsule.

Data: worker sessions root `%USERPROFILE%\Documents\Claude\dsh-worker\home\sessions` (:53-57), files
`session.v4.jsonl.zstd` up to 2 levels deep. Mac: `~/Documents/Claude/dsh-worker` does not exist on this Mac — the
worker's Mac home is unknown (see unknowns). Scan at most every 2 s, only files written in the last 10 min, reread only
when length/mtime change (:150-177). Decompression stops at a partial frame (:188-200).

`LastTurn` (:205-273): per turn sum `outputTokens`, `cacheReadTokens` (read), `inputTokens` (miss); per message
`from = FirstPiece ?? stepStart`; if time ≥ from: modelMs += time−from (生成), requestMs += time − (stepStart ≤ from ? stepStart : from)
(모델), requests++. At `turn/end`: keep only if output>0, modelMs ≥ 200, turn ≥ 200 ms. Rates: TPS = out/turn s,
모델 = out/requestSeconds, 생성 = out/modelSeconds. Providers ordered by count desc.
`CacheLine` = `"캐시히트 x.x%"` = round(100·read/(read+miss), 1, away from zero), capped 99.9 when miss>0; nil if no numbers.
`ShortModel` (:140-148): `deepseek-flash`→"V4.1 Flash"; strip `deepseek-`; parts `vN…` uppercased, others capitalized.

Ownership: a task belongs to the shown Claude session if it started within 0..60 s after a worker call time from that
session's log or its `<session>/subagents/agent-*.jsonl` (:60-101). Worker call = assistant `tool_use` whose
`input.command` contains `dsh-worker` and one of `run-worker`, `dsh.cmd`, `bin.js` (:132-135). On a Mac the entry points
will differ (e.g. a shell script) — `StartsWorker` needs a Mac variant.

---------------------------------------------------------------------------------------------------------------------

## 4. Antigravity desktop capsule (AntigravitySessions.cs)

Chat in front: window title (`ConversationTitle`: blank or exactly "Antigravity" → none, :242-243). Since Antigravity
2.36 the window reads `"<title> - <more>"`, the whole cut to 25 chars + "..." when longer. `TitleMatches(window, title)`
(:249-261): equal → yes; window ends "..." → shown = window less "..."; if cut and title longer than shown → title
starts with shown; else shown must start with title and the rest start with `" - "`, or (cut) the rest is a prefix of
`" - "`, or rest empty and shown.Length ≥ 24.
Errors: `"현재 화면 대화 확인 대기"`, `"Antigravity 기록 파일 없음"`, `"Antigravity 기록 읽기 대기"`,
`"현재 화면 제목과 일치하는 Antigravity 대화 없음"`, `"같은 제목의 Antigravity 대화가 여럿임"`, `"Antigravity 대화 기록 파일 없음"`.

Data `~/.gemini/antigravity` (same on Mac; exists; lsVersion 2.38.0; `conversation_summaries.db` has 0 rows today):
- `conversation_summaries.db`: `select conversation_id, title, status from conversation_summaries where title <> '' and
  source <> 'CORTEX_TRAJECTORY_SOURCE_CLI' and agent_name = '' and coalesce(parent_conversation_id,'') = ''` (:398-400),
  filter with TitleMatches. Several → `Newest`: the one with the latest `annotations/<id>.pbtxt` field
  `last_user_view_time {seconds nanos}` (regex :217); tie or none → ambiguous.
- `conversations/<id>.db`: `select idx, step_type, metadata from steps` (all), `gen_metadata` (see below). Reuse the
  snapshot if (db size, mtime, -wal size, mtime, status) unchanged (:336-339).
- running = status ∈ `CASCADE_RUN_STATUS_RUNNING | _BUSY | _CANCELING` (:356).

Protobuf (hand-rolled reader `AntigravityProto` :24-95; last occurrence of a field wins; Timestamp {1 s, 2 ns} → ms):
- Step type 14 = user input, 15 = PLANNER_RESPONSE (model request), 23 = compaction checkpoint; others are tools.
- metadata: 1 created, 6 first token, 7 answer in, 8 done, 9 usage {1 model enum, 2 input, 3 output (thinking incl.),
  4 cache write, 5 cache read}.
- `Rows` (:153-190): input → close the open turn with `idle` at lastEnd, then `user` at created ?? lastEnd; request →
  `assistant(At = completed ?? created, Created, FirstToken (if ≥ created), Completed = 7 ?? 8, tokens, model name,
  Streamed = completed)`; every step moves lastEnd to max(8 ?? 7 ?? 6 ?? 1). End: if open and !running → `idle` at lastEnd.
  Outcome always "succeeded" (stopped turns read 완료).
- gen_metadata: `select idx, data from gen_metadata where idx > ?1 and length(data) < 262144 order by idx` →
  `ModelIn`: enum 1.3, id 1.19 (≤ 80 chars), budget 1.9.10.4 (:479-486), cached per enum. Context count:
  `select idx, length(data) from gen_metadata order by idx desc limit 1`, then (only when idx/length changed)
  `select data from gen_metadata where idx = ?1` → 1.9.10.1 (`ContextIn` :469-470). Context = that ?? last request's
  input+cache. Budget = budget of the last request's enum (`LastModel`); none → no ring.
- Names (`AntigravityModels` :103-145): `gemini-pro-orchestrator-g1-pro`→"Orchestrator (Argon)"; `…orchestrator-<letters>`
  → "Orchestrator (Name)"; other orchestrator → "Orchestrator"; contains `-worker` → "Flash Worker"; `gemini-<ver>-words…`
  → "Gemini <ver> Words" stopping at grade words {trial, high, low, medium, xhigh, minimal, tiered, a}; else ModelNames.Short.
  `Namer`: a worker request is named after the conversation's latest non-worker model.
- Ring (:362-376): ContextFill = context/budget; RingNote = Note(model, budget), or when the newest step is type 23:
  `"<short model>\n압축됨"` with RingNoteDone = true (green) until any newer step arrives.
Version bases: route 1<<44, session −(1<<39).

---------------------------------------------------------------------------------------------------------------------

## 5. Antigravity automatic compaction (AntigravityCompactor.cs)

User-visible: settings toggle `"Antigravity 자동 압축"` (default ON) with tooltip
`"컨텍스트 300K 이상 대화가 답을 마치고 10분 조용하면 캐시가 식기 전에 Antigravity의 /compact로 압축 (20분 넘게 쉰 대화는 안 함) · 창은 건드리지 않음 · 압축된 대화는 캡슐에 '압축됨'"`
(OverlayContext.Menu.cs:209-220). Effect: the chat gets Antigravity's own compact chip; capsule ring note shows green "압축됨".

Timer: first scan 40 s after start, then every 1 min (:25, :42); single-flight guard.
Candidates (:128-151): summaries rows `conversation_id, status, not_fully_idle, last_modified_time` with the same
app-only filter; `last_modified_time` parsed as UTC within the last 30 min (Late+Quiet).
`ReadChat` (:155-185): `select idx, step_type, metadata from steps order by idx desc limit 60` → `TailOf` (newest index/type,
latest of fields 1/6/7/8, answered = a type-15 step newer than the newest type-14); only if otherwise due, read context
from the newest gen row (1.9.10.1), fallback newest request usage 2+4+5.
`Due` (:70-76): status == `CASCADE_RUN_STATUS_IDLE`, not_fully_idle false, newest type ≠ 23, answered, LastAtMs > 0,
context ≥ 300 000, 10 min ≤ quiet < 20 min. One send per (chat, newest idx) — failures not retried.
Send (:188-207): POST `http://127.0.0.1:<httpPort>/exa.language_server_pb.LanguageServerService/SendUserCascadeMessage`,
headers `Connect-Protocol-Version: 1`, `x-antigravity-csrf-token: <csrfToken>`, `Content-Type: application/json`, timeout 20 s,
body `{"cascadeId":"<id>","items":[{"item":{"slashCommand":{"info":{"name":"compact","type":"SLASH_COMMAND_TYPE_SYSTEM","icon":"collapse_all"}}}}]}`.
Port/token discovery (:212-230): newest-mtime `~/.gemini/antigravity/daemon/hub_*.json`, keys `httpPort`, `csrfToken`
(Mac file seen: `hub_49155.json` with `pid, httpsPort, httpPort, lsVersion, csrfToken`). No process command-line reading.
Log line (DiagnosticLog "antigravity-compact"): `"<id8> context N quiet M min → HTTP 200"`; never log the token.
Probe `--antigravity-compact-probe <out.json>` (ProbeRunner.cs:162) writes `Inspect()` verdicts without sending.

---------------------------------------------------------------------------------------------------------------------

## 6. Which window gets a capsule (CodexWindowLocator.cs, CodexWindowClassification.cs)

Windows behaviour: one main capsule, only on the FOREGROUND window (`GetForegroundWindow` → `GetAncestor(GA_ROOT)`),
poll every 350 ms (OverlayContext.cs:184) in a background task (:405-500), one reader per app:
Claude → ClaudeDesktop (+ DeepSeek worker rows); OpenCode → OpenCodeSource; DSH → DeepSeekSessionSource;
Antigravity → AntigravitySource; Paseo → PollPaseo; else Codex route monitor.
- App identity by executable path (`ClassifyExecutablePath` :735-800): `Claude.exe` under `\WindowsApps\Claude_` or
  `\AnthropicClaude\` (not `\claude-code\`); `OpenCode.exe` under `\ai.opencode.desktop\`; `DeepSeek Harness.exe` under
  `\Programs\DeepSeek Harness\`; `Antigravity.exe` under `\Programs\Antigravity\` (not language_server / agy);
  `Paseo.exe` under `\Paseo\`; ChatGPT.exe under `\WindowsApps\OpenAI.Codex_` or `Codex.exe` → Codex.
- Host window (`CodexWindowClassifier.Select`): same process, visible, not minimized, no owner, class
  `Chrome_WidgetWin_1`, ≥ 500×400, ex-style excludes tool/layered (Claude: tool/transparent/noactivate), largest area;
  must be the foreground one (Claude pop-out windows count on their own). `TryReadWindowInfo` rejects frames < 500×400.
- Window info: GetWindowRect, DWM extended frame bounds, caption-button bounds (DWMWA_CAPTION_BUTTON_BOUNDS), monitor
  working area, DPI, chrome metrics, `IsZoomed` (maximized).
- `IsPointOnKnownHost` (:283-330): z-ordered window under the cursor (ignoring own overlay + highlight windows and own pid)
  must be the confirmed host — used while dragging in edit mode.

macOS equivalent:
- Identity: bundle id instead of path — `com.openai.codex`, `com.anthropic.claudefordesktop`, `ai.opencode.desktop`,
  `com.deepseek.dsh`, `com.google.antigravity` (NOT `com.google.antigravity-ide`, the separate "Antigravity IDE.app"),
  `sh.paseo.desktop`. CLIs/helpers have no bundle id → excluded for free.
- Foreground: `NSWorkspace.shared.frontmostApplication` + its frontmost layer-0 window from
  `CGWindowListCopyWindowInfo(.optionOnScreenOnly)` (Mac WindowTracker already does per-app frontmost ≥ 400×300).
  Decide: Windows shows only on the foreground app; Mac currently shows on every tracked app's frontmost window.
- Window title (needed by OpenCode/DSH/Antigravity mapping and Codex home detection): `kCGWindowName` needs Screen
  Recording permission; `AXUIElementCopyAttributeValue(kAXFocusedWindowAttribute → kAXTitleAttribute)` needs
  Accessibility permission. Pick AX (title + `kAXFullScreenAttribute` + zoom state) and prompt once; without it fall back
  to "most recently updated session" (OpenCode `max(time_updated)`, DSH newest log mtime, Antigravity newest
  `last_modified_time`) and say so in the menu. Title formats on Mac (" · OpenCode", " — DeepSeek Harness",
  "<title> - …" cut at 25) are UNVERIFIED — check with AX on first run.
- Maximized: no IsZoomed; treat "zoomed" = window frame equals `NSScreen.visibleFrame` (± a few pt) or AX full screen.
- DPI: none needed — work in points; dip ≡ pt (Windows `dip*dpi/96` → Mac points × 1). Working area = `NSScreen.visibleFrame`
  of the screen containing the window (convert CG top-left ↔ AppKit bottom-left as `WindowTracker.appKitRect` does).
- Caption buttons: traffic lights are at the top LEFT on Mac (~70 pt wide incl. margin); title bar height ~28 pt
  (Electron apps with hidden title bars: ~38-52 pt). "제목 표시줄 오른쪽" maps to the right end of the title bar band.
- Point-under-cursor host check: `CGWindowListCopyWindowInfo` z-order + `NSEvent.mouseLocation`, skipping own windows.

---------------------------------------------------------------------------------------------------------------------

## 7. Capsule placement (OverlayLayout.cs, OverlayContext.cs:826-848)

Anchor modes (OverlaySettings.cs:6-12) and menu text (OverlayContext.Menu.cs:30-33):
`TitleBarTopRight=3 "제목 표시줄 오른쪽"`, `Auto=0 "자동 배치"`, `InsideTopRight=1 "창 안 오른쪽 위"`,
`InsideBottomRight=2 "창 안 오른쪽 아래"`. Default InsideBottomRight for every app; unknown int → TitleBarTopRight.

Per-app rules before layout:
- `CodexAnchor` (:841): Codex bottom-right → top-right when on the home screen (title "ChatGPT" or "Codex") or the window
  is not maximized. Codex top-right uses `HeaderOffsetDip = 92` (below its header row) instead of 56.
- `InnerAnchor` (:847): Claude split pane/side-panel chat column (RightInset ≠ 0, not RailCorner) bottom-right → top-right.
- OpenCode/DSH/Antigravity: their own anchor, no extra rule.

Sizes (dip; ×scale%/100; Mac: points): collapsed 360×34 (TwoFields), title-bar 240×34, primary-only 116×34, but a
capsule with numbers is measured to its content (`AutoCapsule.Measure`, AutoCapsule.cs:211-284: label font Segoe UI 10 pt,
value Segoe UI Semibold 12 pt, padding 10, metric gap 8, radius 10, line gap 15% of text height, edit handle 12).
Scale 60–130 %, default 100.

`CalculateLegacy` (:631-790) for Auto/InsideTopRight/InsideBottomRight; `visibleHost` = extended frame ∩ working area;
outside gap 10, inside margin 18:
- InsideTopRight: x = host.Right − w − 18, y = host.Top + HeaderOffset (56, Codex 92).
- InsideBottomRight: x = host.Right − w − 18, y = host.Bottom − h − 18; panel opens upward.
- Auto: outside right of the window if the screen has room (capsule or panel width + 10), at y = host.Bottom − h − 70;
  else outside left; else InsideTopRight. Panel direction by `ChooseDirection` (normal fit below, then above, then the
  side that fits minimum rows, then the larger).
- Clamp inside working area with 10 gap. Screen narrower than the capsule → PrimaryOnly; narrower than that → hidden.
- Small vs maximized: no general rule except Codex's (above); a small window simply moves the capsule with its corner.
`CalculateTitleBar` (:492-602): caption band from DWM caption-button rect (else system metrics); capsule right-aligned
8 dip left of the caption buttons, vertically centred in the band, title reserve 160 dip at the left; shrink scale
1 % at a time (down to 60) then PrimaryOnly; no fit → hidden.
`CalculateManual` (:345-490): capsule centred on the saved attachment point, clamped to the working area; panel below,
else above; avoid the caption buttons when the panel opens.
Scale fallback (`CalculateFitting` :186-201): with three numbers shown, retry from the set scale down to 60 % until the
capsule fits with both fields; else hidden.
Ring/meter row (`WithRing` :211-293, `BelowRing` :304-314): the ring module stands on the capsule's right end; the window
grows upward by ring diameter (2.8 text lines + margins) + gap (+ CPU line height). At InsideTopRight the host top is
first lowered by that rise, so the ring sits where the capsule would and the capsule steps down. No ring on the open
panel or a waiting capsule; with the CPU meter the capsule may widen leftwards (right edge fixed).
Open list (Ctrl list) without room (`AdaptiveList` :145-184): other side of the capsule, else the list alone over the
capsule, scaling down to 60 %.
Panel size (`TryGetPanelSize` :839-876): chrome 122 dip (compact 54) + rows × 30 (min 24).
Snapped windows: no special code; a snapped window is just a smaller frame (Windows clamps to its monitor working area).
On Mac, Stage Manager / tiling likewise need nothing extra; full-screen spaces need `.fullScreenAuxiliary` (already set).

Interaction state (OverlayInteraction.cs): states Collapsed / Expanded / HiddenForSpace. Click capsule (mouse-up)
toggles Expanded; while expanded, poll buttons every 40 ms (OverlayContext.cs:191) and collapse on a new press outside
(the opening click's release is ignored). Collapse on chat change (`ActiveRouteThreadState`, thread id case-insensitive)
and on host/reference-point change (`OverlayAnchorTargetState`). Mac: `NSEvent.addGlobalMonitorForEvents(.leftMouseDown…)`
instead of GetAsyncKeyState polling; the capsule panel must then accept mouse events (Mac CapsulePanel currently
`ignoresMouseEvents = true`).

---------------------------------------------------------------------------------------------------------------------

## 8. Manual position/size editing (ManualAttachment.cs, OverlayEditPolicies.cs, OverlayContext.Editing.cs,
## AttachmentTargetHighlightForm.cs, TokenStripForm.cs:399-420, 580-620, 760-912)

Menu: `"위치·크기 조절…"` (start), while editing `"조절 완료"` (save, enabled only when the capsule is over the host) and
`"조절 취소"`; under `"배치"`: per-app submenus then separator and `"기본 위치로 복원"`. Keys in edit mode: Enter = save,
Esc = cancel. Save failure balloon: `"오버레이를 Codex·Claude 창 위로 옮겨주셈."`, `"위치 설정을 저장하지 못했음."`,
reset failure `"복원한 위치를 저장하지 못했음."`.

Flow: Begin (only from the collapsed capsule; closes the list; the overlay window becomes activatable) → drag anywhere on
the capsule = Move, drag the bottom-right square (EditHandleSize 12 dip, clipped to capsule) = Resize →
preview each mouse-move → on mouse-up complete → Save/Cancel → refocus the host window.
- Move: the overlay follows the cursor; `SelectTarget` = host bounds contain cursor AND the window under the cursor is the
  host. Valid → highlight the host, `CanSave = true`; on completion `Capture` the attachment. Invalid → no highlight,
  layout snaps back to the last saved draft center (`OverlayEditPreviewLayoutPolicy`: during a valid move the layout is
  not re-applied so the window keeps following the cursor).
- Resize: `CalculateScale(startSize, startScale, dx, dy)` = round(startScale × max((w+dx)/w, (h+dy)/h)) clamped 60–130;
  top-left fixed; re-capture the attachment from the new center.
- Attachment = nearest of 8 reference points (TopLeft, TopCenter, TopRight, LeftCenter, RightCenter, BottomLeft,
  BottomCenter, BottomRight; ties by enum order) + offset in dip (= px × 96/dpi). Resolve = point + round(offset×dpi/96,
  away from zero). Default `TopRight, (−344, 24)`. Valid offsets finite, |x|,|y| ≤ 4096.
- Saving sets `ManualPlacementEnabled = true` (one attachment + scale shared by all apps — not per app); choosing any
  anchor item turns manual placement off. Reset = manual on with the default attachment and 100 %.
Highlight form: a click-through, non-activating, topmost window covering the host bounds, drawn as a 2-dip ring
(region = outer minus inset), colour `TargetHighlight` = dark #8E7EFF, light #6F5BDA (WindowsTheme.cs:33,45).
Mac: borderless `NSPanel` (`ignoresMouseEvents = true`, level above the host), `CAShapeLayer` stroked 2 pt rect.
Overlay drag on Mac: make the capsule panel accept mouse events only in edit mode (or `isMovableByWindowBackground`),
track `mouseDragged` in screen coordinates, Enter/Esc via `keyDown` (panel must `canBecomeKey` while editing).

---------------------------------------------------------------------------------------------------------------------

## 9. Settings and menu items in this group

Windows settings file `%LOCALAPPDATA%\…\settings.json` (`AppPaths.DataFolder/settings.json`, OverlaySettings.cs:74).
Keys: `ClaudeAnchorMode`, `CodexAnchorMode`, `OpenCodeAnchorMode`, `DeepSeekAnchorMode`, `AntigravityAnchorMode`,
`PaseoAnchorMode` (ints; legacy `AnchorMode`; missing app keys fall back to Claude's, :233-238), `ManualPlacementEnabled`,
`MainAttachment {ReferencePoint, OffsetXDip, OffsetYDip}`, `OverlayScalePercent`, `AntigravityCompactEnabled` (default
true), `CacheHitLineEnabled`/`ProviderLineEnabled` (default true), `ContextRingEnabled` (true), `CpuMeterEnabled` (false).
Mac: UserDefaults keys with the same names (the Mac app already uses `capsulePlacement` and `capsuleHidden.<bundle>`).

Tray menu structure (OverlayContext.Menu.cs:6-66): version line; `"채팅: <id>"`; `"잠시 숨기기"`/`"다시 표시"`;
`"위치·크기 조절…"`, `"조절 완료"`, `"조절 취소"`; `"배치"` ▸ `"Claude 배치"`, `"Codex 배치"`, `"OpenCode 배치"`,
`"DeepSeek Harness 배치"`, `"Antigravity 배치"`, `"Paseo 배치"` (each ▸ the four anchors, checked = current, none checked
while manual placement is on), separator, `"기본 위치로 복원"`; `"설정"` ▸ … `"딥식 캐시히트 줄 표시"` (tip
`"딥식 작업 한 번의 입력 중 캐시에서 읽은 비율"`), `"딥식 제공처 표시"` (tip `"딥식 작업이 부른 API 제공처(DSH 설정의 이름)"`),
`"Antigravity 자동 압축"`; `"종료"`. Hiding/anchor/reset all cancel an edit in progress first.

---------------------------------------------------------------------------------------------------------------------

## 10. Windows-only dependencies → macOS

| Windows | Used for | macOS |
|---|---|---|
| `winsqlite3.dll` P/Invoke (OpenCodeSessions.cs:384-452) | OpenCode, Antigravity DBs, json_extract | system `libsqlite3` (`import SQLite3`), `sqlite3_open_v2(SQLITE_OPEN_READONLY)`, busy timeout 200; JSON1 is built in. WAL DBs need a readable `-shm`/`-wal` (they exist next to the db); never `immutable=1` (would miss WAL rows). |
| ZstdSharp (DeepSeekRate.cs:190) | DSH logs | no Apple zstd codec: vendor libzstd as a SwiftPM C target (or a zstd Swift package); keep `FrameEnds` in Swift. |
| `GetWindowText` | chat titles | AX `kAXTitleAttribute` (Accessibility permission) — see §6 |
| `GetForegroundWindow`/`EnumWindows`/`GetWindowRect`/`IsIconic`/`IsZoomed`/`GetWindowLong` class & ex-style | host window | `NSWorkspace.frontmostApplication`, `CGWindowListCopyWindowInfo` (layer 0, alpha, bounds, owner pid, z-order), AX for minimized/zoomed |
| `QueryFullProcessImageName` | app identity | `NSRunningApplication.bundleIdentifier` (libproc `proc_pidpath` only if a CLI must be told apart) |
| `DwmGetWindowAttribute` caption bounds, `GetSystemMetricsForDpi` | title-bar placement | AX `kAXCloseButtonAttribute`/`kAXZoomButtonAttribute` frames, or fixed traffic-light inset; title-bar height from AX or ~28 pt |
| `GetDpiForWindow`, `Screen.WorkingArea` | scaling, clamps | points; `NSScreen.visibleFrame`, `backingScaleFactor` only for pixel snapping |
| `GetAsyncKeyState`, `GetCursorPos` | outside-click, drag | `NSEvent.addGlobalMonitorForEvents`, `NSEvent.mouseLocation` |
| `SetForegroundWindow` (Editing.cs:263) | refocus host after edit | `NSRunningApplication.activate()` |
| TransparencyKey/Region forms | highlight ring, capsule shape | `NSPanel` + `CAShapeLayer`/`NSBezierPath` |
| `HttpClient` to 127.0.0.1 | Antigravity compact | `URLSession` (ephemeral); ATS allows plain http to 127.0.0.1/localhost for local addresses — verify, else add `NSAllowsLocalNetworking` |
| `System.Threading.Timer` 40 s/1 min | compactor | `DispatchSourceTimer` on a utility queue |
| (CpuTop: NtQueryInformationProcess command line/env) | not this group | `sysctl(KERN_PROCARGS2)` if needed |

---------------------------------------------------------------------------------------------------------------------

## 11. Self-tests to port to swift-testing (input → expected)

OpenCodeChecks.cs (rows built with `Request(created, first, completed, output, reasoning, input=100, read=900, write=0, model="deepseek-v4.1-flash", streamed)`):
1. turn1 = user@0, req(1000,2000,3500,300,100,streamed 3000), req(6000,7000,8500,500,100,read 1900,streamed 8000), idle@10000 succeeded → Output 1000, Input 3000, Cached 2800, 완료, 2 requests, 10 s, TPS 100, 모델 250, 생성 500.
2. user@0, req(1000,2000,4000,200,0) no streamed, idle@5000 → 모델 200/3, 생성 100.
3. turn1 → Context 2000, Provider "opencode-go", Model "deepseek-v4.1-flash", turn Model same.
4. turn1 + user@20000 + req(21000,22000,nil,50,0,read 5000) → shown Output 1000, Running true, 10 s, Recent 1; Context still 2000.
5. user@0 + req(1000,2000,nil,10,0) → Running true, Seconds nil.
6. turn1 first 2 rows + synthetic@4000 + user@4500 + req(5000,5500,7000,200,0) + idle@9000 interrupted → Output 600, "중단", 2 requests, 9 s, Recent 1.
7. turn1 first 3 rows + idle failed → "오류".
8. running + req(23000,23500,25000,300,0,read 9000,write 30000) + idle@30000 → Recent [300, 1000], shown Output 300 not running; Recent[0].Restored, not Recent[1].
9. [req(0,500,1000,10,0)] alone → Running true.
10. turn1 + user@20000 + req(20100,22000,27000,0,0,input 0,read 0) + idle interrupted → shown Output 1000 완료, Recent 1; plus a running turn after → Output 1000 Running, Recent 1; the blank turn alone → "중단", Output 0.
11. SessionTitle("긴 문서 요약 · OpenCode") = "긴 문서 요약"; "OpenCode", " · OpenCode", nil → nil.
12. Compaction Point: default 1M→850 000; 64 000→48 000; "50%"→500 000; 128 000 "20%"→102 400; "12.5%"→875 000; 20000 tokens→980 000; window 16 000 with 20000→16 000; 2 000 000 tokens→850 000; auto false→1 000 000; "150%", "{ not json", {"mcp":{}}, [1] → Default; jsonc with comment + trailing commas "60%" → (true, 0.6, nil).
13. Fixture DB (tables session_v2/session_message/kv as in OpenCodeChecks.cs:90-98) → Read("긴 문서 요약") id ses_main, App OpenCode, TPS 100/250/500; ContextUsed 2000, Fill 2000/850 000, RingNote "Deepseek V4.1 Flash\n850K", Window 1 000 000.
14. Write config buffer "50%" → RingNote "...\n500K", Fill 0.004 without new rows.
15. "두 개" → "같은 제목의 OpenCode 세션이 여럿임"; "없는 제목" → "현재 화면 제목과 일치하는 OpenCode 세션 없음"; "보관됨" → nil id.
16. Append turn-2 rows → Turn Output 300, History 2.
17. Presentation → SubLine "모델 250.00 TPS", SubLine2 "생성 500.00 TPS", Secondary "100.00".

DeepSeekChecks.cs (events: `Event(type,time)`, `Message(time, output, model="deepseek-flash", firstPiece=time-1000)` with usage input 100 / cacheRead 900):
1. task1 (turn 0→10 s, step 1000, msg 3000/400, step 6000, msg 8000/600) → Output 1000, 2 requests, TPS 100, 모델 250, 생성 500.
2. frame(task1)+frame(task2: 20→25 s, step 21000, msg 23000/300 "deepseek-v4-pro") → Output 300, TPS 60, 모델 150, 생성 300.
3. + running turn frame → still 300. 4. + first 12 bytes of a frame → still 300.
5. Line "DeepSeek V4 Pro 60.00 TPS", TtftLine "모델 150.00 TPS", PureLine "생성 300.00 TPS"; deepseek-flash → "DeepSeek V4.1 Flash 60.00 TPS"; nil model → "DeepSeek 60.00 TPS".
6. Cache: task1 read 1800 miss 200 → "캐시히트 90.0%"; 41 280/1 410 → 96.7%; 99 999/1 → 99.9%; miss 0 → 100.0%; 0/0 → nil.
7. Providers: task1 "deepseek-official"; task2 "openrouter"; task3 (2× v4-pro/openrouter, 1× official) → "openrouter\ndeepseek-official"; [] → nil.
8. WorkerRows(sub "모델 1.00 TPS", third "생성 2.00 TPS", providers "a\nb\nc\nd") → [(a,모델…),(b,생성…),(c,""),(d,"")]; with cache only → [("",모델),("",캐시히트 9.0%)].
9. SplitSubLine("DeepSeek V4 Pro 60.00 TPS") → ("DeepSeek V4 Pro","60.00","TPS"); "모델 71.50 TPS" → ("모델","71.50","TPS"); "모델 —" → ("모델","—","").
10. Latest(now = 25 s + 1 min, calls [−300 s, 19 s]) → Output 300, started second 20; now +11 min → nil; no calls → nil; call at −60 s or 21 s → nil.
11. StartsWorker: run-worker.ps1 path → true; `dsh.cmd` path → true; `Get-Content …\README.md` → false; `pwsh -File run-worker.ps1` (no dsh-worker) → false.
12. SubagentCalls(s1.jsonl) with subagents/agent-a1.jsonl tool_use at 10:11:01Z → [that time]; s2 → [].
13. FrameEnds(two frames) → [len(frame1), total]; with partial third → 2 ends; [] → [].
14. DSH Point: (1M, default, 256k) 678 464; (1M, 384k) 550 464; (1 048 576, 256k) 727 040; ratio 0.476837158203125 at 1 048 576 → 500 000; at 1M/384k → 476 837; auto false → 1M; window 0 → 0. OutputCap(opencode-go, deepseek-v4.1-flash) 384 000; (deepseek-official, deepseek-flash) 256 000.
15. Parse YAML (other entries, `# note`, quoted id, `# 500k` comment, headroom 32768, auto false) → (false, 0.476837158203125, 32 768); ratio 1.5 → default; "" → default.
16. FirstPiece: block-start@1500, tool-call-chunks time0 2500, text-chunks 3000 → FirstToken 2500, Created 1000 (step), Completed 5000; empty text-delta@1500, usage@1800, reasoning-delta "a"@2200 → 2200.
17. SessionTitle("긴 문서 요약 — DeepSeek Harness") ok; "DeepSeek Harness", " — DeepSeek Harness", "x - DeepSeek Harness" → nil.
18. Scratch ~/.dsh (projcache a="긴 문서 요약", b and c="두 개", broken.json; log = frame(request/context window 1M) + frame(task1); profile ratio 0.4768…) → id session-a, App DSH, Output 1000, TPS 100/250/500; ContextUsed 1000, Window 1M, RingNote "Deepseek V4.1 Flash\n477K", Fill 1000/476 837; presentation lines as OpenCode #17.
19. Append running frame + 10 bytes of another → Output 1000 Running. Rewrite with message 32000/50 + turn/end aborted → Output 50 "중단" not running, History 2.
20. Profile auto false (newer mtime) → RingNote "...\n1M". "두 개"/"없는 제목" → DSH error strings.
(Rendering checks at DPIs 96/144 — worker rows height = (1+rows)·SubHeight + rows·LineGap, never narrower — belong to the drawing group.)

AntigravityChecks.cs (protobuf builders V/L/S/T; base B = 1 795 000 000 000 ms):
1. Time(step1 meta, 6) = B+2000; usage field 3 = 400; Number([0xFF],1) nil; Field([0x0A,0x05,0x01],1) empty.
2. Steps (input@0; req 1000/2000/3000 out 400 in 100 read 900; tool 3000→5000; req 6000/7000/8000 out 600 read 1900; step 101@8000; input@20000; req 21000/22000/23000 out 300 in 50 read 2950), idle → shown Output 300, 완료, 3 s, TPS 100, 모델 150, 생성 300, Model "gemini-flash-worker-agy" (raw namer).
3. Recent [300, 1000 (8 s, TPS 125, 모델 250, 생성 500)], Context 3000.
4. running → Output 1000 Running, Recent 1. 5. last request without end → still 1000 Running.
6. LastModel → 1669; first step only → nil.
7. Display: g1-pro → "Orchestrator (Argon)"; orchestrator-neon → "(Neon)"; orchestrator-g2 → "Orchestrator"; gemini-orchestrator → "Orchestrator"; gemini-4-argon(-trial) → "Gemini 4 Argon"; gemini-4-hydrogen-tiered-high → "Gemini 4 Hydrogen"; gemini-3.8-flash-low → "Gemini 3.8 Flash"; gemini-3.5-flash-lite → "Gemini 3.5 Flash Lite"; gemini-3-flash-a → "Gemini 3 Flash"; claude-opus-5-5 → "Opus 5.5"; gemini-flash-worker-agy → "Flash Worker"; nil → nil.
8. Namer with 1668=g1-pro, 1669=worker → both "Orchestrator (Argon)", 5 → nil; earlier turn Model "Orchestrator (Argon)".
9. TitleMatches: "긴 문서 요약 작업과 그림 정리하고 마무리..." vs full → true; equal → true; "짧은 제목" vs "짧은 제목 둘" false; "짧은..." vs "짧은" false; "..." false; empty title false. ConversationTitle("Antigravity"), " " → nil.
10. 2.36 format: Win(t) = (t+" - Antigravity") cut 25 + "..."; Shows() true for 11-, 23-, 24-, 25-, 26-char and longer titles; "짧은 제목 - Antigravity" true; shorter title "그림 정리 작업", longer "…마무리하기", "…마무리 -" → false.
11. ViewedAtIn("…last_user_view_time:{seconds:1795093541 nanos:440000000}") = 1 795 093 541 440; "{ seconds: 12 }" = 12 000; none → nil.
12. ModelIn(gen) = (1669, "gemini-flash-worker-agy", 512 000); L(1,V(3,1417)) → (1417, nil, 0); [] → nil. ContextIn(gen) = 3000; others nil.
13. Fixture home (summaries incl. CLI, sub-agent, "예전 것" with older view time; conv-a.db with small gen row + 300 KB gen row naming "wrong") → Read(cut window) id conv-a, Output 300; ContextUsed 3000, Window 512 000, RingNote "Flash Worker\n512K", History 2; presentation 모델 150 / 생성 300 / TPS 100.
14. Second Read returns the same snapshot object (no reread). conv-c (budget only in a big row) → no ring, Output 10. "두 개"/"없는 제목" → Antigravity error strings.
15. status RUNNING → Output 1000 Running. New big gen row with 1.9.10.1 = 45 000 → ContextUsed 45 000, note "…512K".
16. Newest step type 23 → RingNote "Flash Worker\n압축됨", RingNoteDone true; then an input step → "Flash Worker\n512K", done false.
17. (Windows-only ClassifyExecutablePath cases → Mac: bundle-id table test.)
18. TailOf([15@60s,132@50s,15@40s,14@30s,15@1s]) → newest 4/15, answered, last B+60 000; [14,15,14] → not answered; newest 23 → type 23; [] → nil.
19. Due (end = B+60 s): idle ctx 300 000 @10 min true; 900 000 @19.9 true; 299 999 @12 false; @9.9 false; @20 false; RUNNING false; not_fully_idle false; unanswered false; compacted false.
20. RequestBody("ab\"c") parses; cascadeId "ab\"c"; slashCommand.info.name "compact", type "SLASH_COMMAND_TYPE_SYSTEM".

Placement (ClaudeChecks.cs:72-104, AutoCapsuleChecks.cs; ManualAttachment has JSON probes only — write new tests from code):
1. InnerAnchor(BottomRight, pane(630,−1488)) → TopRight; pane(280,−1057) → TopRight; pane(991,0) → BottomRight; nil → BottomRight; TitleBar kept; RailCorner pane → BottomRight.
2. CodexAnchor(BottomRight, home false, maximized false) → TopRight; (false, true) → BottomRight; (true, true) → TopRight; TitleBar/Auto kept.
3. Codex window 1920×1500 @240 dpi, work 3840×2100, InsideTopRight: header offset 92 → window Y 230; default 56 → 140; same right edge (Mac: 92 pt / 56 pt below window top).
4. Layout: long values widen capsule; set scale kept with room; narrow screen shrinks scale but keeps both fields and stays inside; expanded panel ≥ capsule width; ring: capsule width unchanged, window grows up, ring right = capsule right, ring bottom < capsule top within one MetricGap; no ring on open panel or waiting capsule.
5. New from code: CalculateScale((100,30),100,+50,0) → 130 (clamped); (−90,0) → 60; SelectReferencePoint ties by enum order; Capture/Resolve round-trip at 96/144 dpi; TrySanitize rejects NaN and |offset| > 4096; Interaction: mouse-up toggles, opening click release ignored, outside press collapses, inside does not.

---------------------------------------------------------------------------------------------------------------------

## 12. Mac app today vs missing (macos/Sources, read 2026-12-05)

Has:
- `WindowTracker.snapshot` — frontmost on-screen layer-0 window per bundle id (≥ 400×300, alpha ≥ 0.1), no permissions.
- `CapsulePanel` — one non-activating click-through capsule per app (ChatGPT/Codex, Claude, OpenCode), placements
  `오른쪽 위` / `가운데 위` / `왼쪽 위 (신호등 옆)` on the title bar (7 pt from top; right inset 14; left 84), kept just above
  the host in z-order; menu `캡슐` ▸ `<app> 창에 띄우기` toggles + `위치: …` (UserDefaults `capsulePlacement`, `capsuleHidden.<id>`).
- Capsule text = limits only: Codex 주간/5시간/컨텍스트 %, Claude 주간/5시간, OpenCode Go 주간 (+ windows ≥ 70 %).
- OpenCode Go usage API (`OpenCodeGo.swift`), keys in keychain.

Missing (this group):
- OpenCode chat capsule: SQLite reader, turn model (§0), compaction config, catalogue limit.
- DeepSeek Harness: bundle id `com.deepseek.dsh` not tracked; zstd; event reader; projcache title lookup; compaction YAML.
- DeepSeek worker rows on the Claude capsule (needs the Mac worker path and Claude session log/worker-call detection).
- Antigravity: bundle id `com.google.antigravity` not tracked; protobuf reader; summaries/conversation DBs; ring; "압축됨".
- Antigravity auto compaction + its menu toggle and setting.
- Window title reading (AX permission) and foreground-only behaviour; zoom/maximized detection; Codex home/maximized rule.
- Windows anchor modes (title bar right / auto / inside top right / inside bottom right) per app — Mac has three
  title-bar positions shared by all apps; no inside-window corners, no Auto, no per-app choice.
- Measured capsule layout (three rows, ring module, scale 60–130 %, hidden-for-space), click-to-expand panel and outside-click collapse.
- Manual position/size editing, target highlight, save/cancel/reset, Enter/Esc.
- Menu items: 배치 submenus, 위치·크기 조절…, 기본 위치로 복원, 잠시 숨기기, 딥식 캐시히트/제공처 toggles, Antigravity 자동 압축.
- Paseo (`sh.paseo.desktop` installed on this Mac) — source missing from this checkout.

---------------------------------------------------------------------------------------------------------------------

## 13. Could not determine

- PaseoSessions.cs and DockPills.cs are referenced but absent in this checkout (no Paseo capsule or dock-pill spec).
- Mac window title formats of OpenCode, DSH and Antigravity (suffixes and the 25-char cut) — unverified; needs AX.
- Whether the Mac sandbox-free app can open WAL DBs read-only here (in this agent's sandbox `mode=ro` failed with
  SQLITE_CANTOPEN; `immutable=1` worked) — verify from the built app.
- dsh-worker location and entry-point names on the Mac (Windows: `Documents\Claude\dsh-worker\home\sessions`, run-worker.ps1/dsh.cmd/bin.js).
- Whether Antigravity's language server on Mac (lsVersion 2.38.0) accepts the same SendUserCascadeMessage body — only
  tested on Windows 2026-12-03 (do a throwaway-chat test before enabling).
- OpenCode's catalogue key `models-dev:v2:catalog` is not yet present in the Mac DB (ring would be missing until it is).
