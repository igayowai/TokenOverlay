// SPDX-License-Identifier: LicenseRef-MITNC-1.0
// Copyright (c) 2026 igayowai — MIT + NO CLAUDE License (see LICENSE; upstream MIT notice in THIRD_PARTY_NOTICES.md)

namespace TokenOverlay;

internal static class AutoCapsuleChecks
{
    public static object Run(string directory)
    {
        Directory.CreateDirectory(directory);
        var checks = new List<string>();
        void Check(bool passed, string name) { if (!passed) throw new InvalidOperationException(name); checks.Add(name); }
        OverlayPresentation Data(bool longValues) => new(
            new OverlayMetric(DisplayField.Total,"직전","",longValues ? "999999.99M" : "2.68M",true),
            new OverlayMetric(DisplayField.ContextPercent,"⚡* TPS","",longValues ? "123456.78" : "21.36",true),
            [],0,false,null) { CompactMiddle = new OverlayMetric(DisplayField.Thread,"","",longValues ? "9999999.99초" : "890.93초",true) };
        var normal = Data(false); var large = Data(true);
        CodexWindowInfo Host(uint dpi, int width) => new(new IntPtr(1),new IntRect(0,0,width,1200),new IntRect(0,0,width,1200),null,
            new IntRect(0,0,width,1200),dpi,new WindowChromeMetrics(36,24,4,4,4));
        var cases = new List<object>();
        foreach(var dpi in new uint[] {96,120,144,192,216})
        foreach(var scale in new[] {75,100,130})
        {
            var smallSize = AutoCapsule.Measure(normal,dpi,scale);
            var bigSize = AutoCapsule.Measure(large,dpi,scale);
            Check(bigSize.Size.Width > smallSize.Size.Width,$"long values grow capsule at {dpi} DPI / {scale}%");
            var request = new OverlayLayoutRequest(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,ScalePercent:scale,Presentation:large);
            var layout = OverlayLayoutCalculator.Calculate(request);
            Check(layout.ScalePercent==scale && layout.CapsuleBounds.Width==bigSize.Size.Width,
                $"configured font scale retained with enough room at {dpi} DPI / {scale}%");
            // Narrower than the capsule at the set scale, wide enough for it at the smallest one (plus the 10-dip side gaps).
            var narrowWidth = (bigSize.Size.Width + AutoCapsule.Measure(large,dpi,ManualAttachmentRules.MinimumScalePercent).Size.Width) / 2
                + 2 * (int)Math.Round(10 * dpi / 96.0);
            var narrow = OverlayLayoutCalculator.Calculate(request with {HostWindow=Host(dpi,narrowWidth)});
            Check(narrow.State!=OverlayVisualState.HiddenForSpace && narrow.CollapsedDisplay==CollapsedDisplayMode.TwoFields
                && narrow.ScalePercent < scale && narrow.WindowBounds.Left >= 0 && narrow.WindowBounds.Right <= narrowWidth,
                $"narrow screen shrinks while retaining all metrics at {dpi} DPI / {scale}%");
            cases.Add(new {dpi,scale,Normal=smallSize.Size.Width,Long=bigSize.Size.Width,NarrowScale=narrow.ScalePercent});
        }
        var expanded = OverlayLayoutCalculator.Calculate(new(Host(96,1920),AnchorMode.InsideTopRight,true,10,false,Presentation:large));
        Check(expanded.State==OverlayVisualState.Expanded && expanded.PanelBounds.Width>=expanded.CapsuleBounds.Width,
            "expanded window contains wider adaptive capsule");
        foreach(var dpi in new uint[]{96,144,216})
        {
            using var form=new TokenStripForm();
            form.SetPresentation(large);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            var layout=OverlayLayoutCalculator.Calculate(new(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:large));
            form.ApplyLayout(layout);
            using var bitmap=new Bitmap(form.Width,form.Height);
            bitmap.SetResolution(dpi,dpi);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"long-{dpi}.png"));
        }
        // Lower-left note with a count: the count ends under the token count, the top row moves right only if needed.
        foreach(var running in new[]{false,true})
        foreach(var note in new[]{"캐시 만료 109.0k","압축됨 · 새로 저장"})
        {
            var twoLine=normal with {App=HostApp.Claude,Running=running,SubLine="모델 60.65 TPS",SubLineLeft=note,SubLineLeftAlert=true};
            var measured=AutoCapsule.Measure(twoLine,96,100);
            var m=OverlayRenderMetrics.Create(96,100);
            var lead=measured.Icon+measured.Gap+(measured.Dot>0?measured.Dot+m.CompactMetricGap:0);
            using var labelFont=AutoCapsule.LabelFont(96,100);
            using var valueFont=AutoCapsule.ValueFont(96,100);
            if(AutoCapsule.SplitNoteCount(note) is var (label,count))
                Check(measured.CountRight==lead+measured.Shift+measured.Primary
                    && AutoCapsule.Width(label,labelFont)+m.CompactMetricGap+AutoCapsule.Width(count,valueFont)+2<=measured.CountRight
                    && measured.CountRight+measured.Gap+AutoCapsule.SubLineWidth(twoLine.SubLine!,labelFont,valueFont,m.CompactMetricGap)
                        +2*m.HorizontalPadding<=measured.Size.Width,
                    $"note count sits under the token count and clears the model line (running {running})");
            else Check(measured is {CountRight:0,Shift:0},$"a note without a count keeps the top row in place (running {running})");
            using var form=new TokenStripForm();
            form.SetPresentation(twoLine);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(96,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:twoLine)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"note-{(running?"running":"idle")}-{(note.EndsWith('k')?"count":"plain")}.png"));
        }
        // Context ring: a module on top of the collapsed capsule above its right end; the capsule keeps its width.
        // Built the way the live capsule is: a finished Claude turn with its model rate and the cache note.
        try { if (System.Diagnostics.Process.GetProcessesByName("claude").Select(p => { try { return p.MainModule?.FileName; } catch { return null; } })
            .FirstOrDefault(f => f is not null) is { } claudeExe) AppIconCache.Remember(HostApp.Claude, claudeExe); } catch { }
        TokenSnapshot Live(double? fill) => new("x","x",0,0,0,0,0,0,0,default) { App=HostApp.Claude,
            Turn=new TurnStatistics("t",4_700_800,19_200,0,290,"완료",false,null) { ModelSeconds=251.2, ModelRequests=30 },
            CacheNote="캐시 60분 남음", CacheBar=new CacheBar(1,CacheLevel.Fresh), ContextFill=fill };
        var plainTwo = TurnPresentation.Create(Live(null));
        foreach(var dpi in new uint[]{96,144})
        foreach(var fill in new[]{0.12,0.58,0.86,1.07})
        {
            var ringed=TurnPresentation.Create(Live(fill));
            var request=new OverlayLayoutRequest(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:ringed);
            var without=OverlayLayoutCalculator.Calculate(request with {Presentation=plainTwo});
            var with=OverlayLayoutCalculator.Calculate(request);
            var rise=with.WindowBounds.Height-without.WindowBounds.Height;
            Check(without.RingBounds.IsEmpty && with.CapsuleBounds.Width==without.CapsuleBounds.Width && rise>0
                && with.WindowBounds.Top==without.WindowBounds.Top && with.WindowBounds.Width==without.WindowBounds.Width
                && with.RingBounds.Top==0 && with.RingBounds.Bottom<with.CapsuleBounds.Top && with.RingBounds.Right==with.CapsuleBounds.Right
                && with.CapsuleBounds.Top-with.RingBounds.Bottom<=OverlayRenderMetrics.Create(dpi,with.ScalePercent).MetricGap,
                $"context ring stands on the capsule's right end, flush with its right edge; at the top right the ring takes the capsule's place and the capsule steps down ({dpi} DPI, {fill:0%})");
            using var form=new TokenStripForm();
            _=form.Handle; // as on screen: the window exists before the layout arrives
            form.SetPresentation(ringed);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(with);
            var ringMid=with.RingBounds.X+with.RingBounds.Width/2;
            using(var probe=Graphics.FromHwnd(IntPtr.Zero))
                Check(form.Region is {} shape && shape.IsVisible(ringMid,with.RingBounds.Bottom-2,probe) && shape.IsVisible(ringMid,with.CapsuleBounds.Top-1,probe)
                    && shape.IsVisible(with.RingBounds.X+1,with.RingBounds.Bottom-1,probe) && shape.IsVisible(ringMid,with.RingBounds.Top+2,probe)
                    && !shape.IsVisible(with.RingBounds.X-3,with.RingBounds.Top+2,probe)
                    && shape.IsVisible(with.CapsuleBounds.Right-1,with.CapsuleBounds.Top+1,probe) && !shape.IsVisible(with.CapsuleBounds.Right,with.RingBounds.Bottom,probe)
                    && form.WindowShapeContains(ringMid,with.RingBounds.Top+2) && form.WindowShapeContains(ringMid,with.RingBounds.Bottom-2)
                    && !form.WindowShapeContains(with.RingBounds.X-3,with.RingBounds.Top+2),
                    $"window shape keeps the whole ring and its foot where it meets the capsule ({dpi} DPI, {fill:0%})");
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            // The window is cut to the capsule and the ring; show only that.
            using(var g=Graphics.FromImage(bitmap))
            for(var py=0;py<bitmap.Height;py++)
            for(var px=0;px<bitmap.Width;px++)
                if(form.Region is {} cut && !cut.IsVisible(px,py,g)) bitmap.SetPixel(px,py,Color.Transparent);
            bitmap.Save(Path.Combine(directory,$"ring-{dpi}-{fill*100:0}.png"));
        }
        // A short top row over wider rate lines (42만 8초 82.94 over 생성 534.44 and the cache bar): the capsule widens
        // for the lower lines, and the top row's "TPS" still ends where theirs do (the user's ask, 2026-11-12: "무조건 TPS
        // 글자에 3개 나란히 정렬 되어야지").
        foreach(var dpi in new uint[]{96,144})
        {
            var narrowTop=TurnPresentation.Create(Live(0.27) with { Turn=new TurnStatistics("t",420_000,663,0,8.0,"완료",false,null)
                { ModelSeconds=7.77, ModelRequests=1, PureSeconds=1.24 } });
            var layout=OverlayLayoutCalculator.Calculate(new(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:narrowTop));
            using var form=new TokenStripForm();
            form.SetPresentation(narrowTop);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(layout);
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"tps-column-{dpi}.png"));
            // Each text line inside the capsule (a run of rows with ink, taller than a divider): where its ink ends.
            var cap=layout.CapsuleBounds;
            bool Ink(int px,int py){var c=bitmap.GetPixel(px,py);return (c.R+c.G+c.B)/3<160;}
            var ends=new List<int>();
            int runTop=-1,runRight=0;
            for(var py=cap.Top+2;py<=cap.Bottom-2;py++)
            {
                var right=-1;
                for(var px=cap.Right-4;px>cap.Left+4;px--) if(Ink(px,py)){right=px;break;}
                if(right>=0){if(runTop<0)runTop=py;runRight=Math.Max(runRight,right);}
                else if(runTop>=0){if(py-runTop>=4)ends.Add(runRight);runTop=-1;runRight=0;}
            }
            Check(ends.Count==3 && ends.Max()-ends.Min()<=1,
                $"top row's TPS ends with the 모델 and 생성 lines' when they are wider ({dpi} DPI; line ends {string.Join(",",ends)})");
        }
        // Draft: the model and its context limit under the ring, the ring raised to make room (drawn for review).
        foreach(var (name,note) in new[]{("ring-note","Opus 5.5\n600K"),("ring-note-long",ContextUsage.Note("claude-sonnet-5-5",1_000_000)!)})
        {
            var noted=TurnPresentation.Create(Live(0.58)) with { RingNote=note };
            var layout=OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:noted));
            var disc=AutoCapsule.RingSize(144,layout.ScalePercent).Disc;
            Check(layout.RingBounds.Bottom<layout.CapsuleBounds.Top && layout.RingBounds.Right==layout.CapsuleBounds.Right
                && layout.RingBounds.Height==disc && layout.RingBounds.Width==disc && layout.RingNoteBounds.Right==layout.RingBounds.Left
                && layout.RingNoteBounds.Bottom==layout.RingBounds.Bottom && layout.RingNoteBounds.Top==layout.RingBounds.Top
                && layout.RingModuleBounds==new IntRect(layout.RingNoteBounds.X,layout.RingBounds.Y,layout.RingNoteBounds.Width+disc,disc)
                && layout.WindowBounds.Height==OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,
                    Presentation:noted with { RingNote=null })).WindowBounds.Height
                && OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,
                    Presentation:noted with { ContextFill=null })) is { RingModuleBounds.IsEmpty: true, RingNoteBounds.IsEmpty: true },
                $"ring note: one module with the ring, left of it and as tall as it, the ring and the window as without it; gone with the ring ({name})");
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(noted);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(layout);
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            using(var g=Graphics.FromImage(bitmap))
            for(var py=0;py<bitmap.Height;py++)
            for(var px=0;px<bitmap.Width;px++)
                if(form.Region is {} cut && !cut.IsVisible(px,py,g)) bitmap.SetPixel(px,py,Color.Transparent);
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // The ring's module with the divider where it meets the capsule, in both themes (drawn for review).
        foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
        {
            var noted=TurnPresentation.Create(Live(0.58)) with { RingNote="Opus 5.5\n600K" };
            var layout=OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:noted));
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(noted);
            form.ApplyTheme(OverlayThemePalette.For(kind));
            form.ApplyLayout(layout);
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            using(var g=Graphics.FromImage(bitmap))
            for(var py=0;py<bitmap.Height;py++)
            for(var px=0;px<bitmap.Width;px++)
                if(form.Region is {} cut && !cut.IsVisible(px,py,g)) bitmap.SetPixel(px,py,Color.Transparent);
            bitmap.Save(Path.Combine(directory,$"ring-divider-{(kind==OverlayThemeKind.Light?"light":"dark")}.png"));
        }
        // The CPU meter (a setting): Task Manager's tray icon at the left end of the ring's row, which then runs the
        // capsule's full width, so the overlay is one rounded rectangle (drawn for review).
        // A graphics card reading (fan percent, temperature).
        static GpuReading Gpu(int fan,int temp)=>new(fan,temp);
        static string? RunningOrOnPath(string name)
        {
            foreach(var p in System.Diagnostics.Process.GetProcessesByName(name))
                using(p) try { if(p.MainModule?.FileName is {} f && File.Exists(f)) return f; } catch(Exception e) when(e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
            return (Environment.GetEnvironmentVariable("PATH")??"").Split(';',StringSplitOptions.RemoveEmptyEntries)
                .Select(d=>Path.Combine(d.Trim(),name+".exe")).FirstOrDefault(p=>File.Exists(p) && !p.Contains("WindowsApps",StringComparison.OrdinalIgnoreCase));
        }
        static string? PythonOnPath()=>(Environment.GetEnvironmentVariable("PATH")??"").Split(';',StringSplitOptions.RemoveEmptyEntries)
            .Select(d=>Path.Combine(d.Trim(),"python.exe")).FirstOrDefault(p=>File.Exists(p) && !p.Contains("WindowsApps",StringComparison.OrdinalIgnoreCase));
        Bitmap Shot(TokenStripForm f)
        {
            var shot=new Bitmap(f.Width,f.Height);
            f.DrawToBitmap(shot,new Rectangle(0,0,f.Width,f.Height));
            using(var g=Graphics.FromImage(shot))
            for(var py=0;py<shot.Height;py++)
            for(var px=0;px<shot.Width;px++)
                if(f.Region is {} cut && !cut.IsVisible(px,py,g)) shot.SetPixel(px,py,Color.Transparent);
            return shot;
        }
        foreach(var dpi in new uint[]{96,144})
        {
            var noted=TurnPresentation.Create(Live(0.58)) with { RingNote="Opus 5.5\n600K" };
            var request=new OverlayLayoutRequest(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:noted);
            var off=OverlayLayoutCalculator.Calculate(request);
            var on=OverlayLayoutCalculator.Calculate(request with {Presentation=noted with {CpuMeter=true}});
            var bar=on.CpuBarBounds;
            var m=OverlayRenderMetrics.Create(dpi,on.ScalePercent);
            var (disc,margin)=AutoCapsule.RingSize(dpi,on.ScalePercent);
            var baseGap=Math.Max(2,m.MetricGap/2);
            var rowHeight=AutoCapsule.MeterRowHeight(disc,margin,dpi,on.ScalePercent,baseGap);
            var barGap=AutoCapsule.MeterBarGap(margin,dpi,on.ScalePercent);
            var extraRow=rowHeight-(disc+baseGap);
            // The CPU line over the meters' row (2026-11-09): the row and the capsule move down by it; at the host's top
            // right the window keeps its top (the host is taken as lower by the line too) and grows down.
            var line=on.TopLineBounds.Height;
            var ringY=on.RingModuleBounds.Top+(rowHeight-on.RingBounds.Height)/2;
            Check(off.TopLineBounds.IsEmpty && line>0 && on.TopLineBounds==new IntRect(on.CapsuleBounds.X,off.RingBounds.Y,on.CapsuleBounds.Width,line)
                && on.TopLineBounds.Bottom==on.RingModuleBounds.Top && line<on.RingBounds.Height
                && TokenStripForm.CapsuleWithRow(on).Top==on.TopLineBounds.Top,
                $"CPU line: two thin lines over the meters' row (2026-11-15), under the ring's height, inside the one rectangle ({dpi} DPI; {on.TopLineBounds})");
            Check(!off.FullTopRow && off.CpuBarBounds.IsEmpty && on.FullTopRow
                && on.RingModuleBounds==new IntRect(on.CapsuleBounds.X,on.TopLineBounds.Bottom,on.CapsuleBounds.Width,rowHeight)
                && on.RingModuleBounds.Bottom==on.CapsuleBounds.Top
                && on.RingBounds==off.RingBounds with {Y=ringY} && on.RingNoteBounds==off.RingNoteBounds with {Y=ringY}
                && on.CapsuleBounds==off.CapsuleBounds with {Y=off.CapsuleBounds.Y+line+extraRow}
                && on.WindowBounds==off.WindowBounds with {Height=off.WindowBounds.Height+line+extraRow}
                && bar.Width*8<=bar.Height*7+8 && bar.Width*2>=bar.Height && bar.Left>on.CapsuleBounds.Left
                && bar.Top>=on.RingModuleBounds.Top && bar.Bottom<on.RingModuleBounds.Bottom
                && on.RamBarBounds==bar with {X=bar.Right+barGap} && on.PageBarBounds==bar with {X=on.RamBarBounds.Right+barGap}
                && on.PageBarBounds.Right<on.RingNoteBounds.Left,
                $"Meters: the row runs the capsule's width with room for bottom spec captions, the ring centred vertically; CPU, memory and GPU bars at most 7 wide to 8 tall, barGap apart ({dpi} DPI; {bar} {on.RamBarBounds} {on.PageBarBounds} {on.RingNoteBounds} {on.CapsuleBounds})");
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(noted with {CpuMeter=true});
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(on);
            using(var probe=Graphics.FromHwnd(IntPtr.Zero))
                Check(form.Region is {} shape && shape.IsVisible(on.CapsuleBounds.X+1,on.RingModuleBounds.Top+m.CapsuleRadius+1,probe)
                    && shape.IsVisible(bar.Left,bar.Top,probe) && shape.IsVisible(on.CapsuleBounds.X+on.CapsuleBounds.Width/3,on.RingModuleBounds.Top+1,probe)
                    && !shape.IsVisible(on.CapsuleBounds.X,on.TopLineBounds.Top,probe) && !shape.IsVisible(on.CapsuleBounds.Right-1,on.CapsuleBounds.Bottom-1,probe)
                    && form.WindowShapeContains(on.CapsuleBounds.X+1,on.RingModuleBounds.Top+m.CapsuleRadius+1),
                    $"CPU meter: the window is one rounded rectangle over the row and the capsule ({dpi} DPI)");
            if(dpi!=144) continue;
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            foreach(var (cpu,ram,page) in new (double?,double?,GpuReading?)[]{(0.07,0.84,Gpu(30,35)),(0.43,0.62,Gpu(55,62)),(0.87,0.95,Gpu(100,87)),(null,null,null)})
            {
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetMeters(cpu,ram,page);
                using var shot=Shot(form);
                shot.Save(Path.Combine(directory,$"cpu-{(kind==OverlayThemeKind.Light?"light":"dark")}-{(cpu is double c?$"{c*100:0}":"none")}.png"));
            }
            // Each whole percent shows: 42% and 43% differ inside the bar.
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.SetMeters(0.42,0.5,Gpu(30,35));
            using var at42=Shot(form);
            form.SetMeters(0.43,0.5,Gpu(30,35));
            using var at43=Shot(form);
            var differs=false;
            for(var py=bar.Top;py<bar.Bottom && !differs;py++)
                // Near the bar's left edge, clear of the number in its middle.
                if(at42.GetPixel(bar.Left+bar.Width/8+2,py)!=at43.GetPixel(bar.Left+bar.Width/8+2,py)) differs=true;
            Check(differs && form.CpuFill==0.43,"CPU meter: one percent more fills a little more of the bar");
            // Draft pictures of the CPU line (2026-11-09), like the user's screen: ring 25%, Opus 5.5 500K.
            var drafted=TurnPresentation.Create(Live(0.25)) with { RingNote="Opus 5.5\n500K", CpuMeter=true };
            var draftLayout=OverlayLayoutCalculator.Calculate(request with {Presentation=drafted});
            form.SetPresentation(drafted);
            form.ApplyLayout(draftLayout);
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            // The program and its share first, so a long session name is what "…" cuts.
            // No "CPU 1위" ahead of it: the user knows what the line is (2026-11-09).
            // Python by its logo, from a python.exe on this PC's PATH (2026-11-10); "python-name" is the same line without it.
            // Who started it (2026-11-15): the app's own icon from a program running on this PC, ahead of the program;
            // "-word" pictures are the same lines where the app gives no icon.
            foreach(var (name,text,logo,app) in new[]{("claude","10% Claude 토큰 오버레이 · python",(string?)null,(string?)null),("app","3% KakaoTalk",null,null),
                ("long","37% Claude 사진 폴더 정리·중복 파일 찾기 · 새 이름 규칙 · dotnet",null,CpuTop.LogoFile("Claude")),("waiting",(string?)null,null,null),
                ("python","45% Claude C 판정 — 실측 기준·판정 도구 · python",null,CpuTop.LogoFile("Claude")),
                ("python-name","45% Claude C 판정 — 실측 기준·판정 도구 · python",null,null),
                ("gpt","30% GPT python",PythonOnPath(),CpuTop.LogoFile("GPT")),("opencode","12% OpenCode node",null,CpuTop.LogoFile("OpenCode")),
                ("deepseek","20% DeepSeek python",PythonOnPath(),CpuTop.LogoFile("DeepSeek")),("antigravity","8% Antigravity · 앱",null,CpuTop.LogoFile("Antigravity")),
                ("gpt-word","30% GPT python",PythonOnPath(),null),
                ("gpt-thread","44% GPT 긴 문서 요약 · python",null,CpuTop.LogoFile("GPT"))})
            {
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetMeters(1.0,0.72,Gpu(30,35));
                form.SetTopLine(text,logo,app);
                using var shot=Shot(form);
                shot.Save(Path.Combine(directory,$"topline-{(kind==OverlayThemeKind.Light?"light":"dark")}-{name}.png"));
            }
            // Two lines (2026-11-15): the busiest group, then the next, each with its own icons.
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            foreach(var (name,rows) in new (string,CpuTop.TopRow[])[]{
                ("two",[new("44% GPT 긴 문서 요약 · python",null,CpuTop.LogoFile("GPT")),new("6% Claude 토큰 오버레이 · python",null,CpuTop.LogoFile("Claude"))]),
                ("two-app",[new("45% Claude C 판정 — 실측 기준·판정 도구 · python",null,CpuTop.LogoFile("Claude")),new("3% KakaoTalk",null,null)]),
                ("one",[new("45% Claude C 판정 — 실측 기준·판정 도구 · python",null,CpuTop.LogoFile("Claude"))]),
                ("app-itself",[new("5% Claude · 앱",null,CpuTop.LogoFile("Claude")),new("1% Claude 토큰 오버레이 · python",null,CpuTop.LogoFile("Claude"))]),
                // 2026-11-18: another app ran a Claude session's work; Claude's icon ahead of the name (the user's pick).
                ("session-badge",[new("48% OpenCode 빌드 확인 · python",null,CpuTop.LogoFile("OpenCode"),CpuTop.LogoFile("Claude")),
                    new("10% Claude 긴 문서 요약 · DiracLive",null,CpuTop.LogoFile("Claude"))]),
                ("session-badge-gpt",[new("30% GPT 빌드 확인 · python",null,CpuTop.LogoFile("GPT"),CpuTop.LogoFile("Claude")),
                    new("12% OpenCode 사진 폴더 정리·중복 파일 찾기 · 새 이름 규칙 · node",null,CpuTop.LogoFile("OpenCode"),CpuTop.LogoFile("Claude"))])})
            {
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetMeters(1.0,0.72,Gpu(30,35));
                form.SetTopLines(rows);
                using var shot=Shot(form);
                shot.Save(Path.Combine(directory,$"topline-{(kind==OverlayThemeKind.Light?"light":"dark")}-{name}.png"));
            }
            // Draft (2026-11-19, the user's "오버레이가 알려주기"): a Codex chat past 300k whose answer ended 2 minutes ago,
            // with no background work, shows "압축 좋음" in amber in place of the compaction point.
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            foreach(var (name,hinted) in new[]{
                ("before",TurnPresentation.Create(Live(0.63) with { App=HostApp.Codex, CacheNote="캐시히트 98.2%", CacheBar=null }) with { RingNote="6.2 Sol\n475K", CpuMeter=true }),
                ("hint",TurnPresentation.Create(Live(0.63) with { App=HostApp.Codex, CacheNote="캐시히트 98.2%", CacheBar=null }) with { RingNote="6.2 Sol\n압축 좋음", RingNoteAlert=true, CpuMeter=true }),
                // Draft (2026-11-19): Codex Fast and Ultrafast turns, one bolt and two before TPS.
                ("fast",TurnPresentation.Create(Live(0.63) with { App=HostApp.Codex, CacheNote="캐시히트 98.2%", CacheBar=null, Turn=Live(0.63).Turn! with { FastMode="on" } }) with { RingNote="6.2 Sol\n475K", CpuMeter=true }),
                ("ultra",TurnPresentation.Create(Live(0.63) with { App=HostApp.Codex, CacheNote="캐시히트 98.2%", CacheBar=null, Turn=Live(0.63).Turn! with { FastMode="ultra" } }) with { RingNote="6.2 Sol\n475K", CpuMeter=true })})
            {
                form.SetPresentation(hinted);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(request with {Presentation=hinted}));
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetMeters(0.25,0.54,Gpu(34,35));
                form.SetTopLines([new("13% GPT 빌드 확인 · python",null,CpuTop.LogoFile("GPT")),new("1% Claude 토큰 오버레이 · python",null,CpuTop.LogoFile("Claude"))]);
                using var shot=Shot(form);
                shot.Save(Path.Combine(directory,$"compact-{(kind==OverlayThemeKind.Light?"light":"dark")}-{name}.png"));
            }
            form.SetPresentation(drafted);
            form.ApplyLayout(draftLayout);
            form.SetTopLine(null);
            Check(CpuTop.HasLogo("python") && CpuTop.HasLogo("pythonw") && CpuTop.HasLogo("Python3.14") && !CpuTop.HasLogo("py")
                && !CpuTop.HasLogo("pythonista") && CpuTop.HasLogo("dotnet") && CpuTop.HasLogo("java") && CpuTop.HasLogo("javaw") && CpuTop.HasLogo("node")
                && !CpuTop.HasLogo("nodemon") && !CpuTop.HasLogo("cargo") && !CpuTop.HasLogo("KakaoTalk")
                && CpuTop.IsPython("python") && !CpuTop.IsPython("java"),
                "CPU line: python, pythonw, python3.14 and other languages' runtimes (java, node, dotnet …, 2026-11-18) go by their icon; other programs by name");
            // Draft pictures of the runtimes by their own icons, from the programs on this PC (2026-11-18).
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            foreach(var (name,launcherWord,text,exe) in new[]{("java","Claude","10% Claude java","java"),("node","GPT","12% GPT node","node"),
                ("dotnet","Claude","37% Claude dotnet","dotnet")})
            {
                var file=RunningOrOnPath(exe);
                if(file is null) { Console.WriteLine($"SKIP CPU line {name} draft: no {exe}.exe running or on PATH"); continue; }
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetMeters(1.0,0.72,Gpu(30,35));
                form.SetTopLines([new(text,file,CpuTop.LogoFile(launcherWord)),new("6% Claude 토큰 오버레이 · python",null,CpuTop.LogoFile("Claude"))]);
                using var shot=Shot(form);
                shot.Save(Path.Combine(directory,$"topline-{(kind==OverlayThemeKind.Light?"light":"dark")}-{name}.png"));
            }
            form.SetTopLine(null);
            var python=PythonOnPath();
            if(python is null) Console.WriteLine("SKIP CPU line logo: no python.exe on PATH");
            else
            {
                Bitmap Line(string? logo){ form.SetTopLine("45% python",logo); return Shot(form); }
                using var named=Line(null);
                using var logoed=Line(python);
                using var wrong=Line(Path.Combine(directory,"no-such-file.exe"));
                var area=draftLayout.TopLineBounds.ToRectangle();
                bool Same(Bitmap a,Bitmap b){ for(var y=area.Top;y<area.Bottom;y++) for(var x=area.Left;x<area.Right;x++) if(a.GetPixel(x,y)!=b.GetPixel(x,y)) return false; return true; }
                Check(!Same(named,logoed),"CPU line: python's own icon replaces its name");
                Check(Same(named,wrong),"CPU line: a file without an icon leaves the name");
                if(CpuTop.LogoFile("Claude") is not { } claudeFile) Console.WriteLine("SKIP CPU line app icon: no claude.exe running");
                else
                {
                    Bitmap Started(string? app){ form.SetTopLine("45% Claude python",python,app); return Shot(form); }
                    using var word=Started(null);
                    using var icon=Started(claudeFile);
                    using var none=Started(Path.Combine(directory,"no-such-file.exe"));
                    Check(!Same(word,icon) && Same(word,none),"CPU line: the starting app's own icon replaces its word; without one the word stays");
                    Bitmap Marked(string text,string? logo,string? badge){ form.SetTopLine(text,logo,claudeFile,badge); return Shot(form); }
                    using var plain=Marked("45% GPT 세션 · python",null,null);
                    using var marked=Marked("45% GPT 세션 · python",null,claudeFile);
                    using var missing=Marked("45% GPT 세션 · python",null,Path.Combine(directory,"no-such-file.exe"));
                    using var bare=Marked("45% GPT python",python,null);
                    using var bareMarked=Marked("45% GPT python",python,claudeFile);
                    Check(!Same(plain,marked) && Same(plain,missing) && Same(bare,bareMarked),
                        "CPU line: Claude's icon goes ahead of the session's name when asked; nothing without its icon or without a name");
                }
                form.SetTopLine(null);
            }
        }
        // The meter alone (context ring off or not known yet): the row with the meter only, still one rectangle.
        {
            var alone=plainTwo with {CpuMeter=true};
            var layout=OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:alone));
            Check(layout.FullTopRow && layout.RingBounds.IsEmpty && layout.RingNoteBounds.IsEmpty && !layout.PageBarBounds.IsEmpty
                && !OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:alone with {StatusText="확인 중…"})).PageBarBounds.IsEmpty
                && OverlayLayoutCalculator.Calculate(new(Host(144,1920),AnchorMode.InsideTopRight,true,10,false,Presentation:alone)).CpuBarBounds.IsEmpty,
                "CPU meter: shown alone when there is no ring, and on a waiting capsule too (user, 2026-11-18); not on the open panel");
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(alone);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Dark));
            form.ApplyLayout(layout);
            form.SetMeters(0.31,0.84,Gpu(30,35));
            using var shot=Shot(form);
            shot.Save(Path.Combine(directory,"cpu-alone-dark.png"));
        }
        // The CPU line's reading: groups by program, a process under a session's claude.exe counted for the session.
        {
            const string sid="1a2b3c4d-0000-4000-8000-000000000001";
            CpuTop.Proc P(int pid,int parent,string exe,long used,string? session=null,long created=10,string? paseoAgent=null)=>new(pid,parent,exe,created,used,session,paseoAgent);
            CpuTop.Proc[] Tree(long python,long chrome,long node)=>[
                P(100,4,"explorer.exe",1),
                P(200,100,"chrome.exe",chrome/4),P(201,200,"chrome.exe",chrome-chrome/4),
                P(300,100,"claude.exe",5),P(310,300,"claude.exe",0,sid),P(320,310,"cmd.exe",0),P(330,320,"python.exe",python),
                P(340,300,"claude.exe",1,""),P(350,340,"node.exe",node)];
            string? Title(string id)=>id==sid?"토큰 오버레이":null;
            var reused=new[]{P(100,4,"explorer.exe",0),P(500,100,"game.exe",5,created:50),P(600,500,"helper.exe",70,created:20)};
            // Seen 2026-11-09: python workers under `timeout`, whose shell had exited.
            var orphaned=new[]{P(700,8456,"timeout.exe",0),P(701,700,"timeout.exe",0),P(702,701,"python.exe",2),P(703,702,"python.exe",30),P(704,702,"python.exe",31)};
            Check(CpuTop.Line(Tree(50,40,20),1000,Title)=="5% Claude 토큰 오버레이 · python"
                && CpuTop.Line(Tree(20,40,10),1000,Title)=="4% chrome"
                && CpuTop.Line(Tree(20,40,60),1000,Title)=="6% Claude "+CpuTop.UnknownSession+" · node"
                && CpuTop.Line(Tree(50,40,20),1000,_=>null)=="5% Claude 1a2b3c4d · python"
                && CpuTop.Line(reused,1000,Title)=="7% helper" && CpuTop.Line(orphaned,1000,Title)=="6% python"
                && CpuTop.Line(Tree(0,0,0).Select(p=>p with {Used=-1}).ToArray(),1000,Title) is null && CpuTop.Line(Tree(50,40,20),0,Title) is null
                && CpuTop.SessionOf($"\"C:\\x\\claude.exe\" --output-format stream-json --resume {sid} --verbose")==sid
                && CpuTop.SessionOf("claude.exe --output-format stream-json --await-claim")==""
                && CpuTop.SessionOf("claude.exe --type=renderer --user-data-dir=x") is null,
                "CPU line: the heaviest program group, a session's own processes named by the session (or 이름 모름), a reused pid not taken for a parent");
            // 2026-11-15, the user: who started the busiest work, by its icon ("클로드 로고 + 파이썬 로고"), for GPT,
            // OpenCode, DeepSeek, Antigravity and the like too. The nearest app wins (Claude's session handing work to
            // codex: GPT, the session still named); an app's own processes show it alone; nothing for work of no app.
            {
                CpuTop.Proc[] Under(params (int Pid,int Parent,string Exe,long Used)[] chain)=>
                    [P(100,4,"explorer.exe",1),..chain.Select(c=>P(c.Pid,c.Parent,c.Exe,c.Used))];
                var gpt=Under((800,100,"ChatGPT.exe",2),(810,800,"codex.exe",1),(820,810,"cmd.exe",0),(830,820,"python.exe",90));
                var gptHelper=Under((800,100,"ChatGPT.exe",2),(810,800,"codex-code-mode-host.exe",70));
                var openCode=Under((800,100,"OpenCode.exe",2),(810,800,"opencode-cli.exe",3),(820,810,"node.exe",121));
                var deepSeek=Under((800,100,"DeepSeek Harness.exe",2),(810,800,"python.exe",200));
                var antigravity=Under((800,100,"Antigravity.exe",30),(810,800,"Antigravity.exe",50),(820,800,"language_server_windows_x64.exe",1));
                var app=Under((800,100,"claude.exe",30));
                var handed=Tree(5,4,2).Concat([P(360,310,"codex.exe",1),P(370,360,"python.exe",80)]).ToArray();
                var lines=new[]{CpuTop.Line(gpt,1000,Title),CpuTop.Line(gptHelper,1000,Title),CpuTop.Line(openCode,1000,Title),CpuTop.Line(deepSeek,1000,Title),
                    CpuTop.Line(antigravity,1000,Title),CpuTop.Line(app,1000,Title),CpuTop.Line(handed,1000,Title)};
                Check(lines.SequenceEqual(new[]{"9% GPT python","7% GPT · 앱","13% OpenCode node","20% DeepSeek python","8% Antigravity · 앱","3% Claude · 앱","9% GPT 토큰 오버레이 · python"})
                    && CpuTop.LauncherOf("CODEX.EXE")?.Word=="GPT" && CpuTop.LauncherOf("opencode-pty.exe")?.Word=="OpenCode" && CpuTop.LauncherOf("python.exe") is null
                    && CpuTop.LauncherWord("Claude") is not null && CpuTop.LauncherWord("Paseo")==CpuTop.PaseoLauncher && CpuTop.LauncherWord("python") is null
                    && CpuTop.IsShareWord("0%") && CpuTop.IsShareWord("15%") && CpuTop.IsShareWord("100%")
                    && !CpuTop.IsShareWord("") && !CpuTop.IsShareWord("%") && !CpuTop.IsShareWord("CPU") && !CpuTop.IsShareWord("15%x") && !CpuTop.IsShareWord("-5%"),
                    $"CPU line: leading share then launcher (Claude, GPT, OpenCode, DeepSeek, Antigravity, Paseo), name before trailing process ({string.Join(" | ",lines)})");
                // 2026-11-18, seen live: an OpenCode CLI a Claude session had started (its parent gone, the session's id in
                // its environment) ran python; Claude's icon goes ahead of the name then (the user's pick), never for
                // Claude's own work or a name that is no Claude session's.
                var handedOpenCode=new[]{P(100,4,"explorer.exe",1),P(900,8456,"opencode.exe",2,sid),P(910,900,"bash.exe",0),P(920,910,"python.exe",480)};
                bool Badge(CpuTop.Proc[] procs)=>CpuTop.Lines(procs,1000,Title,1)[0].ClaudeName;
                Check(CpuTop.Line(handedOpenCode,1000,Title)=="48% OpenCode 토큰 오버레이 · python" && Badge(handedOpenCode) && Badge(handed)
                    && !Badge(Tree(50,40,20)) && !Badge(gpt) && !Badge(openCode) && !Badge(app)
                    && !CpuTop.Lines(orphaned.Select(p=>p.Pid==700?p with {Session=sid}:p).ToArray(),1000,Title,1)[0].ClaudeName,
                    "CPU line: Claude's icon marks a Claude session's name when another app (OpenCode, GPT) ran the work, not Claude's own");
                // A session title starting with "python" sets Named=true so it is never mistaken for a runtime logo.
                var pythonTitleRow=CpuTop.Lines(Tree(50,40,20),1000,id=>id==sid?"python 리팩터링":null,1)[0];
                Check(pythonTitleRow.Text=="5% Claude python 리팩터링 · python" && pythonTitleRow.Named
                    && !CpuTop.Lines(gpt,1000,Title,1)[0].Named && !CpuTop.Lines(app,1000,Title,1)[0].Named,
                    "CPU line: Named marks session/agent/thread titles (even starting with python) so runtime logos stay off");
            }
            var reports=Directory.CreateTempSubdirectory("cputop-");
            try
            {
                File.WriteAllText(Path.Combine(reports.FullName,sid+".json"),$"{{\"v\":1,\"code\":9,\"sessionId\":\"{sid}\",\"pid\":340}}");
                var stale=Path.Combine(reports.FullName,"aaaaaaaa-0000-0000-0000-000000000000.json");
                File.WriteAllText(stale,"{\"v\":1,\"code\":9,\"sessionId\":\"aaaaaaaa-0000-0000-0000-000000000000\",\"pid\":350}");
                File.SetLastWriteTimeUtc(stale,DateTime.UtcNow.AddMinutes(-5));
                File.WriteAllText(Path.Combine(reports.FullName,"bbbbbbbb-0000-0000-0000-000000000000.json"),"{\"v\":1,\"code\":8,\"sessionId\":\"bbbbbbbb-0000-0000-0000-000000000000\"}");
                var pids=CpuTop.ReadSessionPids(reports.FullName,DateTimeOffset.Now);
                Check(pids.Count==1 && pids[340]==sid,"CPU line: a fresh session's process is named by its mod's report (build 9), a stale or older report is not");
            }
            finally { reports.Delete(true); }
            // Orphaned work (2026-11-10): its head is found, and its environment's session id names it.
            static byte[] Block(params string[] vars)=>System.Text.Encoding.Unicode.GetBytes(string.Concat(vars.Select(v=>v+"\0"))+"\0");
            var heads=CpuTop.Orphans(orphaned);
            var named=orphaned.Select(p=>p.Pid==700?p with {Session=sid}:p).ToArray();
            const string paseoIdA="aaaaaaaa-1111-4000-8000-00000000000a";
            Check(heads.Count==1 && heads[700]==704 && CpuTop.Orphans(Tree(50,40,20)).Count==0
                && CpuTop.Line(named,1000,Title)=="6% Claude 토큰 오버레이 · python"
                && CpuTop.FindSession(Block("PATH=C:\\x","CLAUDE_CODE_SESSION_ID="+sid,"OTHER=1"))==sid
                && CpuTop.FindSession(Block("CLAUDE_CODE_SESSION_ID="+sid))==sid
                && CpuTop.FindSession(Block("XCLAUDE_CODE_SESSION_ID="+sid))==null
                && CpuTop.FindSession(Block("CLAUDE_CODE_SESSION_ID=not-an-id-at-all-but-36-chars-long!!"))==null
                && CpuTop.FindSession(Block("PATH=C:\\x"))==null
                && CpuTop.FindPaseoAgent(Block("PATH=C:\\x","PASEO_AGENT_ID="+paseoIdA,"OTHER=1"))==paseoIdA
                && CpuTop.FindPaseoAgent(Block("XPASEO_AGENT_ID="+paseoIdA))==null
                && CpuTop.FindPaseoAgent(Block("CLAUDE_CODE_SESSION_ID="+sid))==null,
                "CPU line: work whose shell has exited is named by CLAUDE_CODE_SESSION_ID or PASEO_AGENT_ID in its environment, that variable alone");
            // 2026-11-15, the user: "세션이름은왜안뜨냐" for the Codex app's work; Codex's thread (CODEX_THREAD_ID) names it,
            // only for work GPT started outside a Claude session, and only that one variable is read.
            {
                const string thread="00000000-0000-7000-8000-00000000c0de";
                string? Thread(CpuTop.Proc p)=>p.Exe=="python.exe"?"코덱스 스레드":null;
                var codex=new[]{P(100,4,"explorer.exe",1),P(800,100,"ChatGPT.exe",2),P(810,800,"codex.exe",1),P(820,810,"pwsh.exe",0),P(830,820,"python.exe",90)};
                var seek=new[]{P(100,4,"explorer.exe",1),P(800,100,"DeepSeek Harness.exe",2),P(810,800,"python.exe",200)};
                var handedOver=Tree(5,4,2).Concat([P(360,310,"codex.exe",1),P(370,360,"python.exe",80)]).ToArray();
                var codexLines=new[]{CpuTop.Line(codex,1000,Title,out _,out _,Thread),CpuTop.Line(codex,1000,Title,out _,out _,_=>null),
                    CpuTop.Line(seek,1000,Title,out _,out _,Thread),CpuTop.Line(handedOver,1000,Title,out _,out _,Thread)};
                Check(codexLines.SequenceEqual(new[]{"9% GPT 코덱스 스레드 · python","9% GPT python","20% DeepSeek python","9% GPT 토큰 오버레이 · python"})
                    && CpuTop.FindCodexThread(Block("PATH=C:\\x","CODEX_THREAD_ID="+thread,"OTHER=1"))==thread
                    && CpuTop.FindCodexThread(Block("CLAUDE_CODE_SESSION_ID="+sid))==null
                    && CpuTop.FindSession(Block("CODEX_THREAD_ID="+thread))==null,
                    $"CPU line: Codex's work is named by its thread, GPT's alone, a Claude session's name first ({string.Join(" | ",codexLines)})");
                // The busiest two groups (2026-11-15), the busiest first; one when only one used the processor.
                var two=CpuTop.Lines(codex.Concat([P(900,100,"KakaoTalk.exe",30)]).ToArray(),1000,Title,2,Thread);
                var alone=CpuTop.Lines([P(100,4,"explorer.exe",0),P(900,100,"KakaoTalk.exe",30)],1000,Title,2,Thread);
                Check(two.Select(l=>l.Text).SequenceEqual(new[]{"9% GPT 코덱스 스레드 · python","3% KakaoTalk"}) && two[0].Heaviest==830 && two[0].Named && two[1].Launcher is null && !two[1].Named
                    && alone.Select(l=>l.Text).SequenceEqual(new[]{"3% KakaoTalk"}) && CpuTop.Lines(codex,0,Title).Count==0,
                    $"CPU lines: the busiest group and the next, each with its own launcher ({string.Join(" | ",two.Select(l=>l.Text))})");
            }
            // Paseo agent & sub-agent tracking: splits agents from Paseo UI/daemon, puts host icon before launcher,
            // puts sub-agent/session title BEFORE trailing child binary (so long binary names never hide the title).
            {
                const string idB="bbbbbbbb-2222-4000-8000-00000000000b";
                const string idC="cccccccc-3333-4000-8000-00000000000c";
                const string idD="dddddddd-4444-4000-8000-00000000000d";
                var infos=new Dictionary<string,CpuTop.PaseoAgentInfo>
                {
                    [paseoIdA]=new("Track 3·4·5 LOSO","antigravity"),
                    [idB]=new("Track 1·2 소형","antigravity"),
                    [idC]=new("리뷰 에이전트","codex"),
                    [idD]=new("버그 수정","claude"),
                };
                CpuTop.PaseoAgentInfo? Info(string id)=>infos.TryGetValue(id,out var v)?v:null;
                var paseoTree=new[]
                {
                    P(100,4,"explorer.exe",0),
                    P(110,100,"Paseo.exe",20),
                    P(111,110,"Paseo.exe",70),
                    P(112,110,"Paseo.exe",10),
                    P(200,112,"agy.exe",5,paseoAgent:paseoIdA),
                    P(201,200,"python.exe",130),
                    P(202,201,"python.exe",145),
                    P(300,112,"agy.exe",4,paseoAgent:idB),
                    P(301,300,"cmd.exe",0),
                    P(302,301,"python.exe",266),
                };
                var paseoRows=CpuTop.Lines(paseoTree,1000,Title,3,paseoAgentOf:Info);
                Check(paseoRows.Select(r=>r.Text).SequenceEqual(new[]{"28% Paseo Antigravity Track 3·4·5 LOSO · python","27% Paseo Antigravity Track 1·2 소형 · python","10% Paseo · 앱"})
                    && paseoRows[0].Host==CpuTop.PaseoLauncher && paseoRows[0].Launcher?.Word=="Antigravity" && paseoRows[0].Named && !paseoRows[0].ClaudeName
                    && paseoRows[1].Host==CpuTop.PaseoLauncher && paseoRows[1].Launcher?.Word=="Antigravity" && paseoRows[1].Named && !paseoRows[1].ClaudeName
                    && paseoRows[2].Host is null && paseoRows[2].Launcher==CpuTop.PaseoLauncher && !paseoRows[2].Named,
                    $"CPU line: Paseo splits its agents from its UI/daemon with Paseo host icon ({string.Join(" | ",paseoRows.Select(r=>r.Text))})");
                // Own binary busiest inside Paseo: shows agent title (not "· 앱"), or short id when unnamed.
                var busyAgy=new[]{P(100,4,"explorer.exe",0),P(110,100,"Paseo.exe",2),P(200,110,"agy.exe",120,paseoAgent:paseoIdA)};
                Check(CpuTop.Line(busyAgy,1000,Title,Info)=="12% Paseo Antigravity Track 3·4·5 LOSO"
                    && CpuTop.Line(busyAgy,1000,Title,_=>null)=="12% Paseo Antigravity aaaaaaaa",
                    "CPU line: own launcher binary inside Paseo shows agent title or short id without trailing process name");
                // Long child binary name trails after sub-agent title so the title stays visible first.
                var longChild=new[]{P(100,4,"explorer.exe",0),P(110,100,"Paseo.exe",1),P(400,110,"codex.exe",2,paseoAgent:idC),P(401,400,"recorded-59027bffd9829193.exe",250)};
                var longRow=CpuTop.Lines(longChild,1000,Title,1,_=>"코덱스 스레드",Info)[0];
                Check(longRow.Text=="25% Paseo GPT 리뷰 에이전트 · recorded-59027bffd9829193" && longRow.Host==CpuTop.PaseoLauncher && longRow.Launcher?.Word=="GPT" && longRow.Named
                    && CpuTop.Line(longChild,1000,Title,out _,out _,_=>"코덱스 스레드",_=>new CpuTop.PaseoAgentInfo("","codex"))=="25% Paseo GPT 코덱스 스레드 · recorded-59027bffd9829193",
                    $"CPU line: sub-agent title goes before long binary name, falling back to Codex thread ({longRow.Text})");
                // Paseo Claude agent keeps host=Paseo, launcher=Claude, ClaudeName=false.
                var paseoClaude=new[]{P(100,4,"explorer.exe",0),P(110,100,"Paseo.exe",1),P(500,110,"claude.exe",2,sid,paseoAgent:idD),P(501,500,"python.exe",220)};
                var claudeRow=CpuTop.Lines(paseoClaude,1000,Title,1,paseoAgentOf:Info)[0];
                Check(claudeRow.Text=="22% Paseo Claude 버그 수정 · python" && claudeRow.Host==CpuTop.PaseoLauncher && claudeRow.Launcher?.Word=="Claude" && claudeRow.Named && !claudeRow.ClaudeName,
                    $"CPU line: Paseo Claude agent shows Paseo host and Claude launcher without duplicate session badge ({claudeRow.Text})");
                // Paseo non-Claude agent with empty title falling back to a Claude session title sets ClaudeName=true.
                var paseoHanded=new[]{P(100,4,"explorer.exe",0),P(110,100,"Paseo.exe",1),P(510,110,"opencode.exe",2,sid,paseoAgent:idD),P(511,510,"python.exe",220)};
                var handedFallback=CpuTop.Lines(paseoHanded,1000,Title,1,paseoAgentOf:_=>new CpuTop.PaseoAgentInfo("","opencode"))[0];
                var handedTitled=CpuTop.Lines(paseoHanded,1000,Title,1,paseoAgentOf:_=>new CpuTop.PaseoAgentInfo("오픈코드 에이전트","opencode"))[0];
                Check(handedFallback.Text=="22% Paseo OpenCode 토큰 오버레이 · python" && handedFallback.Host==CpuTop.PaseoLauncher && handedFallback.Launcher?.Word=="OpenCode" && handedFallback.Named && handedFallback.ClaudeName
                    && handedTitled.Text=="22% Paseo OpenCode 오픈코드 에이전트 · python" && !handedTitled.ClaudeName,
                    $"CPU line: Paseo non-Claude agent sets Claude badge only when falling back to a Claude session title ({handedFallback.Text})");
                // Node-based Paseo daemon (explorer -> node daemon -> node agent A/B -> python): AttachPaseoAgents splits sibling agents.
                var nodeDaemon=new List<CpuTop.Proc>
                {
                    P(100,4,"explorer.exe",0),
                    P(200,100,"node.exe",5),
                    P(300,200,"node.exe",2),
                    P(310,300,"python.exe",150),
                    P(400,200,"node.exe",2),
                    P(410,400,"python.exe",120),
                };
                var nodeEnv=new Dictionary<int,string>{[300]=paseoIdA,[310]=paseoIdA,[400]=idB,[410]=idB};
                CpuTop.AttachPaseoAgents(nodeDaemon,pid=>nodeEnv.TryGetValue(pid,out var v)?v:"");
                var nodeRows=CpuTop.Lines(nodeDaemon,1000,Title,2,paseoAgentOf:Info);
                Check(nodeDaemon[2].PaseoAgent==paseoIdA && nodeDaemon[3].PaseoAgent is null && nodeDaemon[4].PaseoAgent==idB && nodeDaemon[5].PaseoAgent is null
                    && nodeRows.Select(r=>r.Text).SequenceEqual(new[]{"15% Paseo Antigravity Track 3·4·5 LOSO · python","12% Paseo Antigravity Track 1·2 소형 · python"})
                    && nodeRows[0].Host==CpuTop.PaseoLauncher && nodeRows[1].Host==CpuTop.PaseoLauncher,
                    $"CPU line: Node-based Paseo daemon splits sibling node agents by PASEO_AGENT_ID ({string.Join(" | ",nodeRows.Select(r=>r.Text))})");
                // Fallback without PASEO_AGENT_ID: child agents under Paseo still split from Paseo and each other.
                var noEnv=new[]{P(100,4,"explorer.exe",0),P(110,100,"Paseo.exe",50),P(112,110,"Paseo.exe",10),
                    P(200,112,"agy.exe",5),P(201,200,"python.exe",275),P(300,112,"agy.exe",5),P(301,300,"python.exe",195)};
                var noEnvRows=CpuTop.Lines(noEnv,1000,Title,3);
                Check(noEnvRows.Select(r=>r.Text).SequenceEqual(new[]{"28% Paseo Antigravity python","20% Paseo Antigravity python","6% Paseo · 앱"})
                    && noEnvRows[0].Host==CpuTop.PaseoLauncher && noEnvRows[0].Launcher?.Word=="Antigravity" && !noEnvRows[0].Named,
                    $"CPU line: child launchers under Paseo split cleanly even without PASEO_AGENT_ID ({string.Join(" | ",noEnvRows.Select(r=>r.Text))})");
                // Orphaned Paseo worker: skipped by Orphans, recovers provider + title when known, else Paseo + short id.
                var orphanPaseo=new[]{P(700,8456,"python.exe",200,paseoAgent:paseoIdA)};
                var orphanKnown=CpuTop.Lines(orphanPaseo,1000,Title,1,paseoAgentOf:Info)[0];
                var orphanUnknown=CpuTop.Lines(orphanPaseo,1000,Title,1,paseoAgentOf:_=>null)[0];
                Check(CpuTop.Orphans(orphanPaseo).Count==0
                    && orphanKnown.Text=="20% Paseo Antigravity Track 3·4·5 LOSO · python" && orphanKnown.Host==CpuTop.PaseoLauncher && orphanKnown.Launcher?.Word=="Antigravity" && orphanKnown.Named
                    && orphanUnknown.Text=="20% Paseo aaaaaaaa · python" && orphanUnknown.Host is null && orphanUnknown.Launcher==CpuTop.PaseoLauncher && orphanUnknown.Named,
                    $"CPU line: orphaned Paseo worker recovers provider/title or falls back to Paseo + short id ({orphanKnown.Text} | {orphanUnknown.Text})");
                // User shell in Paseo's terminal (no PASEO_AGENT_ID, no agent launcher): stays Paseo python.
                var paseoTerm=new[]{P(100,4,"explorer.exe",0),P(110,100,"Paseo.exe",1),P(115,110,"pwsh.exe",0),P(116,115,"python.exe",150)};
                var termRow=CpuTop.Lines(paseoTerm,1000,Title,1)[0];
                Check(termRow.Text=="15% Paseo python" && termRow.Host is null && termRow.Launcher==CpuTop.PaseoLauncher && !termRow.Named,
                    $"CPU line: Paseo terminal shell without agent stays Paseo python ({termRow.Text})");
            }
            System.Diagnostics.Process? Child(string? session)
            {
                var start=new System.Diagnostics.ProcessStartInfo("cmd.exe","/c ping -n 6 127.0.0.1 >nul"){UseShellExecute=false,CreateNoWindow=true};
                start.Environment.Remove("CLAUDE_CODE_SESSION_ID");
                if(session is not null) start.Environment["CLAUDE_CODE_SESSION_ID"]=session;
                return System.Diagnostics.Process.Start(start);
            }
            using(var marked=Child(sid))
            using(var plain=Child(null))
            {
                var fromMarked=CpuTop.SessionFromEnvironment(marked!.Id);
                var fromPlain=CpuTop.SessionFromEnvironment(plain!.Id);
                try { marked.Kill(); plain.Kill(); } catch(InvalidOperationException) { }
                Check(fromMarked==sid && fromPlain is null,$"CPU line: a live process's environment gives its session id ({fromMarked is not null}, {fromPlain is null})");
            }
            using var live=new CpuTop(start:false);
            var first=live.Sample();
            var spin=System.Diagnostics.Stopwatch.StartNew(); while(spin.ElapsedMilliseconds<300) { }
            var second=live.Sample();
            Check(first is null && second is { } read && System.Text.RegularExpressions.Regex.IsMatch(read,@"^\d+% \S.*?( · .+)?$"),
                $"CPU line: a live reading from Windows ({second})");
        }
        Check(CpuUsage.Between((100,1000),(150,1100))==0.5 && CpuUsage.Between((100,1000),(100,1000)) is null
            && CpuUsage.Between((0,0),(200,200))==0 && TokenStripForm.CpuPercent(0.426)==43 && TokenStripForm.CpuPercent(1.3)==100 && TokenStripForm.CpuPercent(null) is null,
            "CPU meter: the share from Windows' time totals, shown in whole percents");
        using(var live=new CpuUsage()) {
            // The counter opens on a worker (0.5–0.9 s): the first call must not wait for it, or the first poll waits too.
            var firstCall=System.Diagnostics.Stopwatch.StartNew(); var first=live.Sample(); firstCall.Stop();
            Check(first is null && firstCall.ElapsedMilliseconds<100,"CPU meter: the first reading does not hold up the caller while Windows opens the counter");
            double? reading=null; for(var i=0;i<50 && reading is null;i++){ System.Threading.Thread.Sleep(100); reading=live.Sample(); }
            Check(reading is >= 0 and <= 1,"CPU meter: a live reading from Windows");
            Check(CpuUsage.Memory() is > 0 and <= 1,"Meters: a live memory reading from Windows"); }
        // The third bar (2026-11-10): the graphics card's fan speed fills it, its temperature, whole, at the foot.
        Check(GpuReading.Label(Gpu(30,35))=="35°" && GpuReading.Label(null)=="—" && GpuReading.Label(new GpuReading(40,null))=="—"
            && Gpu(30,35).Fill==0.3 && Gpu(120,80).Fill==1 && new GpuReading(null,50).Fill is null,
            "GPU meter: fan speed fills the bar (stopping at full), the temperature whole at the foot");
        using(var gpu=new GpuSensor())
        {
            var started=System.Diagnostics.Stopwatch.StartNew();
            var reading=gpu.Read();
            var first=started.Elapsed.TotalMilliseconds;
            started.Restart();
            var again=gpu.Read();
            var next=started.Elapsed.TotalMilliseconds;
            Check(reading is null || (reading.Value.Temp is > 0 and < 120 && reading.Value.Fan is null or >= 0 && again is not null),
                $"GPU meter: a live reading from the card's driver, or none without NVIDIA ({(reading is {} r?$"fan {r.Fan}% {r.Temp}°C":"none")}; first {first:0} ms, next {next:0.0} ms)");
        }
        // Hardware spec captions under the three meter bars (Draft A parity with macOS MeterHardware).
        Check(MeterHardware.CpuShortName(null) is null && MeterHardware.CpuShortName("") is null
            && MeterHardware.CpuShortName("   \n\t ") is null && MeterHardware.CpuShortName("\0 \0") is null
            && MeterHardware.CpuShortName("CPU @ 3.00GHz") is null
            && MeterHardware.CpuShortName("Apple M6")=="M6" && MeterHardware.CpuShortName("Apple M4 Pro")=="M4 Pro"
            && MeterHardware.CpuShortName("Apple M3 Max")=="M3 Max" && MeterHardware.CpuShortName("Apple M2 Ultra")=="M2 Ultra"
            && MeterHardware.CpuShortName("  apple M1  ")=="M1"
            && MeterHardware.CpuShortName("Intel(R) Core(TM) i7-13700K CPU @ 3.40GHz")=="i7-13700K"
            && MeterHardware.CpuShortName("Intel(R) Core(TM) i9-9980HK CPU @ 2.40GHz")=="i9-9980HK"
            && MeterHardware.CpuShortName("Intel(R) Core(TM) Ultra 9 285K")=="Ultra 9"
            && MeterHardware.CpuShortName("Intel(R) Core(TM) Ultra 7 155H CPU @ 1.40GHz")=="Ultra 7"
            && MeterHardware.CpuShortName("AMD Ryzen 9 9950X 16-Core Processor")=="9950X"
            && MeterHardware.CpuShortName("AMD Ryzen 7 7800X3D 8-Core Processor")=="7800X3D"
            && MeterHardware.CpuShortName("AMD Ryzen 5 7600X 6-Core Processor")=="7600X"
            && MeterHardware.CpuShortName("AMD Ryzen 5 7530U with Radeon Graphics")=="7530U"
            && MeterHardware.CpuShortName("AMD Ryzen 7 PRO 7840U w/ Radeon 780M Graphics")=="7840U"
            && MeterHardware.CpuShortName("AMD Ryzen Threadripper PRO 7995WX")=="7995WX"
            && MeterHardware.CpuShortName("AMD Ryzen AI 9 HX 370 w/ Radeon 890M")=="HX 370"
            && MeterHardware.CpuShortName("AMD Ryzen AI 9 HX PRO 375 w/ Radeon 890M")=="HX 375"
            && MeterHardware.CpuShortName("AMD Ryzen AI Max+ PRO 395")=="395"
            && MeterHardware.CpuShortName("AMD Ryzen AI 7 PRO 360")=="360"
            && MeterHardware.CpuShortName("Qualcomm Snapdragon X Elite 12-Core Processor @ 3.80GHz")=="Qualcomm Snapdragon X Elite"
            && MeterHardware.CpuShortName("Custom(R) Chip(TM) 4-Core CPU @ 2.00GHz")=="Custom Chip",
            "MeterHardware.CpuShortName: Apple Silicon, Intel Core Ultra / i-series, AMD Ryzen / Ryzen PRO / Ryzen AI, and fallback");
        // Manual placement near the top edge keeps the meter row and CPU top lines inside the working area.
        {
            var host=Host(144,4000);
            var manualTop=OverlayLayoutCalculator.Calculate(new(host,AnchorMode.Auto,false,0,false,
                ManualCapsuleCenter:new Point(host.WorkingArea.Right-300,host.WorkingArea.Top),
                Presentation:TurnPresentation.Create(Live(0.4)) with { RingNote="Opus 5.5\n1M", CpuMeter=true }));
            Check(manualTop.FullTopRow && manualTop.WindowBounds.Top>=host.WorkingArea.Top,
                $"manual placement: meter row and CPU top lines stay inside working area top ({manualTop.WindowBounds} vs {host.WorkingArea})");
        }
        Check(MeterHardware.RamCapacityLabel(0) is null && MeterHardware.RamCapacityLabel(100_000_000UL) is null
            && MeterHardware.RamCapacityLabel(17_179_869_184UL)=="16GB" && MeterHardware.RamCapacityLabel(34_359_738_368UL)=="32GB"
            && MeterHardware.RamCapacityLabel(137_438_953_472UL)=="128GB" && MeterHardware.RamCapacityLabel(1_099_511_627_776UL)=="1TB"
            && MeterHardware.RamCapacityLabel(1_649_267_441_664UL)=="1536GB" && MeterHardware.RamCapacityLabel(2_199_023_255_552UL)=="2TB",
            "MeterHardware.RamCapacityLabel: rounds to GB and formats exact TB multiples");
        {
            var hwLabels=MeterHardware.Labels;
            Check(hwLabels.Length==3
                && hwLabels[0]==(MeterHardware.CpuShortName(MeterHardware.ReadCpuBrand()) ?? "CPU")
                && hwLabels[1]==(MeterHardware.RamCapacityLabel(MeterHardware.ReadTotalMemoryBytes()) ?? "RAM")
                && hwLabels[2]=="GPU"
                && !string.IsNullOrWhiteSpace(hwLabels[0]) && !string.IsNullOrWhiteSpace(hwLabels[1]),
                $"MeterHardware.Labels: three non-empty captions ({string.Join(", ",hwLabels)})");
        }
        // The ring switched off in the settings: the capsule as before the ring (drawn for review).
        using(var offForm=new TokenStripForm())
        {
            _=offForm.Handle;
            offForm.SetPresentation(plainTwo);
            offForm.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            offForm.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:plainTwo)));
            using var bitmap=new Bitmap(offForm.Width,offForm.Height);
            offForm.DrawToBitmap(bitmap,new Rectangle(0,0,offForm.Width,offForm.Height));
            using(var g=Graphics.FromImage(bitmap))
            for(var py=0;py<bitmap.Height;py++)
            for(var px=0;px<bitmap.Width;px++)
                if(offForm.Region is {} cut && !cut.IsVisible(px,py,g)) bitmap.SetPixel(px,py,Color.Transparent);
            bitmap.Save(Path.Combine(directory,"ring-144-off.png"));
        }
        // Compacted chat: minutes left while its cache lives, the lapse first once it lapsed, the ring kept (drawn for review).
        var compactedAt=DateTimeOffset.Parse("2026-10-20T00:00:00Z");
        var compactedState=new CacheState(301_010,300_000,compactedAt,60,0,Compacted:true);
        foreach(var (name,minutes) in new[]{("compact-alive",14.0),("compact-lapsed",61.0),("compact-before",61.0),("plain-lapsed",61.0)})
        {
            var now=compactedAt.AddMinutes(minutes); var st=name=="plain-lapsed" ? compactedState with { Compacted=false, LastContext=109_000 } : compactedState;
            // Right after a compaction the ring shows the summary plus the chat's learned overhead (about 18% of 400k).
            var snapshot=Live(name=="plain-lapsed" ? 109_000/400_000.0 : 0.18) with { CacheNote=name=="compact-before" ? "압축됨 · 새로 저장" : CacheStatus.CapsuleNote(st,now),
                CacheBar=name=="compact-before" ? null : CacheStatus.CapsuleBar(st,now), CacheAlert=CacheStatus.CapsuleAlert(st,now) && name!="compact-before" };
            var shown=TurnPresentation.Create(snapshot);
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(shown);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:shown)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            using(var g=Graphics.FromImage(bitmap))
            for(var py=0;py<bitmap.Height;py++)
            for(var px=0;px<bitmap.Width;px++)
                if(form.Region is {} cut && !cut.IsVisible(px,py,g)) bitmap.SetPixel(px,py,Color.Transparent);
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // Codex: the last request's hit share where Claude counts down, no bar (drawn for review).
        foreach(var (name,cached) in new[]{("codex-hit",40_715L),("codex-miss",0L),("codex-before",-1L)})
        {
            var st=new CacheState(4_700_800,4_200_000,compactedAt,null,41_082,HitOnly:true,LastCached:cached);
            // codex-before: the countdown this replaces, 20 of 30 minutes left.
            var shown=TurnPresentation.Create(Live(0.18) with { App=HostApp.Codex,
                CacheNote=cached<0 ? "캐시 20분 남음" : CacheStatus.CapsuleNote(st,compactedAt),
                CacheBar=cached<0 ? new CacheBar(20/30.0,CacheLevel.Fresh) : CacheStatus.CapsuleBar(st,compactedAt), CacheAlert=CacheStatus.CapsuleAlert(st,compactedAt) });
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(shown);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:shown)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            using(var g=Graphics.FromImage(bitmap))
            for(var py=0;py<bitmap.Height;py++)
            for(var px=0;px<bitmap.Width;px++)
                if(form.Region is {} cut && !cut.IsVisible(px,py,g)) bitmap.SetPixel(px,py,Color.Transparent);
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // The open list with the weekly line under the device names (drawn for review).
        foreach(var (name,names) in new[]{("weekly-named",new WeeklySplit.Names("PC","랩탑")),("weekly-default",(WeeklySplit.Names?)null)})
        {
            var line=WeeklyUsageMath.Line(new WeeklyWindow(DateTimeOffset.Parse("2026-10-17T11:00:00Z").ToUnixTimeMilliseconds(),null,38,31,0,ThisPcOnly:22),names);
            var listed=plainTwo with { History=[new HistoryRow("1턴 전","472만","4분 11초","19.2k","60.65")],
                HistoryFooter=line+"\n"+WeeklyUsageMath.ResetLine(DateTimeOffset.Parse("2026-10-24T11:00:00Z").ToUnixTimeMilliseconds(),compactedAt) };
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(listed);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.SetShowHistory(true);
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                Presentation:listed,CompactPanel:true)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // Draft: someone else sharing the folder gets their own part of the weekly bar, in both themes.
        foreach(var (name,kind) in new[]{("weekly-person-light",OverlayThemeKind.Light),("weekly-person-dark",OverlayThemeKind.Dark)})
        {
            var line=WeeklyUsageMath.Line(new WeeklyWindow(DateTimeOffset.Parse("2026-10-17T11:00:00Z").ToUnixTimeMilliseconds(),null,38,19,0,ThisPcOnly:12,People:[14]),
                new WeeklySplit.Names("PC","랩탑"),["친구1"]);
            var listed=plainTwo with { History=[new HistoryRow("1턴 전","472만","4분 11초","19.2k","60.65")],
                HistoryFooter=line+"\n"+WeeklyUsageMath.ResetLine(DateTimeOffset.Parse("2026-10-24T11:00:00Z").ToUnixTimeMilliseconds(),compactedAt) };
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(listed);
            form.ApplyTheme(OverlayThemePalette.For(kind));
            form.SetShowHistory(true);
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                Presentation:listed,CompactPanel:true)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // Draft: every one of the user's devices by name instead of "내 다른 기기" for two or more.
        foreach(var (name,week) in new[]{
            ("weekly-devices-before","이번주 17(토)~ · PC 35% · 내 다른 기기 0% · 다른 곳 0% · 계정 35%"),
            ("weekly-devices-now","이번주 17(토)~ · PC 35% · LAPTOP-1 0% · 랩탑 0% · 다른 곳 0% · 계정 35%"),
            ("weekly-devices-used","이번주 17(토)~ · PC 26% · LAPTOP-1 6% · 랩탑 3% · 다른 곳 0% · 계정 35%")})
        {
            var listed=plainTwo with { History=[
                    new HistoryRow("1턴 전","358.3k","39초","76.44","80.32","Opus 5.5","99%"),
                    new HistoryRow("2턴 전","116.4k","4초","55.05","55.19","Opus 5.5","100%"),
                    new HistoryRow("3턴 전","345.4k","20초","78.14","78.48","Opus 5.5","100%")],
                HistoryFooter="캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n"+week+"\n초기화 10-24 (토) 20:00 · 1시간 53분 남음" };
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(listed);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.SetShowHistory(true);
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                Presentation:listed,CompactPanel:true)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // Tokens spent (user, 2026-11-11): whole 만 below 1억, 억 with one decimal from there, rounded half away from zero.
        Check(OverlayPresentationBuilder.FormatTokenCount(72_000_000)=="7200만" && OverlayPresentationBuilder.FormatTokenCount(48_263_448)=="4826만"
            && OverlayPresentationBuilder.FormatTokenCount(150_000_000)=="1.5억" && OverlayPresentationBuilder.FormatTokenCount(2_071_100)=="207만"
            && OverlayPresentationBuilder.FormatTokenCount(15_000)=="2만" && OverlayPresentationBuilder.FormatTokenCount(11_040_170)=="1104만"
            && OverlayPresentationBuilder.FormatTokenCount(99_994_999)=="9999만" && OverlayPresentationBuilder.FormatTokenCount(99_995_000)=="1.0억"
            && OverlayPresentationBuilder.FormatTokenCount(100_000_000)=="1.0억" && OverlayPresentationBuilder.FormatTokenCount(1_049_999_999)=="10.5억"
            && OverlayPresentationBuilder.FormatTokenCount(125_000_000)=="1.3억" && OverlayPresentationBuilder.FormatTokenCount(4_800)=="4,800"
            && OverlayPresentationBuilder.FormatContextCount(109_000)=="109.0k",
            "tokens spent read in 만 below 1억 and in 억 with one decimal from there; a context's size stays in k and M");
        // Draft: the OpenCode capsule (user, 2026-11-15), at a real OpenCode turn's numbers: 35 requests, 65,496 output
        // tokens with reasoning over 1,269.1 s, 1,266.8 s of requests, 978.6 s generating; context 201,428 of 1,048,576.
        foreach(var (name,kind) in new[]{("opencode-dark",OverlayThemeKind.Dark),("opencode-light",OverlayThemeKind.Light)})
        {
            var openCode=new TokenSnapshot("x","x",0,0,0,0,0,0,0,default) { App=HostApp.OpenCode, ThreadTitle="긴 문서 요약",
                Turn=new TurnStatistics("t",5_054_123,65_496,4_870_000,1269.1,"완료",false,null)
                    { ModelSeconds=1266.8, ModelRequests=35, PureSeconds=978.6, Model="gemini-4-argon" },
                ContextFill=201_428/1_048_576.0, RingNote=ContextUsage.Note("gemini-4-argon",1_048_576) };
            var p=TurnPresentation.Create(openCode);
            Check(p is { SubLine: "모델 51.70 TPS", SubLine2: "생성 66.93 TPS" } && p.Secondary.Value=="51.61" && p.Primary.Value=="512만",
                $"OpenCode draft {name}: TPS, 모델 and 생성 from one OpenCode turn");
            using var form=new TokenStripForm();
            form.SetPresentation(p);
            form.ApplyTheme(OverlayThemePalette.For(kind));
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:p)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // Draft: the DSH capsule (user, 2026-11-16), at a real DSH turn's numbers: 18 requests, 11,322 output tokens over
        // 399.9 s, 244.6 s of requests, 93.7 s generating; context 423,861 against the compaction point 476,837
        // (1,000,000 window, thresholdRatio 0.476837158203125, 384,000 output cap); CPU meter on.
        foreach(var (name,kind) in new[]{("dsh-dark",OverlayThemeKind.Dark),("dsh-light",OverlayThemeKind.Light)})
        {
            var point=DeepSeekCompaction.Point(1_000_000,DeepSeekCompaction.Default with { Ratio=0.476837158203125 },384_000);
            var harness=new TokenSnapshot("x","x",0,0,0,0,0,0,0,default) { App=HostApp.DeepSeekHarness, ThreadTitle="긴 문서 요약",
                Turn=new TurnStatistics("t",7_518_596,11_322,7_091_712,399.914,"완료",false,null)
                    { ModelSeconds=244.562, ModelRequests=18, PureSeconds=93.702, Model="deepseek-v4.1-flash" },
                ContextFill=423_861.0/point, RingNote=ContextUsage.Note("deepseek-v4.1-flash",point) };
            var p=TurnPresentation.Create(harness) with { CpuMeter=true };
            Check(point==476_837 && p is { SubLine: "모델 46.30 TPS", SubLine2: "생성 120.83 TPS", RingNote: "Deepseek V4.1 Flash\n477K" }
                && p.Secondary.Value=="28.31" && p.Primary.Value=="753만",
                $"DSH draft {name}: TPS, 모델 and 생성 from one DSH turn, the ring against DSH's compaction point");
            using var form=new TokenStripForm();
            form.SetPresentation(p);
            form.ApplyTheme(OverlayThemePalette.For(kind));
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:p)));
            form.SetMeters(0.16,0.65,Gpu(38,52));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,$"{name}.png"));
        }
        // A long model name with the CPU meter (user, 2026-11-15, "잘린다 막대그래프가": DeepSeek V4.1 Flash in OpenCode left
        // two of the three bars): the name goes on two lines and all three bars stay, clear of it.
        foreach(var dpi in new uint[]{96,120,144,192})
        {
            var longName=new TokenSnapshot("x","x",0,0,0,0,0,0,0,default) { App=HostApp.OpenCode, ThreadTitle="긴 문서 요약",
                Turn=new TurnStatistics("t",13_020_000,65_496,4_870_000,1034,"완료",false,null)
                    { ModelSeconds=1032.4, ModelRequests=35, PureSeconds=764.2, Model="deepseek-v4.1-flash" },
                // 230k of the 500k where compaction starts (buffer "50%", 2026-11-16).
                ContextFill=0.46, RingNote=ContextUsage.Note("deepseek-v4.1-flash",OpenCodeCompaction.Point(1_000_000,OpenCodeCompaction.Parse("""{"compaction":{"buffer":"50%"}}"""))) };
            var p=TurnPresentation.Create(longName) with { CpuMeter=true };
            var layout=OverlayLayoutCalculator.Calculate(new(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:p));
            var natural=AutoCapsule.RingNoteWidth(dpi,layout.ScalePercent,p.RingNote);
            Check(!layout.PageBarBounds.IsEmpty && layout.PageBarBounds.Right<layout.RingNoteBounds.Left && !layout.RingNoteBounds.IsEmpty
                && layout.RingNoteBounds.Width<=natural,
                $"Long model name: all three meters stay and the name keeps clear of them ({dpi} DPI; {layout.PageBarBounds} {layout.RingNoteBounds} natural {natural})");
            // At 192 DPI the name is broken in two, as on the user's screen.
            if(dpi!=192) continue;
            Check(layout.RingNoteBounds.Width<natural,"Long model name: at 192 DPI the name goes on two lines");
            foreach(var (name,kind) in new[]{("opencode-meters-light",OverlayThemeKind.Light),("opencode-meters-dark",OverlayThemeKind.Dark)})
            {
                using var form=new TokenStripForm();
                form.SetPresentation(p);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.ApplyLayout(layout);
                form.SetMeters(0.16,0.65,Gpu(38,52));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}.png"));
            }
        }
        // A short turn line under a long model name (user, 2026-11-16, "CPU어디감": "직전 0 6초 0.00" left no room for any
        // meter, so the CPU line went too): the capsule widens to the left, its right edge where it was.
        foreach(var dpi in new uint[]{96,120,144,192})
        {
            var shortTurn=new TokenSnapshot("x","x",0,0,0,0,0,0,0,default) { App=HostApp.OpenCode, ThreadTitle="긴 문서 요약",
                Turn=new TurnStatistics("t",0,0,0,6,"완료",true,null) { ModelRequests=1, Model="deepseek-v4.1-flash" },
                ContextFill=0.12, RingNote=ContextUsage.Note("deepseek-v4.1-flash",500_000) };
            var p=TurnPresentation.Create(shortTurn) with { CpuMeter=true };
            var plain=OverlayLayoutCalculator.Calculate(new(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:p with { CpuMeter=false }));
            var layout=OverlayLayoutCalculator.Calculate(new(Host(dpi,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:p));
            int Right(OverlayLayoutResult r) => r.WindowBounds.X+r.CapsuleBounds.Right;
            Check(!layout.PageBarBounds.IsEmpty && !layout.TopLineBounds.IsEmpty && !layout.RingNoteBounds.IsEmpty
                && layout.PageBarBounds.Right<layout.RingNoteBounds.Left && Right(layout)==Right(plain)
                && layout.CapsuleBounds.Width>plain.CapsuleBounds.Width && layout.ScalePercent==plain.ScalePercent,
                $"Short turn line: the capsule widens left so the CPU line and all three meters stay ({dpi} DPI; {plain.CapsuleBounds} → {layout.CapsuleBounds})");
            if(dpi!=192) continue;
            foreach(var (name,kind) in new[]{("opencode-short-light",OverlayThemeKind.Light),("opencode-short-dark",OverlayThemeKind.Dark)})
            {
                using var form=new TokenStripForm();
                form.SetPresentation(p);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.ApplyLayout(layout);
                form.SetMeters(0.16,0.65,Gpu(38,52));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}.png"));
            }
        }
        // Draft: the capsule and the open list with 억, at this PC's measured turn sizes (p25, p50, p90 of 2,904 turns) and two large ones.
        foreach(var (name,kind) in new[]{("eok-dark",OverlayThemeKind.Dark),("eok-light",OverlayThemeKind.Light)})
        {
            TokenSnapshot Spent(long total, string note) => new("x","x",0,0,0,0,0,0,0,default) { App=HostApp.Claude,
                Turn=new TurnStatistics("t",total,19_200,0,290,"완료",false,null) { ModelSeconds=251.2, ModelRequests=30 },
                CacheNote=note, CacheBar=new CacheBar(1,CacheLevel.Fresh) };
            var capsules=new[]{(2_071_100L,"캐시 60분 남음"),(48_263_448L,"캐시 만료 109.0k"),(150_000_000L,"캐시 60분 남음")};
            for(var i=0;i<capsules.Length;i++)
            {
                var p=TurnPresentation.Create(Spent(capsules[i].Item1,capsules[i].Item2));
                using var form=new TokenStripForm();
                form.SetPresentation(p);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:p)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}-capsule{i}.png"));
            }
            {
                string F(long n)=>OverlayPresentationBuilder.FormatTokenCount(n);
                // Claude in front, so the Ctrl list also holds the cache sessions under the turns (user, 2026-11-11).
                var listed=plainTwo with { Sessions=[
                        new("00000000-0000-0000-0000-000000000001","오버레이 캐시 알림","7분 남음 · 351K",true,"18:12 자동 압축 예정",true,false,true,true),
                        new("00000000-0000-0000-0000-000000000002","블로그 글 퇴고","24분 남음 · 212K",false,"17:21 자동 핑함 · 다음 18:11 · 유지 ~01:21",true,true,true,true),
                        new("00000000-0000-0000-0000-000000000003","dsh-worker","41분 남음 · 168K",false,"핑 보내는 중…",false,false,true,true)],
                    History=[
                        new HistoryRow("1턴 전",F(949_588),"39초","76.44","80.32","Opus 5.5","99%"),
                        new HistoryRow("2턴 전",F(2_071_100),"1분 4초","55.05","55.19","Opus 5.5","100%"),
                        new HistoryRow("3턴 전",F(11_040_170),"4분 20초","78.14","78.48","Opus 5.5","100%"),
                        new HistoryRow("4턴 전",F(72_000_000),"21분 3초","61.20","63.02","Opus 5.5","100%"),
                        new HistoryRow("5턴 전",F(150_000_000),"48분 10초","58.71","60.10","Opus 5.5","100%")],
                    HistoryFooter="캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n이번주 17(토)~ · PC 35% · 다른 곳 0% · 계정 35%\n초기화 10-24 (토) 20:00 · 1시간 53분 남음" };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}-list.png"));
            }
            {
                // Codex in front (user, 2026-11-11 screenshot): "2940만" and "2시간 11분" were cut off in the narrow list.
                var listed=plainTwo with { History=[
                        new HistoryRow("1턴 전","2940만","2시간 11분","14.01","22.19","6 Astra","99%"),
                        new HistoryRow("2턴 전","1388만","36분 40초","22.76","23.90","6 Astra","99%"),
                        new HistoryRow("3턴 전","1250만","26분 14초","22.80","—","6 Astra","95%"),
                        new HistoryRow("4턴 전","186만","8분 36초","27.61","—","6 Astra","92%")],
                    HistoryFooter="마지막 요청 캐시히트 99.0% · 세션 캐시 읽기 98%\n이번주 6(금)~ · 나 78% · 다른 곳 22% · 계정 100%\n초기화 11-13 (금) 17:22 · 1일 23시간 남음" };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}-codex-list.png"));
            }
        }
        // A list column grows when its text would not fit its share, and only then (user, 2026-11-11: cut-off "2940만").
        {
            HistoryRow[] wide=[new("1턴 전","9999만","12시간 59분","14.01","22.19","6 Astra","100%")];
            HistoryRow[] narrow=[new("1턴 전","95만","39초","76.44","80.32","Opus 5.5","99%")];
            var grown=TokenStripForm.HistoryColumnGrowth(plainTwo with { History=wide },144,100);
            var kept=TokenStripForm.HistoryColumnGrowth(plainTwo with { History=narrow },144,100);
            Check(grown[1]>0 && grown[2]>0 && kept.All(g=>g==0)
                && TokenStripForm.HistoryFixedWidth(plainTwo with { History=wide },144,100)
                    ==TokenStripForm.HistoryFixedWidth(plainTwo with { History=narrow },144,100)+grown.Sum(),
                "a list column widens to fit 9999만 and 12시간 59분, and a list whose text fits keeps its width");
        }
        // Claude in front: the Ctrl list holds the cache sessions with a 핑 button each, in both themes and empty.
        {
            SessionRow[] rows=[
                new("00000000-0000-0000-0000-000000000001","오버레이 캐시 알림","7분 남음 · 351K",true,"18:12 자동 압축 예정",true,false,true,true),
                new("00000000-0000-0000-0000-000000000002","블로그 글 퇴고","24분 남음 · 212K",false,"17:21 자동 핑함 · 다음 18:11 · 유지 ~01:21",true,true,true,true),
                new("00000000-0000-0000-0000-000000000006","보고서 정리","33분 남음 · 287K",false,CachePings.ArmText,true,false,true,true,true),
                new("00000000-0000-0000-0000-000000000007","코드 리뷰","38분 남음 · 176K",false,"압축 요청함…",true,false,true,false),
                new("00000000-0000-0000-0000-000000000003","dsh-worker","41분 남음 · 168K",false,"핑 보내는 중…",false,false,true,true),
                new("00000000-0000-0000-0000-000000000005","어제 연 세션","45분 남음 · 240K",false,CachePings.UpdateText,true,false,false),
                new("00000000-0000-0000-0000-000000000004","터미널 세션","48분 남음 · 190K",false,"확장 없음",false)];
            var footer="캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n이번주 17(토)~ · PC 26% · LAPTOP-1 6% · 랩탑 3% · 다른 곳 0% · 계정 35%\n초기화 10-31 (토) 20:00 · 6일 2시간 남음";
            var claude=TurnPresentation.Create(Live(0.58));
            foreach(var (name,kind,shown) in new[]{("cache-list-dark",OverlayThemeKind.Dark,rows),("cache-list-light",OverlayThemeKind.Light,rows),
                ("cache-list-empty",OverlayThemeKind.Dark,Array.Empty<SessionRow>())})
            {
                var listed=claude with { Sessions=shown, HistoryFooter=footer, History=[new HistoryRow("1턴 전","472만","4분 11초","19.2k","60.65")] };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}.png"));
                var buttons=form.SessionButtons();
                var layout=form.CurrentLayout!;
                // The one recent turn sits on top (its column header and row), then the sessions' title row (user, 2026-11-11).
                var sessionsTop=layout.PanelBounds.ToRectangle().Bottom-OverlayRenderMetrics.Create(layout.Dpi,layout.ScalePercent).PanelPadding
                    -layout.ExpandedRowHeight*(listed.HistoryPanelRows-3);
                Check(listed.SessionsTopRow==3 && listed.HistoryPanelRows==3+Math.Max(1,shown.Length)+5 && buttons.Count==3*shown.Length
                    && buttons.All(b=>layout.PanelBounds.ToRectangle().Contains(b.Bounds) && b.Bounds.Top>=sessionsTop)
                    && buttons.Chunk(3).All(r=>r[0].Kind==TokenStripForm.SessionButton.Compact && r[1].Kind==TokenStripForm.SessionButton.Keep
                        && r[2].Kind==TokenStripForm.SessionButton.Ping && r[0].Bounds.Right<r[1].Bounds.Left && r[1].Bounds.Right<r[2].Bounds.Left),
                    $"cache list ({name}): one row per session (or the line saying none) above the footer, 압축, 유지 then 핑 inside the panel");
                var pinged=new List<string>();
                var kept=new List<string>();
                form.PingClicked+=(_,id)=>pinged.Add(id);
                form.KeepClicked+=(_,id)=>kept.Add(id);
                var compacted=new List<string>();
                form.CompactClicked+=(_,id)=>compacted.Add(id);
                var capsuleClicks=0;
                form.CapsuleClicked+=(_,_)=>capsuleClicks++;
                foreach(var (bounds,_,_) in buttons) form.SimulateClick(new Point(bounds.X+bounds.Width/2,bounds.Y+bounds.Height/2));
                Check(pinged.SequenceEqual(shown.Where(r=>r.CanPing).Select(r=>r.Id)) && kept.SequenceEqual(shown.Where(r=>r.CanKeep).Select(r=>r.Id))
                    && compacted.SequenceEqual(shown.Where(r=>r.CanCompact).Select(r=>r.Id)) && capsuleClicks==0,
                    $"cache list ({name}): 핑, 유지 and 압축 act on their own session, a greyed one does nothing, none pins the list");
            }
            // Draft: a compaction the mod tried, as the log confirms it or not: checked, retried, failed past the lapse.
            SessionRow[] tried=[
                new("00000000-0000-0000-0000-000000000011","Tesira 트레이 관리자","캐시 만료 · 271K",true,"00:59 압축 실패",false,false,true,true),
                new("00000000-0000-0000-0000-000000000012","오버레이 캐시 알림","2분 남음 · 351K",true,"압축 다시 시도 중…",true,false,true,false),
                new("00000000-0000-0000-0000-000000000013","블로그 글 퇴고","4분 남음 · 212K",true,"압축 확인 중…",true,false,true,false),
                new("00000000-0000-0000-0000-000000000014","보고서 정리","24분 남음 · 287K",false,"01:58 자동 압축 예정",true,false,true,true)];
            foreach(var (name,kind) in new[]{("cache-list-tried-dark",OverlayThemeKind.Dark),("cache-list-tried-light",OverlayThemeKind.Light)})
            {
                var listed=claude with { Sessions=tried, HistoryFooter=footer, History=[new HistoryRow("1턴 전","472만","4분 11초","19.2k","60.65")] };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"{name}.png"));
            }
            // Draft: the week's section, the usage bar with its share in it and the week's time line with a clock under it.
            foreach(var (kind,account) in new[]{(OverlayThemeKind.Light,10),(OverlayThemeKind.Dark,35),(OverlayThemeKind.Light,2)})
            {
                var week=$"캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n이번주 24(토)~ · PC {account}% · LAPTOP-1 0% · 다른 곳 0% · 계정 {account}%\n초기화 10-31 (토) 20:00 · 4일 15시간 남음";
                var listed=claude with { Sessions=rows[..2], HistoryFooter=week };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                // The week's section, twice as large.
                var panel=form.CurrentLayout!.PanelBounds;
                var crop=Rectangle.Intersect(new Rectangle(panel.X,panel.Bottom-(int)(panel.Height*0.52),panel.Width,(int)(panel.Height*0.52)),new Rectangle(0,0,bitmap.Width,bitmap.Height));
                if(crop.Width>0 && crop.Height>0)
                {
                    using var part=bitmap.Clone(crop,bitmap.PixelFormat);
                    using var big=new Bitmap(crop.Width*2,crop.Height*2);
                    using(var g=Graphics.FromImage(big)){ g.InterpolationMode=System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor; g.DrawImage(part,0,0,big.Width,big.Height); }
                    big.Save(Path.Combine(directory,$"week-{account}-{(kind==OverlayThemeKind.Light?"light":"dark")}.png"));
                }
            }
            // Draft: the week while another account is in use: under its name, or the line saying its week is not known yet.
            foreach(var (kind,name,body) in new[]{
                (OverlayThemeKind.Light,"week-who-light",WeeklySplit.Named("동생","이번주 31(토)~ · 나 5% · 다른 곳 20% · 계정 25%")+"\n초기화 11-07 (토) 20:00 · 1일 15시간 남음"),
                (OverlayThemeKind.Dark,"week-who-dark",WeeklySplit.Named("동생","이번주 31(토)~ · 나 5% · 다른 곳 20% · 계정 25%")+"\n초기화 11-07 (토) 20:00 · 1일 15시간 남음"),
                (OverlayThemeKind.Light,"week-who-mine-light","이번주 31(토)~ · 나 6% · 다른 곳 3% · 계정 9%\n초기화 11-07 (토) 20:00 · 1일 15시간 남음"),
                (OverlayThemeKind.Dark,"week-who-mine-dark","이번주 31(토)~ · 나 6% · 다른 곳 3% · 계정 9%\n초기화 11-07 (토) 20:00 · 1일 15시간 남음"),
                (OverlayThemeKind.Light,"week-who-unknown-light",WeeklySplit.Unknown("동생","Claude 앱")),
                (OverlayThemeKind.Dark,"week-who-unknown-dark",WeeklySplit.Unknown("동생","Claude 앱"))})
            {
                var listed=claude with { Sessions=rows[..2], HistoryFooter="캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n"+body };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                var crop=Rectangle.Intersect(form.CurrentLayout!.PanelBounds.ToRectangle(),new Rectangle(0,0,bitmap.Width,bitmap.Height));
                if(crop.Width>0 && crop.Height>0)
                {
                    using var part=bitmap.Clone(crop,bitmap.PixelFormat);
                    part.Save(Path.Combine(directory,$"{name}.png"));
                }
            }
            {
                var named=claude with { HistoryFooter=WeeklySplit.Named("동생","이번주 31(토)~ · 나 5% · 다른 곳 20% · 계정 25%") };
                var plain=claude with { HistoryFooter="이번주 31(토)~ · 나 5% · 다른 곳 20% · 계정 25%" };
                Check(named.HistoryPanelRows==plain.HistoryPanelRows && TokenStripForm.HistoryFooterWidth(named,144,100)>TokenStripForm.HistoryFooterWidth(plain,144,100),
                    "week under another account's name: the same rows, the panel wide enough for the name");
            }
            // Draft: the week while the usage API keeps failing, its percent the last one read; and in the login's last days.
            var kst=TimeZoneInfo.CreateCustomTimeZone("KST",TimeSpan.FromHours(9),"KST","KST");
            var signedIn=new DateTimeOffset(2026,11,6,5,0,0,TimeSpan.FromHours(9));
            foreach(var (kind,name,note,percent) in new[]{
                (OverlayThemeKind.Light,"week-stale-light",WeeklyUsageMath.StaleLine(new DateTimeOffset(2026,11,5,2,49,0,TimeSpan.FromHours(9)).ToUnixTimeMilliseconds(),ClaudeUsageApi.NoLogin,kst),47),
                (OverlayThemeKind.Dark,"week-stale-dark",WeeklyUsageMath.StaleLine(new DateTimeOffset(2026,11,5,2,49,0,TimeSpan.FromHours(9)).ToUnixTimeMilliseconds(),ClaudeUsageApi.NoLogin,kst),47),
                (OverlayThemeKind.Light,"week-login-light",WeeklyUsageMath.LoginLine(signedIn.AddDays(2).AddHours(5).AddMinutes(1).ToUnixTimeMilliseconds(),signedIn),58),
                (OverlayThemeKind.Dark,"week-login-dark",WeeklyUsageMath.LoginLine(signedIn.AddDays(2).AddHours(5).AddMinutes(1).ToUnixTimeMilliseconds(),signedIn),58),
                // Claude Code in a terminal signed in to another account (2026-11-07): the week is the app's record only.
                (OverlayThemeKind.Light,"week-cli-light",WeeklyUsageMath.CodeOtherLine("계정 2"),0),
                (OverlayThemeKind.Dark,"week-cli-dark",WeeklyUsageMath.CodeOtherLine("계정 2"),0)})
            {
                var week=$"캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%\n이번주 31(토)~ · PC {percent}% · LAPTOP-1 0% · 다른 곳 0% · 계정 {percent}%\n초기화 11-07 (토) 20:00 · 1일 15시간 남음\n"+note;
                var listed=claude with { Sessions=rows[..2], HistoryFooter=week };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                var panel=form.CurrentLayout!.PanelBounds;
                var crop=Rectangle.Intersect(panel.ToRectangle(),new Rectangle(0,0,bitmap.Width,bitmap.Height));
                if(crop.Width>0 && crop.Height>0)
                {
                    using var part=bitmap.Clone(crop,bitmap.PixelFormat);
                    part.Save(Path.Combine(directory,$"{name}.png"));
                }
                // The line is the panel's last row: a click on its text opens the sign-in, one on the bar above does not.
                var logins=0;
                form.LoginClicked+=(_,_)=>logins++;
                var rowHeight=form.CurrentLayout!.ExpandedRowHeight;
                var lastRow=panel.ToRectangle().Bottom-OverlayRenderMetrics.Create(form.CurrentLayout.Dpi,form.CurrentLayout.ScalePercent).PanelPadding-rowHeight/2;
                form.SimulateClick(new Point(panel.ToRectangle().Left+rowHeight,lastRow));
                var onLine=logins;
                form.SimulateClick(new Point(panel.ToRectangle().Left+rowHeight,lastRow-4*rowHeight));
                Check(onLine==1&&logins==1,$"login line ({name}): a click on it asks for the sign-in, a click on the bar does not");
            }
            Check(WeeklySplit.ParseReset("초기화 10-31 (토) 20:00 · 4일 15시간 남음") is { When: "초기화 10-31 (토) 20:00", Left: "4일 15시간 남음" } r1
                    && Math.Abs(r1.Elapsed-(1-(4*24+15)/168.0))<1e-9
                && WeeklySplit.ParseReset("초기화 10-31 (토) 20:00 (추정) · 3시간 20분 남음") is { When: "초기화 10-31 (토) 20:00 (추정)" } r2
                    && Math.Abs(r2.Elapsed-(1-200/10080.0))<1e-9
                && WeeklySplit.ParseReset("초기화 10-31 (토) 20:00 · 5분 남음")?.Elapsed>0.99
                && WeeklySplit.ParseReset("초기화 11-02 (월) 09:14 · 4일 15시간 남음 · 리셋 크레딧 2개") is { Left: "4일 15시간 남음", Extra: " · 리셋 크레딧 2개" }
                && WeeklySplit.ParseReset("초기화 10-31 (토) 20:00 · 4일 15시간 남음 · 다른 것") is null
                && WeeklySplit.ParseReset("캐시 유지 · 60분 남음 · 세션 캐시 읽기 99%") is null
                && WeeklySplit.ParseReset(WeeklyUsageMath.ResetLine(DateTimeOffset.Parse("2026-10-31T11:00:00Z").ToUnixTimeMilliseconds(),
                    DateTimeOffset.Parse("2026-10-27T10:00:00Z"))) is { Left: "4일 1시간 남음" },
                "week's time line: the reset line gives how long is left and the share of the week gone by");
            var codexList=plainTwo with { App=HostApp.Codex, History=[new HistoryRow("1턴 전","472만","4분 11초","19.2k","60.65")] };
            // Draft: Codex's week, whose reset line ends with its reset credits.
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            {
                var listed=codexList with { HistoryFooter="세션 캐시 읽기 96%\n이번주 26(월)~ · PC 3% · LAPTOP-1 1% · 다른 곳 51% · 계정 55%\n초기화 11-02 (월) 09:14 · 4일 15시간 남음 · 리셋 크레딧 2개" };
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(listed);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.SetShowHistory(true);
                form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,listed.HistoryPanelRows,false,
                    Presentation:listed,CompactPanel:true)));
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"codex-week-{(kind==OverlayThemeKind.Light?"light":"dark")}.png"));
                var plain=listed with { HistoryFooter=listed.HistoryFooter!.Replace(" · 리셋 크레딧 2개","") };
                Check(listed.HistoryPanelRows==plain.HistoryPanelRows && TokenStripForm.HistoryFooterWidth(listed,144,100)>TokenStripForm.HistoryFooterWidth(plain,144,100),
                    $"codex week ({kind}): the reset line with its credits gets the time line too, the panel wide enough for them");
            }
            Check(codexList.Sessions is null && codexList.HistoryPanelRows==2 && (claude with { Sessions=[] }).HasHistoryPanel,
                "cache list: Codex keeps its recent turns; Claude's list opens even with no session to ping");
        }
        // Draft: the device manager with another person's devices.
        {
            var shareRoot=Path.Combine(directory,"device-manager-share");
            if(Directory.Exists(shareRoot)) Directory.Delete(shareRoot,true);
            var devices=Path.Combine(shareRoot,DriveShare.FolderName,"devices");
            Directory.CreateDirectory(devices);
            foreach(var (id,shownName) in new[]{("pc-me","DESKTOP-1"),("pc-lap","LAPTOP-1"),("pc-old","LAPTOP-OLD"),("pc-f","FRIEND-PC")})
                File.WriteAllText(Path.Combine(devices,$"{id}.claude.json"),System.Text.Json.JsonSerializer.Serialize(new{device=id,name=shownName}));
            var share=new DriveShare(devices,"pc-me","DESKTOP-1");
            share.Rename("pc-me","PC"); share.Rename("pc-lap","노트북"); share.Rename("pc-old","랩탑");
            share.SetOwner("pc-f","친구1"); share.SetDefaultOwner("AB");
            share.ReadShared("claude",DateTimeOffset.UtcNow).ForEach(f=>f.Document.Dispose());
            using var manager=new DeviceManagerForm(new DriveShareLink(()=>share,true),_=>{});
            manager.StartPosition=FormStartPosition.Manual; manager.Location=new Point(-20000,-20000); manager.ShowInTaskbar=false;
            manager.Show();
            manager.Fill();
            Application.DoEvents();
            using var bitmap=new Bitmap(manager.Width,manager.Height);
            manager.DrawToBitmap(bitmap,new Rectangle(0,0,manager.Width,manager.Height));
            bitmap.Save(Path.Combine(directory,"device-manager-people.png"));
            manager.Close();
        }
        // Draft: chat column beside a side panel at 200 %, as measured, with the capsule at its top right.
        {
            var window=new CodexWindowInfo(new IntPtr(1),new IntRect(-8,-8,3856,2080),new IntRect(0,0,3840,2064),null,new IntRect(0,0,3840,2064),192,
                new WindowChromeMetrics(36,24,4,4,4));
            var chat=new ClaudePane(630,-1488,null,null,true).Host(window);
            var ringed=TurnPresentation.Create(Live(0.75));
            var layout=OverlayLayoutCalculator.Calculate(new(chat,AnchorMode.InsideTopRight,false,0,false,Presentation:ringed));
            cases.Add(new {Draft="side-panel-top",layout.WindowBounds,layout.CapsuleBounds,layout.RingBounds});
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(ringed);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.ApplyLayout(layout);
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,"side-panel-top.png"));
        }
        // Chat not known yet: Ctrl opens the weekly line alone (drawn for review).
        {
            var line=WeeklyUsageMath.Line(new WeeklyWindow(DateTimeOffset.Parse("2026-10-17T11:00:00Z").ToUnixTimeMilliseconds(),null,38,31,0,ThisPcOnly:22),new WeeklySplit.Names("PC","랩탑"));
            var waiting=OverlayPresentationBuilder.CreateWaiting("현재 채팅 확인 대기",DisplayField.Total,DisplayField.ContextPercent,DisplayField.Total)
                with { App=HostApp.Claude, HistoryFooter=line+"\n"+WeeklyUsageMath.ResetLine(DateTimeOffset.Parse("2026-10-24T11:00:00Z").ToUnixTimeMilliseconds(),compactedAt) };
            using var form=new TokenStripForm();
            _=form.Handle;
            form.SetPresentation(waiting);
            form.ApplyTheme(OverlayThemePalette.For(OverlayThemeKind.Light));
            form.SetShowHistory(true);
            form.ApplyLayout(OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,true,waiting.HistoryPanelRows,false,
                Presentation:waiting,CompactPanel:true)));
            using var bitmap=new Bitmap(form.Width,form.Height);
            form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
            bitmap.Save(Path.Combine(directory,"waiting-weekly.png"));
        }
        var expandedRing=OverlayLayoutCalculator.Calculate(new(Host(96,1920),AnchorMode.InsideTopRight,true,10,false,Presentation:plainTwo with {ContextFill=0.5}));
        Check(expandedRing.RingBounds.IsEmpty && OverlayLayoutCalculator.Calculate(new(Host(96,4000),AnchorMode.InsideTopRight,false,0,false,
            Presentation:plainTwo with {ContextFill=0.5,StatusText="확인 중…"})).RingBounds.IsEmpty,"no ring on the open panel or a waiting capsule");
        // Chat not known yet, meters on (user, 2026-11-18): the three meters and the CPU line still stand over the capsule; no ring.
        {
            var waitOff=OverlayPresentationBuilder.CreateWaiting("현재 채팅 확인 대기",DisplayField.Total,DisplayField.ContextPercent,DisplayField.Total)
                with { App=HostApp.Claude, ContextFill=0.5 };
            var waitOn=waitOff with { CpuMeter=true };
            var offLayout=OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:waitOff));
            var onLayout=OverlayLayoutCalculator.Calculate(new(Host(144,4000),AnchorMode.InsideTopRight,false,0,false,Presentation:waitOn));
            var (waitDisc,waitMargin)=AutoCapsule.RingSize(144,onLayout.ScalePercent);
            var waitBaseGap=Math.Max(2,OverlayRenderMetrics.Create(144,onLayout.ScalePercent).MetricGap/2);
            var waitRightMargin=AutoCapsule.MeterRightMargin(waitMargin,0,0,144,onLayout.ScalePercent);
            Check(!offLayout.FullTopRow && offLayout.RingModuleBounds.IsEmpty
                && onLayout.FullTopRow && !onLayout.RamBarBounds.IsEmpty && !onLayout.PageBarBounds.IsEmpty && onLayout.RingBounds.IsEmpty
                && onLayout.RingModuleBounds.Height==AutoCapsule.MeterRowHeight(waitDisc,waitMargin,144,onLayout.ScalePercent,waitBaseGap)
                && onLayout.CapsuleBounds.Right-onLayout.PageBarBounds.Right>=waitRightMargin
                && !onLayout.TopLineBounds.IsEmpty && onLayout.CapsuleBounds.Right==offLayout.CapsuleBounds.Right
                && onLayout.CapsuleBounds.Width>=offLayout.CapsuleBounds.Width,
                $"waiting: with the meters on, all three and the CPU line stand over the status capsule, no ring; off, nothing ({onLayout.CapsuleBounds} {onLayout.PageBarBounds})");
            foreach(var kind in new[]{OverlayThemeKind.Light,OverlayThemeKind.Dark})
            {
                using var form=new TokenStripForm();
                _=form.Handle;
                form.SetPresentation(waitOn);
                form.ApplyTheme(OverlayThemePalette.For(kind));
                form.ApplyLayout(onLayout);
                form.SetMeters(0.43,0.62,new GpuReading(55,62));
                form.SetTopLines([new CpuTop.TopRow("6% Claude 토큰 오버레이 · python",null,CpuTop.LogoFile("Claude"))]);
                using var bitmap=new Bitmap(form.Width,form.Height);
                form.DrawToBitmap(bitmap,new Rectangle(0,0,form.Width,form.Height));
                bitmap.Save(Path.Combine(directory,$"waiting-meters-{(kind==OverlayThemeKind.Light?"light":"dark")}.png"));
            }
        }
        Check(AutoCapsule.SplitNoteCount("캐시 만료 109.0k")==("캐시 만료","109.0k") && AutoCapsule.SplitNoteCount("캐시 만료 1.20M") is not null
            && AutoCapsule.SplitNoteCount("압축됨 · 새로 저장") is null && AutoCapsule.SplitNoteCount("캐시 47분 남음") is null
            && AutoCapsule.SplitNoteCount("캐시히트 99.1%") is null && AutoCapsule.SplitNotePercent("캐시히트 99.1%")==("캐시히트","99.1%")
            && AutoCapsule.SplitNotePercent("캐시 만료 109.0k") is null && AutoCapsule.SplitNotePercent("캐시 47분 남음") is null,
            "only a note ending in a token count is split into the count column; one ending in a share goes to the lower left");
        return new {Passed=checks.Count,Checks=checks,Cases=cases};
    }
}
