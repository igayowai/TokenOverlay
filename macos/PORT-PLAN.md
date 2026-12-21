# TokenOverlay macOS: full port plan

Goal (user, 2026-12-05): "윈도우에서 되던거 똑같이 되게 해" — everything the Windows overlay does, on the Mac.
Windows reference: branch `pc/tokenoverlay-main` (e0e3e10 = 0.10.13 + dock pills, Paseo, menu refresh).
Feature specs (read from the C# source, with file:line and the self-tests to port): `docs/port-spec/`
`turns.md` (turn stats, telemetry, context, cache), `apps.md` (OpenCode, DSH, Antigravity, placement, editing),
`ui.md` (menu, drawing, Ctrl list, meters, accounts, startup), `cache.md` (plugin, compaction, weekly split, Drive share).
PC project notes and memory (why things are the way they are): `~/Projects/TokenOverlay-pc-notes/`.

Rules carried over from the PC project: visual changes get a render draft first and are installed after the user's
"적용해"; public release only after "배포해"; never push to `origin` (the original author); private repo is `private`.

## Done (phase 0)
Weekly limits for Codex (app-server), Claude (oauth/usage, Windows pacing), OpenCode Go keys (keychain via
`security -i`), window-following capsules, Codex session-log snapshot, menu-bar menu, install script, 26 checks.

## Phases
Each phase: port the code and its Windows self-tests (swift-testing), render a draft when the look changes, install,
check live, commit, push to `private`.

1. Capsule like Windows (turns.md §1, ui.md §2): one turn reader per app; Codex turns from `~/.codex/sessions`
   (chat picked by window title → `session_index.jsonl`/`state_N.sqlite`, read-only), Claude turns from
   `~/.claude/projects`; 소모/직전, time, TPS, Fast marks, context ring, Codex cache hit, Claude cache countdown,
   details panel on click; light/dark theme; autosize. Limits leave the capsule (go to phase 5 pills).
2. Telemetry receiver 127.0.0.1:43189 (OTLP/HTTP): 모델·생성 TPS lines for Claude and Codex.
3. Other apps (apps.md): OpenCode (`~/.local/share/opencode/opencode.db`), DeepSeek Harness (`~/.dsh`),
   Antigravity (`~/.gemini/antigravity`), Paseo; DeepSeek worker rows; per-app placement menu (4 anchors), scale,
   manual move/resize editing.
4. Ctrl list (ui.md §3): recent turns, Claude cache sessions, OpenCode Go tables, weekly footer; adaptive open.
5. Limit pills (Windows: PowerToys dock): Antigravity 5h+week, Codex, Claude, OpenCode week remaining.
   Built 12-05 as one menu-bar status item drawn as a picture (LimitPills core + LimitPillsImage), port of
   DockPills.cs e0e3e10: pills show the share USED (Windows user decision 12-04, not "remaining"), green < 50 %,
   amber < 80 %, red ≥ 80 %, thin time bar under each weekly pill, "—" when no reading; menu switch "메뉴 막대 한도
   알약" (default on). Draft `--render-pills` (pills-draft-1-*.png); waiting for "적용해". ~388 pt wide at 22 pt.
6. Meters and extra lines (ui.md §4): CPU/RAM bars, third meter, CPU top lines with app icons, account tracking.
7. Cache and compaction (cache.md): plugin `tokenoverlay-cache` made Mac-aware, cache-bridge folder under
   `~/Library/Application Support/TokenOverlay/cache-bridge`, ping/keep window, lapse notice, turn-end compaction,
   Codex 압축 좋음 notice, Antigravity auto compaction, Claude token renewal retry every 30 min.
8. Weekly split and device sharing: Drive folder `~/Library/CloudStorage/GoogleDrive-*/내 드라이브/TokenOverlay`
   (exists, 2 Windows devices), device manager window, split lines.
9. Settings file, notifications, login item, diagnostics log/zip, menu refresh on display change; update check.

## Actions taken on the user's behalf (same as Windows; cache.md §7)
Ping and keep-ping (Claude requests read from cache, ≤ ~16 per kept session over 8 h); plugin auto compaction at
55 min idle (≥ 150k); turn-end compaction (≥ 300k, 2 min quiet); Antigravity /compact (≥ 300k, 10–20 min quiet);
token renewal (`claude auth status`, then one tiny Haiku request, ≤ every 30 min near expiry).

## User decisions (2026-12-05, AskUserQuestion, all the recommended option)
- Window titles: Accessibility permission (System Settings → Privacy → Accessibility → TokenOverlay).
- Telemetry: write both `~/.claude/settings.json` (env block) and `~/.codex/config.toml` (`[otel]` block). The
  `[otel]` block is the one approved exception to the "~/.codex is read-only" rule; back the file up first, touch
  nothing else there.
- Plugin: make `src/claude-mod/tokenoverlay-cache` work on both systems (code 14) and bump the Windows
  `CacheWatch.ModCode` with it; Windows picks it up at its next release.
- Limit pills: in the menu bar.

## Defaults chosen (no question needed)
Ctrl list opens with Control (as on Windows). Login item enabled on first run (as on Windows). No auto-update until a
Mac release exists (the menu shows the version). Third meter: GPU use if readable without root, else left out.

## PC notes check (2026-12-05)

Before each phase, read the PC session's notes in `~/Projects/TokenOverlay-pc-notes` (memory/*.md for the user's
choices, repo-notes handoffs for pitfalls) next to the Windows code. Read on 12-05; what they add to this plan:
- Codex small-window corner (codex-small-window-corner.md): non-maximized Codex → top right under the header.
  Built 12-05 (CodexPlacement, "maximized" = fills the screen's usable area); waiting for the draft's "적용해".
- Claude split view (CLAUDE_HANDOFF 2026-10-07, ctrl-list-turns-first 11-15): a capsule per pane, Ctrl list on
  each. Ported 12-05 (ClaudePanes in core, ClaudePaneReader, CapsuleKey in AppDelegate). Seen in the Mac tree
  (`--print-claude-panes`, one-pane window): AXGroup with AXDOMClassList token `dframe-pane`, header AXButton
  "<title>, 세션 이름 바꾸기", rail classes with `--session-rail-w`. Not seen yet: a real 2-pane window, focus switch.
- Capsule beside a mod's pane (capsule-beside-plugin.md, InnerAnchor): over the session rail's bottom right; a capsule
  moved inward goes top right. Ported with the same rules; the Mac plugin pane (AXGroup named "플러그인") is not
  seen yet (no mod pane was open; the only "플러그인" node was the sidebar's AXButton, which is ignored).
- Adaptive Ctrl list open (ctrl-list-adaptive-open.md): already in phase 4's list.
- Codex waiting capsule: Windows shows "현재 채팅 확인 대기" on the capsule too; the route's reason text is only in the
  diagnostics (OverlayContext.Diagnostics.cs), so phase 9's diagnostics carry it.
- 2026-12-05 user "적용해" on codex-corner-draft-1 → installed (58ee12f). Seen: Codex 1280x820 window, capsule top 127 = 35 + 92, right edge 18 in. Not seen yet: a filled Codex window going back to the bottom right.
- 2026-12-05 user: "오픈코드는 1개만 쓸거야" — one OpenCode Go account on the Mac (the keychain holds one key, "OpenCode Go 2"). Multi-account code stays as ported (Windows parity) but drafts and checks of the real look use one table; no work on adding accounts.
- 2026-12-05 details panel (ui.md §2.7, capsule click): on Windows TokenStripForm.OnMouseMove → HideForHover hides the capsule as soon as the pointer moves onto it (no Control, no button held), so the click that opens the details panel is practically unreachable; with Control held the Ctrl list opens instead. Not ported for that reason; the rows exist (CapsuleLines.expandedRows) if the user asks for it. ShowContextProgress is always false in TurnPresentation.Create, so no progress bar either.
- 2026-12-05 split view checked live (user: "칸 나누고 이런 상태는 니가 컴퓨터유즈로 상황을 만들어서 시험하고 검증해"): opened a second Code session as a split pane, ran the test build (installed app stopped meanwhile), measured with --print-claude-panes and CGWindowList. Found and fixed: ClaudePaneReader treated AXHeading as a leaf and kept only the last button name, so the rename button "<title>, 세션 이름 바꾸기" was never read and the left pane's chat stayed unknown. After the fix: both titles found; focused left pane → main capsule top right (right edge 984-18), right pane → display capsule bottom right (1680-18); Control over either capsule opens its list (up from the bottom-right one, down from the top-right one, 6 pt gap, right edges aligned), released → closed. Split closed and the installed app restarted afterwards.
- 2026-12-05 phase 6 meters built (CPU via host_statistics ticks, memory = Activity Monitor "Memory Used", third bar =
  IOAccelerator "Device Utilization %" with its percent at the foot (no temperature without private APIs), CPU lines
  from sysctl/proc_pid_rusage grouped by app bundle, launcher icons by bundle id); menu "CPU·램·GPU 표시", off by
  default, off renders byte-identical. Draft meters-draft-1-*.png; waiting for "적용해". Not in this step: account
  tracking (ui.md §4.4); runtime icons only for a runtime inside an app bundle (Q4); a fresh Claude session (no
  --resume) reads "이름 모름" until the phase-7 mod reports its pid; Apple's own programs hide their environment from
  other processes, so orphaned work is named only when it runs a non-Apple program (python, node, …).
