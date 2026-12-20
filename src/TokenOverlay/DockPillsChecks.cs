// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

using System.Diagnostics;

namespace TokenOverlay;

// --dock-pills-tests <json>: the pills' numbers and colours, Antigravity's limits answer, and the picture's size.
// --dock-pills-probe <json> [png folder]: what the pills would show on this PC now (numbers, dock found, timings) and,
// with a folder, the real readings and sample states rendered in both themes at the dock's dpi.
internal static class DockPillsChecks
{
    private static Bitmap? NoLogo(PillService service, int size) => null;

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr handle, int message, IntPtr wParam, IntPtr lParam);

    public static object Run()
    {
        var results = new List<object>();
        void Check(string name, bool ok, object? seen = null) => results.Add(new { name, ok, seen });
        var now = DateTimeOffset.Parse("2026-12-04T00:00:00Z");

        const string answer = """
            {"response":{"groups":[
              {"displayName":"Gemini Models","buckets":[
                {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.9858943,"resetTime":"2026-12-10T12:41:23Z"},
                {"bucketId":"gemini-5h","window":"5h","resetTime":"2026-12-03T23:41:23Z"}]},
              {"displayName":"Claude and GPT models","buckets":[
                {"bucketId":"3p-5h","window":"5h","remainingFraction":0.5,"resetTime":"2026-12-04T02:00:00Z"}]}],
             "description":"x"}}
            """;
        var parsed = AntigravityQuota.Parse(answer);
        Check("antigravity: Gemini group's weekly share", parsed?.Week?.Left is > 0.985 and < 0.986, parsed?.Week?.Left);
        Check("antigravity: a bucket without remainingFraction is empty (0), not the other group's", parsed?.FiveHours?.Left == 0, parsed?.FiveHours?.Left);
        Check("antigravity: no Gemini group → null", AntigravityQuota.Parse("""{"response":{"groups":[{"displayName":"Claude and GPT models","buckets":[]}]}}""") is null);
        Check("antigravity: empty Gemini buckets → null", AntigravityQuota.Parse("""{"response":{"groups":[{"displayName":"Gemini Models","buckets":[]}]}}""") is null);
        Check("antigravity: JSON array root → null", AntigravityQuota.Parse("[]") is null);
        Check("antigravity: not JSON → null", AntigravityQuota.Parse("<html>") is null);

        const string cliAnswer = """
            {"conversation_id":"","status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Claude and GPT models","buckets":[
                {"id":"3p-5h","window":"5h","remaining_fraction":0.25,"reset_time":"2026-12-13T10:00:00Z"}]},
              {"name":"Gemini Models","buckets":[
                {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.976,"reset_time":"2026-12-20T06:46:54Z"},
                {"id":"gemini-5h","window":"5h","remaining_fraction":0.930,"reset_time":"2026-12-13T11:38:54Z"}]}]}}}
            """;
        var cliParsed = AntigravityQuota.ParseCli(cliAnswer);
        Check("antigravity cli: Gemini group 5h and weekly parsed, 3p group ignored",
            cliParsed?.Week?.Left is > 0.975 and < 0.977
            && cliParsed?.FiveHours?.Left is > 0.929 and < 0.931
            && cliParsed?.Week?.ResetsAt == new DateTimeOffset(2026, 12, 20, 6, 46, 54, TimeSpan.Zero)
            && cliParsed?.FiveHours?.ResetsAt == new DateTimeOffset(2026, 12, 13, 11, 38, 54, TimeSpan.Zero),
            $"{cliParsed?.FiveHours?.Left}/{cliParsed?.Week?.Left}");
        var cliMissing = AntigravityQuota.ParseCli("""
            {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
              {"name":"Gemini Models","buckets":[
                {"id":"gemini-5h","window":"5h"},
                {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.5}]}]}}}
            """);
        Check("antigravity cli: missing remaining_fraction reads as 0 and missing reset_time as null",
            cliMissing?.FiveHours is { Left: 0, ResetsAt: null }
            && cliMissing?.Week is { Left: 0.5, ResetsAt: null },
            $"{cliMissing?.FiveHours?.Left}/{cliMissing?.Week?.Left}");
        Check("antigravity cli: non-SUCCESS status → null",
            AntigravityQuota.ParseCli("""{"status":"ERROR","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.9}]}]}}}""") is null);
        Check("antigravity cli: empty buckets → null",
            AntigravityQuota.ParseCli("""{"status":"SUCCESS","command":{"data":{"groups":[{"name":"Gemini Models","buckets":[]}]}}}""") is null);
        var cliNoisy = AntigravityQuota.ParseCli("warning: starting\n" + cliAnswer + "\ndone");
        Check("antigravity cli: extracts JSON surrounded by non-JSON noise",
            cliNoisy?.FiveHours?.Left is > 0.929 and < 0.931 && cliNoisy?.Week?.Left is > 0.975 and < 0.977,
            $"{cliNoisy?.FiveHours?.Left}/{cliNoisy?.Week?.Left}");
        Check("antigravity cli: malformed JSON → null",
            AntigravityQuota.ParseCli("{not valid json") is null && AntigravityQuota.ParseCli("plain text") is null);

        var tempRoot = Path.Combine(Path.GetTempPath(), "TokenOverlay-agy-activity-" + Guid.NewGuid().ToString("N"));
        var tempApp = Path.Combine(tempRoot, "app");
        var tempCli = Path.Combine(tempRoot, "cli");
        Directory.CreateDirectory(tempApp);
        Directory.CreateDirectory(tempCli);
        try
        {
            var checkNow = new DateTimeOffset(2026, 12, 13, 12, 0, 0, TimeSpan.Zero);
            var recent = checkNow.AddSeconds(-30).UtcDateTime;
            var stale = checkNow.AddMinutes(-10).UtcDateTime;

            var shm = Path.Combine(tempCli, "conversation_summaries.db-shm");
            File.WriteAllText(shm, "");
            File.SetLastWriteTimeUtc(shm, recent);
            Check("antigravity activity: recent -shm alone → false",
                !AntigravityQuota.WorkedRecently(checkNow, tempApp, tempCli));

            var wal = Path.Combine(tempApp, "conversation_summaries.db-wal");
            File.WriteAllText(wal, "");
            File.SetLastWriteTimeUtc(wal, stale);
            var jetbox = Path.Combine(tempCli, "jetbox_summaries_proto.pb");
            File.WriteAllText(jetbox, "");
            File.SetLastWriteTimeUtc(jetbox, stale);
            Check("antigravity activity: stale tracked files → false",
                !AntigravityQuota.WorkedRecently(checkNow, tempApp, tempCli));

            File.SetLastWriteTimeUtc(wal, recent);
            Check("antigravity activity: recent .db-wal → true",
                AntigravityQuota.WorkedRecently(checkNow, tempApp, tempCli));

            File.SetLastWriteTimeUtc(wal, stale);
            File.SetLastWriteTimeUtc(jetbox, recent);
            Check("antigravity activity: recent jetbox_summaries_proto.pb → true",
                AntigravityQuota.WorkedRecently(checkNow, tempApp, tempCli));

            File.SetLastWriteTimeUtc(jetbox, checkNow.AddHours(1).UtcDateTime);
            Check("antigravity activity: far-future mtime → false",
                !AntigravityQuota.WorkedRecently(checkNow, tempApp, tempCli));

            var daemonDir = Path.Combine(tempApp, "daemon");
            Directory.CreateDirectory(daemonDir);
            File.WriteAllText(Path.Combine(daemonDir, "hub_bad.json"), "[]");
            Check("antigravity hub: malformed hub json does not throw and returns false",
                !AntigravityQuota.HubExists(tempApp) && AntigravityQuota.Read(home: tempApp, allowCli: false) is null);
        }
        finally
        {
            try { Directory.Delete(tempRoot, true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        var week = DockPillsMath.Window(parsed?.Week, TimeSpan.FromDays(7), now);
        Check("window: used is what is not left", week.Used is > 0.014 and < 0.015, week.Used);
        Check("window: time gone from the reset and the length (6.53 of 7 days left)", week.Elapsed is > 0.067 and < 0.068, week.Elapsed);
        var past = DockPillsMath.Window(parsed?.FiveHours, TimeSpan.FromHours(5), now);
        Check("window: past its reset → unused, time unknown", past.Used == 0 && past.Elapsed is null);
        Check("gone: half of five hours", DockPillsMath.Gone(now.AddHours(2.5), TimeSpan.FromHours(5), now) is > 0.499 and < 0.501);
        Check("value: rounded, never 100 % before it is", DockPillsMath.Value(0.014) == "1%" && DockPillsMath.Value(0.996) == "99%"
            && DockPillsMath.Value(1) == "100%" && DockPillsMath.Value(0) == "0%", DockPillsMath.Value(0.996));
        Check("value: unknown", DockPillsMath.Value(null) == "—");
        Check("level: below 50 % used is green",
            DockPillsMath.Level(0.14) == CacheLevel.Fresh && DockPillsMath.Level(Math.BitDecrement(0.5)) == CacheLevel.Fresh);
        Check("level: from 50 % to below 80 % used is amber",
            DockPillsMath.Level(0.5) == CacheLevel.Middle && DockPillsMath.Level(0.61) == CacheLevel.Middle
            && DockPillsMath.Level(Math.BitDecrement(0.8)) == CacheLevel.Middle);
        Check("level: 80 % used and above is red",
            DockPillsMath.Level(0.8) == CacheLevel.Soon && DockPillsMath.Level(1) == CacheLevel.Soon);

        var nowMs = now.ToUnixTimeMilliseconds();
        var codex = new CodexWeek(nowMs - 2 * 86_400_000L, nowMs + 5 * 86_400_000L, 36, 20);
        var claude = new WeeklyWindow(nowMs - 86_400_000, null, 29, 10, 0);
        var go = new OpenCodeGoMonitor.Window("월간", 12, false, now.AddDays(2));
        var goMonthDays = (go.ResetsAt!.Value - go.ResetsAt.Value.AddMonths(-1)).TotalDays;
        var goGone = 1 - 2 / goMonthDays;
        var pills = DockPillsMath.Build(parsed, codex, claude, go, now);
        Check("build: order, apps and Antigravity's tags", string.Join(",", pills.Select(p => p.Service + p.Tag)) == "Antigravity5h,Antigravity주,Codex,Claude,OpenCode",
            string.Join(",", pills.Select(p => p.Service + p.Tag)));
        Check("build: used percent as read", DockPillsMath.Value(pills[2].Used) == "36%" && DockPillsMath.Value(pills[3].Used) == "29%"
            && DockPillsMath.Value(pills[4].Used) == "12%", string.Join(",", pills.Select(p => DockPillsMath.Value(p.Used))));
        Check("build: time gone (Codex 2 of 7 days, Claude 1 of 7, OpenCode's month with 2 days left)",
            pills[2].Elapsed is > 0.285 and < 0.286 && pills[3].Elapsed is > 0.142 and < 0.143
            && goMonthDays is >= 28 and <= 31 && pills[4].Elapsed is { } goElapsed && Math.Abs(goElapsed - goGone) < 1e-9,
            string.Join(",", pills.Select(p => p.Elapsed?.ToString("0.000") ?? "-")));
        // Codex's mark in one colour for the theme (2026-12-05): the dark knot inked, its light rim dropped.
        using (var knot = new Bitmap(3, 1))
        {
            knot.SetPixel(0, 0, Color.FromArgb(255, 40, 42, 48));
            knot.SetPixel(1, 0, Color.FromArgb(120, 250, 250, 250));
            knot.SetPixel(2, 0, Color.FromArgb(128, 30, 30, 30));
            using var white = DockLogos.Monochrome(knot, Color.White);
            using var black = DockLogos.Monochrome(knot, Color.Black);
            Check("logo: Codex's knot white on dark, black on light, the rim dropped, edges keep their alpha",
                white.GetPixel(0, 0) == Color.FromArgb(255, 255, 255, 255) && white.GetPixel(1, 0).A == 0 && white.GetPixel(2, 0) == Color.FromArgb(128, 255, 255, 255)
                && black.GetPixel(0, 0) == Color.FromArgb(255, 0, 0, 0) && black.GetPixel(1, 0).A == 0,
                $"{white.GetPixel(0, 0)} {white.GetPixel(1, 0)} {white.GetPixel(2, 0)}");
        }

        // Each service switched on its own (2026-12-05): its pills leave, the others keep their order; the switches persist.
        var someOff = OverlaySettings.CreateDefault();
        someOff.SetDockPillShown(PillService.Codex, false);
        someOff.SetDockPillShown(PillService.Antigravity, false);
        someOff.SetDockPillShown(PillService.SilkCompute, false);
        var onlyOn = DockPillsMath.Shown(pills, someOff.DockPillShown);
        Check("switches: a service off takes all its pills, the rest stay in order",
            string.Join(",", onlyOn.Select(p => p.Service + p.Tag)) == "Claude,OpenCode", string.Join(",", onlyOn.Select(p => p.Service + p.Tag)));
        var reread = OverlaySettings.ParseJson(someOff.Serialize()).Settings;
        Check("switches: saved and read back, all on by default",
            !reread.DockPillsCodex && !reread.DockPillsAntigravity && !reread.DockPillsSilkCompute && reread.DockPillsClaude && reread.DockPillsOpenCode
            && OverlaySettings.ParseJson("""{"SettingsVersion":1}""").Settings is { DockPillsAntigravity: true, DockPillsCodex: true, DockPillsClaude: true, DockPillsOpenCode: true, DockPillsSilkCompute: true }
            && DockPillsMath.Shown(pills, _ => false).Length == 0);
        var running = DockPillsMath.Build((new LimitWindow(0.5, now.AddHours(2)), new LimitWindow(0.5, now.AddDays(3))), null, null, null, now);
        Check("build: the five-hour pill has no time bar, the weekly one has", running[0].Elapsed is null && running[0].Used == 0.5 && running[1].Elapsed is > 0.57 and < 0.58);
        var over = DockPillsMath.Build(null, codex with { ResetMs = nowMs - 1 }, null, go with { ResetsAt = now.AddMinutes(-1) }, now);
        Check("build: a week past its reset is unused again", over[2].Used == 0 && over[4].Used == 0 && over[2].Elapsed is null);
        Check("build: nothing known → dashes", over[0].Used is null && over[1].Used is null && over[3].Used is null);
        Check("key: the time bar moving a percent redraws", DockPillsMath.Key(pills, _ => true)
            != DockPillsMath.Key(pills.Select(p => p with { Elapsed = p.Elapsed + 0.011 }), _ => true));
        Check("key: crossing a usage threshold redraws even when the displayed percent is unchanged",
            new[] { 0.5, 0.8 }.All(threshold =>
                DockPillsMath.Value(Math.BitDecrement(threshold)) == DockPillsMath.Value(threshold)
                && DockPillsMath.Key([pills[1] with { Used = Math.BitDecrement(threshold) }], _ => true)
                    != DockPillsMath.Key([pills[1] with { Used = threshold }], _ => true)));

        LimitPill[] states =
        [
            pills[0] with { Used = 0.01, Elapsed = null },
            pills[1] with { Used = 0.61, Elapsed = 0.75 },
            pills[2] with { Used = 0.8, Elapsed = 0.95 },
            pills[3] with { Used = null, Elapsed = null },
            pills[4] with { Used = 0, Elapsed = 0 }
        ];
        using var icon = new Bitmap(55, 55);
        using (var g = Graphics.FromImage(icon)) g.Clear(Color.Magenta);
        Bitmap Logo(PillService service, int size) => icon;
        var dark = OverlayThemePalette.For(OverlayThemeKind.Dark);
        var light = OverlayThemePalette.For(OverlayThemeKind.Light);
        using var fallbackDpi = DockPillsMath.Render(states, 0, dark, Logo);
        Check("render: zero dpi falls back to 96", fallbackDpi.Size == new Size(495, 28) && DockPillsMath.LogoSize(0) == 22);

        foreach (var (palette, green, amber, red, track, divider, timeTrack) in new[]
        {
            (dark, Color.FromArgb(46, 174, 108), Color.FromArgb(218, 146, 24), Color.FromArgb(232, 72, 64), Color.FromArgb(50, 53, 62), 62, 56),
            (light, Color.FromArgb(66, 198, 126), Color.FromArgb(242, 168, 34), Color.FromArgb(242, 100, 92), Color.FromArgb(252, 255, 255, 255), 52, 46)
        })
        {
            using var small = DockPillsMath.Render(states, 96, palette, Logo);
            using var big = DockPillsMath.Render(states, 240, palette, Logo);
            var theme = palette == dark ? "dark" : "light";
            // GDI+ can lose one RGB step when round-tripping the translucent white track.
            bool IsTrack(Color pixel) => pixel.A == track.A && Math.Abs(pixel.R - track.R) <= 1
                && Math.Abs(pixel.G - track.G) <= 1 && Math.Abs(pixel.B - track.B) <= 1;
            Check($"render {theme}: exact 27.5 dip bitmap height under 32 dip",
                small.Height == 28 && big.Height == 69, $"{small.Height}/{big.Height}");
            Check($"render {theme}: widths scale with dpi and the first two pills share a logo",
                small.Width == 495 && big.Width == 1238, $"{small.Width}/{big.Width}");
            Check($"render {theme}: centred 22 dip logo outside, inner gap empty, service divider present",
                big.GetPixel(27, 28).ToArgb() == Color.Magenta.ToArgb()
                && big.GetPixel(54, 28).A > 128 && big.GetPixel(55, 28).A == 0
                && big.GetPixel(27, 2).ToArgb() == Color.Magenta.ToArgb() && big.GetPixel(27, 54).ToArgb() == Color.Magenta.ToArgb()
                && big.GetPixel(238, 28).A == 0
                && big.GetPixel(428, 28).A == divider && big.GetPixel(428, 3).A == 0 && big.GetPixel(428, 62).A == 0);
            Check($"render {theme}: low-fill corners stay transparent",
                big.GetPixel(70, 0).A == 0 && big.GetPixel(229, 0).A == 0
                && big.GetPixel(70, 55).A == 0 && big.GetPixel(229, 55).A == 0);
            Check($"render {theme}: bottom row stays transparent at both dpis",
                Enumerable.Range(0, big.Width).All(x => big.GetPixel(x, big.Height - 1).A == 0)
                && Enumerable.Range(0, small.Width).All(x => small.GetPixel(x, small.Height - 1).A == 0));
            Check($"render {theme}: vivid usage colours and minimum low-percent fill",
                big.GetPixel(74, 28).ToArgb() == green.ToArgb() && IsTrack(big.GetPixel(80, 28))
                && big.GetPixel(255, 28).ToArgb() == amber.ToArgb() && big.GetPixel(535, 28).ToArgb() == red.ToArgb(),
                new[] { big.GetPixel(74, 28), big.GetPixel(80, 28), big.GetPixel(255, 28), big.GetPixel(535, 28) }.Select(color => color.Name));
            Check($"render {theme}: unknown pill has the specified near-opaque track",
                IsTrack(big.GetPixel(815, 28)), big.GetPixel(815, 28).Name);
            Check($"render {theme}: 5h and unknown omit bars, zero elapsed has only the time track",
                big.GetPixel(150, 64).A == 0 && big.GetPixel(880, 64).A == 0
                && big.GetPixel(1100, 64).A == timeTrack && big.GetPixel(1210, 64).A == timeTrack);

            // Sample the middle of the second pill and its bar, excluding the logo and divider.
            (int First, int Last) Span(int row, int alpha)
            {
                var pixels = Enumerable.Range(244, 162).Where(x => big.GetPixel(x, row).A >= alpha);
                return (pixels.DefaultIfEmpty(-1).First(), pixels.DefaultIfEmpty(-1).Last());
            }
            var pill = Span(28, 40);
            var bar = Span(64, timeTrack / 2);
            Check($"render {theme}: time bar and pill span the same 160 px with the logo outside",
                pill == (245, 404) && bar == pill,
                $"pill {pill.First}-{pill.Last}, bar {bar.First}-{bar.Last}");
            Check($"render {theme}: elapsed fill and track use the slim bar",
                big.GetPixel(265, 64).A > timeTrack && big.GetPixel(385, 64).A == timeTrack && big.GetPixel(385, 59).A == 0);

            var earlyWeek = pills[1] with { Used = 0.14, Elapsed = 0.055 };
            using var early = DockPillsMath.Render([earlyWeek], 240, palette, Logo);
            using var late = DockPillsMath.Render([earlyWeek with { Elapsed = 0.75 }], 240, palette, Logo);
            Check($"render {theme}: elapsed changes the time bar while 14 % used stays green",
                early.GetPixel(81, 28).ToArgb() == green.ToArgb() && late.GetPixel(81, 28).ToArgb() == green.ToArgb()
                && early.GetPixel(115, 64).A == timeTrack && late.GetPixel(115, 64).A > timeTrack);
        }

        LimitPill[] longNames = [states[0] with { Name = "Antigravity fallback" }, states[1] with { Name = "Joined name does not occupy space" }];
        using var named = DockPillsMath.Render(longNames, 240, dark, NoLogo);
        using var marked = DockPillsMath.Render(longNames, 240, dark, Logo);
        using var shortJoinedName = DockPillsMath.Render([longNames[0], states[1]], 240, dark, NoLogo);
        using var longTag = DockPillsMath.Render([longNames[0] with { Tag = "긴 태그가 들어가는 경우" }, longNames[1]], 240, dark, NoLogo);
        Check("render: missing logo expands the lead once per service",
            named.Width > marked.Width && named.Width == shortJoinedName.Width
            && Enumerable.Range(0, 40).Any(x => Enumerable.Range(0, named.Height).Any(y => named.GetPixel(x, y).A > 0)));
        var secondPillRight = longTag.Width - 1;
        var secondPillLeft = Enumerable.Range(0, secondPillRight).Reverse().First(x => longTag.GetPixel(x, 28).A == 0) + 1;
        Check("render: widest tag expands both pills",
            secondPillRight - secondPillLeft + 1 > 160 && Math.Abs(longTag.Width - named.Width - 2 * (secondPillRight - secondPillLeft + 1 - 160)) <= 2);

        // Display scale changed (Parsec drops 4K 250 % to FHD 150 %): the dock keeps its window, so the quick refresh must
        // read the dpi again, and the pills window must keep the size it was given instead of WinForms' scaled guess.
        using (var stand = new Form { ShowInTaskbar = false, StartPosition = FormStartPosition.Manual, Location = new Point(-3000, -3000) })
        using (var pillsForm = new DockPillsForm())
        using (var tiny = new Bitmap(100, 20))
        {
            stand.Show();
            var refreshed = PowerToysDock.Refresh(new PowerToysDock.Found(stand.Handle, Rectangle.Empty, 1));
            Check("dock refresh: reads the dpi again", refreshed is { } r && r.Dpi == PowerToysDock.Native.GetDpiForWindow(stand.Handle) && r.Dpi >= 96,
                refreshed?.Dpi);
            pillsForm.Present(tiny, new Point(-3000, -2000), stand.Handle);
            var suggested = System.Runtime.InteropServices.Marshal.AllocHGlobal(16);
            try
            {
                System.Runtime.InteropServices.Marshal.StructureToPtr(new PowerToysDock.Native.Rect { Left = -3000, Top = -2000, Right = -2700, Bottom = -1700 }, suggested, false);
                SendMessage(pillsForm.Handle, 0x02E0, (IntPtr)((96 << 16) | 96), suggested);
            }
            finally { System.Runtime.InteropServices.Marshal.FreeHGlobal(suggested); }
            PowerToysDock.Native.GetWindowRect(pillsForm.Handle, out var kept);
            Check("pills window: a dpi change message keeps the drawn size", kept.Right - kept.Left == 100 && kept.Bottom - kept.Top == 20,
                $"{kept.Right - kept.Left}x{kept.Bottom - kept.Top}");
            pillsForm.HideNow();
        }

        // Silk Compute balance parsing, formatting, HTTP status & 429 backoff, key discovery, pill layout, and vector logo.
        const string silkJson = """{"object":"balance","currency":"usd","balance":9.99109,"plan":{"remaining":7.933496,"resets_at":"2027-01-14T14:57:13.000Z"}}""";
        var silkReading = SilkComputeMonitor.Parse(silkJson);
        Check("silk parse: balance, currency, and optional plan fields",
            silkReading is { Currency: "usd" }
            && Math.Abs(silkReading.Balance - 9.99109) < 1e-9
            && silkReading.PlanRemaining is { } pr && Math.Abs(pr - 7.933496) < 1e-9
            && silkReading.PlanResetsAt == new DateTimeOffset(2027, 1, 14, 14, 57, 13, TimeSpan.Zero),
            silkReading);
        var silkNoPlan = SilkComputeMonitor.Parse("""{"balance":12.5,"plan":null}""");
        Check("silk parse: null/omitted plan and default usd currency",
            silkNoPlan is { Balance: 12.5, Currency: "usd", PlanRemaining: null, PlanResetsAt: null });
        Check("silk parse: rejects missing, non-numeric, or malformed JSON",
            SilkComputeMonitor.Parse("""{"currency":"usd"}""") is null
            && SilkComputeMonitor.Parse("""{"balance":"9.99"}""") is null
            && SilkComputeMonitor.Parse("""{"balance":null}""") is null
            && SilkComputeMonitor.Parse("[]") is null
            && SilkComputeMonitor.Parse("{not json") is null);

        Check("silk format: null and non-finite become dash",
            SilkComputeMonitor.FormatBalance(null) == "—"
            && SilkComputeMonitor.FormatBalance(double.NaN) == "—"
            && SilkComputeMonitor.FormatBalance(double.PositiveInfinity) == "—"
            && SilkComputeMonitor.FormatBalance(double.NegativeInfinity) == "—");
        Check("silk format: under 1000 uses 2 decimals, 1000+ uses whole dollars (half-away-from-zero)",
            SilkComputeMonitor.FormatBalance(9.99109) == "$9.99"
            && SilkComputeMonitor.FormatBalance(0) == "$0.00"
            && SilkComputeMonitor.FormatBalance(-0.0) == "$0.00"
            && SilkComputeMonitor.FormatBalance(-0.001) == "$0.00"
            && SilkComputeMonitor.FormatBalance(-0.005) == "-$0.01"
            && SilkComputeMonitor.FormatBalance(1.125) == "$1.13"
            && SilkComputeMonitor.FormatBalance(125.4) == "$125.40"
            && SilkComputeMonitor.FormatBalance(-0.12) == "-$0.12"
            && SilkComputeMonitor.FormatBalance(999.994) == "$999.99"
            && SilkComputeMonitor.FormatBalance(999.995) == "$1000"
            && SilkComputeMonitor.FormatBalance(-999.995) == "-$1000"
            && SilkComputeMonitor.FormatBalance(1000) == "$1000"
            && SilkComputeMonitor.FormatBalance(1234.5) == "$1235"
            && SilkComputeMonitor.FormatBalance(1234.6) == "$1235"
            && SilkComputeMonitor.FormatBalance(-1234.6) == "-$1235",
            string.Join(" ", new double?[] { 9.99109, 1.125, 999.995, -0.001, -0.005, 1234.5 }.Select(SilkComputeMonitor.FormatBalance)));

        Check("silk key validation: length 10..500 and rejects whitespace/newlines/quotes/backslashes",
            SilkComputeMonitor.LooksLikeKey("sk_live_1234567890")
            && !SilkComputeMonitor.LooksLikeKey("short_key")
            && !SilkComputeMonitor.LooksLikeKey(new string('x', 501))
            && !SilkComputeMonitor.LooksLikeKey("sk_live_1234 56789")
            && !SilkComputeMonitor.LooksLikeKey("sk_live_1234\n56789")
            && !SilkComputeMonitor.LooksLikeKey("sk_live_\"123456789\"")
            && !SilkComputeMonitor.LooksLikeKey("sk_live_'123456789'")
            && !SilkComputeMonitor.LooksLikeKey(@"sk_live_\123456789"));

        var silkTemp = Path.Combine(Path.GetTempPath(), "TokenOverlay-silk-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(silkTemp);
        try
        {
            var manualPath = Path.Combine(silkTemp, "silk-compute-key.dpapi");
            var ocDir = Path.Combine(silkTemp, "opencode-config");
            var authPath = Path.Combine(silkTemp, "auth.json");
            Directory.CreateDirectory(ocDir);

            using (var mon = new SilkComputeMonitor(manualPath, ocDir, authPath, _ => null))
            {
                Check("silk http: no key means HasKey false and no balance", !mon.HasKey && !mon.HasManualKey && mon.Balance is null);
                mon.ApplyResponse(System.Net.HttpStatusCode.OK, silkJson, null, now, SilkComputeMonitor.KeySource.OpenCodeConfig);
                var (line1, line2) = SilkComputeMonitor.MenuStatusLines(mon.Current);
                Check("silk http: 200 populates balance, plan, and Korean menu lines",
                    mon.Balance is { } b && Math.Abs(b - 9.99109) < 1e-9
                    && mon.Current.Problem is null
                    && line1 == "크레딧 $9.99 · 09:00 조회 (OpenCode 설정)"
                    && line2 == "플랜 잔액 $7.93 · 01/14 초기화",
                    $"{line1} | {line2}");

                mon.ApplyResponse(System.Net.HttpStatusCode.TooManyRequests, null, null, now);
                Check("silk http: 429 defaults to 300s backoff and preserves balance",
                    mon.Balance is not null && mon.Current.Problem == "요청 제한 (HTTP 429)"
                    && mon.NextAllowed == now + TimeSpan.FromSeconds(300));
                mon.ApplyResponse(System.Net.HttpStatusCode.TooManyRequests, null,
                    new System.Net.Http.Headers.RetryConditionHeaderValue(TimeSpan.FromSeconds(10)), now);
                Check("silk http: 429 clamps short Retry-After to 60s",
                    mon.NextAllowed == now + TimeSpan.FromSeconds(60));
                mon.ApplyResponse(System.Net.HttpStatusCode.TooManyRequests, null,
                    new System.Net.Http.Headers.RetryConditionHeaderValue(TimeSpan.FromSeconds(3600)), now);
                Check("silk http: 429 clamps long Retry-After to 900s",
                    mon.NextAllowed == now + TimeSpan.FromSeconds(900));
                mon.ApplyResponse(System.Net.HttpStatusCode.TooManyRequests, null,
                    new System.Net.Http.Headers.RetryConditionHeaderValue(now.AddSeconds(120)), now);
                Check("silk http: 429 honors HTTP-date Retry-After",
                    mon.NextAllowed == now + TimeSpan.FromSeconds(120));

                mon.ApplyResponse(System.Net.HttpStatusCode.BadGateway, null, null, now);
                Check("silk http: other non-2xx preserves balance with HTTP status note",
                    mon.Balance is not null && mon.Current.Problem == "조회 실패 (HTTP 502)");
                mon.ApplyResponse(System.Net.HttpStatusCode.OK, """{"balance":"oops"}""", null, now);
                Check("silk http: 2xx parse failure preserves balance with shape note",
                    mon.Balance is not null && mon.Current.Problem == "응답 형식이 달라짐");
                mon.ApplyNetworkFailure(now);
                Check("silk http: network failure preserves balance with KST time",
                    mon.Balance is not null && mon.Current.Problem == "조회 실패 09:00");

                mon.ApplyResponse(System.Net.HttpStatusCode.Unauthorized, null, null, now);
                Check("silk http: 401 clears cached balance", mon.Balance is null && mon.Current.Problem == "키가 맞지 않음");
                mon.ApplyResponse(System.Net.HttpStatusCode.OK, silkJson, null, now);
                mon.ApplyResponse(System.Net.HttpStatusCode.Forbidden, null, null, now);
                Check("silk http: 403 clears cached balance", mon.Balance is null && mon.Current.Problem == "키가 맞지 않음");
            }

            // Key resolution priority: manual DPAPI > opencode.json > opencode.jsonc > auth.json, plus {env:VAR} expansion.
            File.WriteAllText(authPath, """{"SilkCompute":{"token":"sk_auth_token_123456"}}""");
            Check("silk key: auth.json fallback (token/key/apiKey)",
                SilkComputeMonitor.ReadOpenCodeAuthKey(authPath) == "sk_auth_token_123456"
                && SilkComputeMonitor.ParseOpenCodeAuthKey("""{"silkcompute":{"key":"sk_auth_key_12345678"}}""") == "sk_auth_key_12345678"
                && SilkComputeMonitor.ParseOpenCodeAuthKey("""{"silkcompute":{"apiKey":"sk_auth_api_12345678"}}""") == "sk_auth_api_12345678");

            var jsoncPath = Path.Combine(ocDir, "opencode.jsonc");
            File.WriteAllText(jsoncPath, """
                {
                  // Silk Compute via custom provider name and baseURL + env ref
                  "provider": {
                    "custom-silk": {
                      "options": {
                        "baseURL": "https://api.silkcompute.com/v1",
                        "apiKey": "{env:SILK_TEST_KEY}",
                      },
                    },
                  },
                }
                """);
            string? FakeEnv(string name) => name == "SILK_TEST_KEY" ? "sk_env_resolved_12345" : null;
            using (var monJsonc = new SilkComputeMonitor(manualPath, ocDir, authPath, FakeEnv))
            {
                var (resolvedKey, resolvedSource) = monJsonc.ResolveKey();
                Check("silk key: opencode.jsonc comments/trailing-comma + baseURL + {env:} beats auth.json",
                    resolvedKey == "sk_env_resolved_12345" && resolvedSource == SilkComputeMonitor.KeySource.OpenCodeConfig
                    && monJsonc.HasKey && !monJsonc.HasManualKey);
            }
            using (var monMissingEnv = new SilkComputeMonitor(manualPath, ocDir, authPath, _ => null))
            {
                var (resolvedKey, resolvedSource) = monMissingEnv.ResolveKey();
                Check("silk key: unset {env:} does not leak literal and falls back to auth.json",
                    resolvedKey == "sk_auth_token_123456" && resolvedSource == SilkComputeMonitor.KeySource.OpenCodeAuth);
            }

            var jsonPath = Path.Combine(ocDir, "opencode.json");
            File.WriteAllText(jsonPath, """{"provider":{"openai":{"options":{"apiKey":"sk_openai_only_123456"}}}}""");
            Check("silk key: opencode.json without silk key falls through to opencode.jsonc",
                SilkComputeMonitor.ReadOpenCodeConfigKey(ocDir, FakeEnv) == "sk_env_resolved_12345");

            File.WriteAllText(jsonPath, """{"provider":{"silkcompute":{"options":{"apiKey":"sk_oc_json_123456789"}}}}""");
            using (var monPriority = new SilkComputeMonitor(manualPath, ocDir, authPath, FakeEnv))
            {
                Check("silk key: opencode.json beats opencode.jsonc",
                    monPriority.ResolveKey() == ("sk_oc_json_123456789", SilkComputeMonitor.KeySource.OpenCodeConfig));
                var staleGen = monPriority.CurrentGeneration;
                var saved = monPriority.SaveManualKey("  sk_manual_dpapi_987654  ", refresh: false);
                // Stale in-flight 429 or 200 from before SaveManualKey must not overwrite new state or set backoff.
                monPriority.ApplyResponse(System.Net.HttpStatusCode.TooManyRequests, null,
                    new System.Net.Http.Headers.RetryConditionHeaderValue(TimeSpan.FromSeconds(600)), now,
                    expectedGeneration: staleGen);
                monPriority.ApplyResponse(System.Net.HttpStatusCode.OK, silkJson, null, now, expectedGeneration: staleGen);
                Check("silk key: stale generation response cannot overwrite state or set 429 backoff after SaveManualKey",
                    monPriority.Balance is null && monPriority.Current.Problem is null && monPriority.NextAllowed == default);
                Check("silk key: manual DPAPI save beats OpenCode config and reads back cleanly",
                    saved && monPriority.HasManualKey && monPriority.HasKey
                    && monPriority.ResolveKey() == ("sk_manual_dpapi_987654", SilkComputeMonitor.KeySource.Manual));
                monPriority.DeleteManualKey(refresh: false);
                Check("silk key: deleting manual DPAPI key falls back to OpenCode config",
                    !monPriority.HasManualKey && monPriority.HasKey
                    && monPriority.ResolveKey() == ("sk_oc_json_123456789", SilkComputeMonitor.KeySource.OpenCodeConfig));
            }
        }
        finally
        {
            try { Directory.Delete(silkTemp, true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        // DockPillsMath: Silk Compute pill inclusion, toggle, cache key, and rendering (no fill bar, no elapsed bar, value vs unknown brush).
        var withoutSilk = DockPillsMath.Build(parsed, codex, claude, go, now);
        var withSilkLoading = DockPillsMath.Build(parsed, codex, claude, go, now, silkBalance: null, silkConfigured: true);
        var withSilkValue = DockPillsMath.Build(parsed, codex, claude, go, now, silkBalance: 9.99109, silkConfigured: true);
        Check("silk pill: omitted when unconfigured, appended at end when configured or cached",
            withoutSilk.Length == 5
            && withSilkLoading.Length == 6 && withSilkLoading[5] is { Service: PillService.SilkCompute, Used: null, Elapsed: null, DisplayText: "—", IsUnknown: true }
            && withSilkValue.Length == 6 && withSilkValue[5] is { Service: PillService.SilkCompute, Used: null, Elapsed: null, DisplayText: "$9.99", IsUnknown: false });
        Check("silk pill: DockPillsSilkCompute toggle hides only Silk Compute",
            DockPillsMath.Shown(withSilkValue, s => s != PillService.SilkCompute).Length == 5
            && DockPillsMath.Shown(withSilkValue, s => s == PillService.SilkCompute).Length == 1);
        Check("silk pill: key changes when balance text changes",
            DockPillsMath.Key([withSilkLoading[5]], _ => true) != DockPillsMath.Key([withSilkValue[5]], _ => true)
            && DockPillsMath.Key([withSilkValue[5]], _ => true) != DockPillsMath.Key([withSilkValue[5] with { Text = "$9.98" }], _ => true));

        using (var silkLogo = DockLogos.RenderSilkComputeLogo(64))
        {
            var expectedOrange = Color.FromArgb(255, 228, 105, 37);
            var leftBody = silkLogo.GetPixel((int)Math.Round(150.0 / 1038 * 64), 32);
            var rightStem = silkLogo.GetPixel((int)Math.Round(830.0 / 1038 * 64), 32);
            var innerCutout = silkLogo.GetPixel((int)Math.Round(340.5 / 1038 * 64), 32);
            var topMargin = silkLogo.GetPixel(32, 3);
            Check("silk logo: vector bitmap renders #E46925 contour with transparent inner cutout and vertical centering",
                silkLogo.Size == new Size(64, 64)
                && leftBody.ToArgb() == expectedOrange.ToArgb()
                && rightStem.ToArgb() == expectedOrange.ToArgb()
                && innerCutout.A == 0
                && topMargin.A == 0
                && DockLogos.Get(PillService.SilkCompute, 22, dark: true) is { Width: 22, Height: 22 },
                $"left={leftBody.Name} stem={rightStem.Name} holeA={innerCutout.A} topA={topMargin.A}");
        }

        using (var silkKnownBmp = DockPillsMath.Render([withSilkValue[5]], 240, dark, (s, sz) => DockLogos.Get(s, sz, dark: true)))
        using (var silkUnknownBmp = DockPillsMath.Render([withSilkLoading[5]], 240, dark, (s, sz) => DockLogos.Get(s, sz, dark: true)))
        {
            var darkTrack = Color.FromArgb(50, 53, 62);
            var leftEdge = silkKnownBmp.GetPixel(74, 28);
            var noElapsedBar = Enumerable.Range(70, 160).All(x => silkKnownBmp.GetPixel(x, 64).A == 0);
            var knownMaxR = Enumerable.Range(90, 120).Max(x => Enumerable.Range(12, 32).Max(y => silkKnownBmp.GetPixel(x, y).R));
            var unknownMaxR = Enumerable.Range(90, 120).Max(x => Enumerable.Range(12, 32).Max(y => silkUnknownBmp.GetPixel(x, y).R));
            Check("silk render: plain track without fill or elapsed bar, valueBrush for balance and unknownBrush for dash",
                leftEdge.ToArgb() == darkTrack.ToArgb()
                && noElapsedBar
                && knownMaxR > 220
                && unknownMaxR is > 80 and < 180,
                $"edge={leftEdge.Name} noBar={noElapsedBar} knownR={knownMaxR} unknownR={unknownMaxR}");
        }

        return new { passed = results.Count(r => (bool)r.GetType().GetProperty("ok")!.GetValue(r)!), total = results.Count, results };
    }

    public static object Probe(string? pictures)
    {
        var clock = Stopwatch.StartNew();
        var quota = AntigravityQuota.Read();
        var quotaMs = clock.ElapsedMilliseconds;
        clock.Restart();
        var dock = PowerToysDock.Find();
        var findMs = clock.ElapsedMilliseconds;
        using var go = new OpenCodeGoMonitor(KeyFile.InAppData("opencode-go-key-2.dpapi"), "OpenCode Go 2", "opencode-go-2");
        go.Refresh();
        using var silk = new SilkComputeMonitor();
        silk.Refresh();
        // Claude's and Codex's weeks are kept by the running overlay (their readers save state files), so the probe uses
        // fixed example numbers for those two instead of starting second readers here.
        var nowMs = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        const long day = 86_400_000;
        var pills = DockPillsMath.Build(quota, new CodexWeek(nowMs - 2 * day, nowMs + 5 * day, 36, 0),
            new WeeklyWindow(nowMs - day, null, 29, 0, 0), go.Month, DateTimeOffset.UtcNow,
            silk.Balance, silk.HasKey || silk.Balance is not null);
        if (pictures is not null) Draw(pills, dock?.Dpi ?? 240, dock?.Bounds.Height ?? 95, pictures);
        return new
        {
            antigravity = quota is null ? null : new { five = quota.Value.FiveHours?.Left, week = quota.Value.Week?.Left },
            quotaMs,
            dock = dock is null ? null : new { dock.Value.Bounds.Width, dock.Value.Bounds.Height, dock.Value.Dpi, findMs },
            logos = new[] { PillService.Antigravity, PillService.Codex, PillService.Claude, PillService.OpenCode, PillService.SilkCompute }
                .Select(s => new { service = s.ToString(), found = s == PillService.SilkCompute || DockLogos.Find(s) is not null }).ToArray(),
            pills = pills.Select(p => new { service = p.Service.ToString(), p.Tag, value = p.DisplayText, gone = p.Elapsed is { } e ? Math.Round(e * 100) : (double?)null }).ToArray()
        };
    }

    // --dock-pills-draft <folder>: sample numbers only (nothing read or asked), all services on above, then Codex and
    // Claude switched off below, at 240 dpi in both themes (the per-service switches' draft, 2026-12-05).
    public static object Draft(string folder)
    {
        var now = DateTimeOffset.UtcNow;
        var nowMs = now.ToUnixTimeMilliseconds();
        const long day = 86_400_000;
        var all = DockPillsMath.Build((new LimitWindow(0.7, now.AddHours(2)), new LimitWindow(0.48, now.AddDays(4))),
            new CodexWeek(nowMs - 2 * day, nowMs + 5 * day, 36, 0), new WeeklyWindow(nowMs - day, null, 29, 0, 0),
            new OpenCodeGoMonitor.Window("월간", 96, false, now.AddDays(9)), now,
            silkBalance: 9.99109, silkConfigured: true);
        var some = DockPillsMath.Shown(all, service => service is not (PillService.Codex or PillService.Claude));
        Directory.CreateDirectory(folder);
        const int dockHeight = 95, margin = 30, split = 15;
        foreach (var (theme, bandColor, name) in new[]
        {
            (OverlayThemeKind.Dark, Color.FromArgb(32, 33, 36), "dark"),
            (OverlayThemeKind.Light, Color.FromArgb(238, 238, 240), "light")
        })
        {
            var palette = OverlayThemePalette.For(theme);
            using var top = DockPillsMath.Render(all, 240, palette, (service, size) => DockLogos.Get(service, size, theme == OverlayThemeKind.Dark));
            using var bottom = DockPillsMath.Render(some, 240, palette, (service, size) => DockLogos.Get(service, size, theme == OverlayThemeKind.Dark));
            using var picture = new Bitmap(top.Width + 2 * margin, dockHeight * 2 + split);
            using (var g = Graphics.FromImage(picture))
            {
                g.Clear(Color.FromArgb(120, 120, 124));
                using var band = new SolidBrush(bandColor);
                g.FillRectangle(band, 0, 0, picture.Width, dockHeight);
                g.FillRectangle(band, 0, dockHeight + split, picture.Width, dockHeight);
                g.DrawImageUnscaled(top, margin, (dockHeight - top.Height) / 2);
                g.DrawImageUnscaled(bottom, margin, dockHeight + split + (dockHeight - bottom.Height) / 2);
            }
            picture.Save(Path.Combine(folder, $"dock-pills-switch-{name}.png"), System.Drawing.Imaging.ImageFormat.Png);
        }
        return new { all = all.Length, some = some.Length };
    }

    // Both themes show the probe readings above and sample states below, on dock-coloured bands.
    private static void Draw(LimitPill[] pills, uint dpi, int dockHeight, string folder)
    {
        Directory.CreateDirectory(folder);
        LimitPill[] levels =
        [
            pills[0] with { Used = 0.30, Elapsed = null }, pills[1] with { Used = 0.52, Elapsed = 0.40 },
            pills[2] with { Used = 0.85, Elapsed = 0.40 }, pills[3] with { Used = null, Elapsed = null }, pills[4] with { Used = 0.12, Elapsed = 0.71 },
            .. (pills.Length > 5 ? new[] { pills[5] with { Text = "$9.99" } } : Array.Empty<LimitPill>())
        ];
        var scale = (dpi == 0 ? 96 : dpi) / 96.0;
        var margin = (int)Math.Round(12.0 * scale);
        var split = (int)Math.Round(6.0 * scale);
        foreach (var (theme, bandColor, name) in new[]
        {
            (OverlayThemeKind.Dark, Color.FromArgb(32, 33, 36), "dark"),
            (OverlayThemeKind.Light, Color.FromArgb(238, 238, 240), "light")
        })
        {
            var palette = OverlayThemePalette.For(theme);
            using var now = DockPillsMath.Render(pills, dpi, palette, (service, size) => DockLogos.Get(service, size, theme == OverlayThemeKind.Dark));
            using var sample = DockPillsMath.Render(levels, dpi, palette, (service, size) => DockLogos.Get(service, size, theme == OverlayThemeKind.Dark));
            using var picture = new Bitmap(Math.Max(now.Width, sample.Width) + 2 * margin, dockHeight * 2 + split);
            using (var g = Graphics.FromImage(picture))
            {
                g.Clear(Color.FromArgb(120, 120, 124));
                using var band = new SolidBrush(bandColor);
                g.FillRectangle(band, 0, 0, picture.Width, dockHeight);
                g.FillRectangle(band, 0, dockHeight + split, picture.Width, dockHeight);
                g.DrawImageUnscaled(now, margin, (dockHeight - now.Height) / 2);
                g.DrawImageUnscaled(sample, margin, dockHeight + split + (dockHeight - sample.Height) / 2);
            }
            picture.Save(Path.Combine(folder, $"dock-pills-{name}.png"), System.Drawing.Imaging.ImageFormat.Png);
        }
    }
}
