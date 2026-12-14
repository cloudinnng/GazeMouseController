using System.Diagnostics;
using HeadMouse;
using Display = HeadMouse.Display;

namespace HeadMouse.App;

sealed class MainWindow : Form
{
    readonly Store store = new(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "GazeMouseController"));
    readonly NotifyIcon tray = new() { Text = "头控鼠标" };
    readonly System.Windows.Forms.Timer watchdog = new() { Interval = 500 };
    readonly PictureBox preview = new() { SizeMode = PictureBoxSizeMode.Zoom, BackColor = Style.Ink };
    readonly Label status = new() { TextAlign = ContentAlignment.MiddleRight, ForeColor = Style.Teal };
    readonly Label message = new(), performance = new(), report = new(), displayText = new();
    readonly ComboBox cameras = Picker(), screens = Picker(), resolution = Picker();
    readonly Button video = Style.Button("显示预览"), power = Style.Button("打开相机");
    readonly Button calibrate = Style.Button("开始校准"), toggle = Style.Button("启动头控",true);
    readonly LayoutMap map = new();
    readonly ToolStripMenuItem trayToggle = new("启动头控");
    Camera? camera;
    Display[] desktop = [], layout = [];
    Profile? profile;
    Calibration? calibration;
    TargetWindow? overlay;
    Setup? setup;
    Motion motion = new();
    bool busy, running, autoStart, exiting, ready;
    double lastFrame, lastGood, statsStart, totalCost;
    int count, posted;
    string? lastCamera;

    static ComboBox Picker() => new() { DropDownStyle = ComboBoxStyle.DropDownList };
    CameraChoice? Selected => cameras.SelectedItem as CameraChoice;
    int HeightChoice => resolution.SelectedIndex == 1 ? 720 : 1080;
    string? ScreenId => screens.SelectedIndex > 0 ? desktop[screens.SelectedIndex - 1].Id : null;

    public MainWindow()
    {
        SuspendLayout();
        Text = "头控鼠标";
        Icon = Icon.ExtractAssociatedIcon(Environment.ProcessPath!);
        AutoScaleDimensions = new SizeF(96,96);
        AutoScaleMode = AutoScaleMode.Dpi;
        Font = Style.Font();
        ForeColor = Style.Ink;
        BackColor = Color.White;
        ClientSize = new(708,496);
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        void Put(Control c, int x, int y, int w, int h)
        {
            c.SetBounds(x,y,w,h);
            Controls.Add(c);
        }
        Put(new PictureBox { Image = Icon?.ToBitmap(), SizeMode = PictureBoxSizeMode.Zoom },24,20,40,40);
        Put(new Label { Text = Text, Font = Style.Font(17,true) },76,22,190,40);
        Put(status,251,20,433,40);
        Put(preview,24,82,240,170);
        Put(new Label {Text = "相机"},286,86,56,26);
        Put(cameras,342,82,342,30);
        Put(new Label {Text = "屏幕"},286,126,56,26);
        Put(screens,342,122,342,30);
        Put(message,286,162,398,24);
        Put(performance,286,188,398,24);
        performance.ForeColor = Style.Slate;
        Put(video,286,218,114,34);
        Put(power,412,218,114,34);
        Put(resolution,548,220,136,30);
        Put(map,24,270,240,68);
        Put(displayText,286,270,398,68);
        displayText.TextAlign = ContentAlignment.MiddleLeft;
        Put(report,24,360,374,76);
        report.BackColor = Style.Mist;
        report.Padding = new(10,0,0,0);
        report.TextAlign = ContentAlignment.MiddleLeft;
        Put(calibrate,416,374,128,46);
        Put(toggle,556,374,128,46);
        Put(new Label {Text = "视频只在本机处理。关闭窗口后在系统托盘运行，右键托盘图标可退出。", ForeColor = Style.Slate,
            Font = Style.Font(9)},24,457,566,26);
        var licenses = new LinkLabel { Text = "第三方许可",LinkColor = Style.Teal };
        Put(licenses,598,454,90,28);
        licenses.Click += (_,_) => ShowLicenses();
        var saved = store.LoadSettings();
        lastCamera = saved?.Camera;
        resolution.Items.AddRange(["1080p","720p"]);
        resolution.SelectedIndex = saved?.Height == 720 ? 1 : 0;
        RefreshLayout(saved?.DisplayId);
        cameras.SelectionChangeCommitted += async (_,_) => await ChangeCamera(true);
        resolution.SelectionChangeCommitted += async (_,_) => await ChangeCamera(camera != null);
        screens.SelectionChangeCommitted += (_,_) => SelectLayout();
        power.Click += async (_,_) => await ChangeCamera(camera == null);
        video.Click += (_,_) =>
        {
            if (camera == null) return;
            camera.Preview = !camera.Preview;
            if (!camera.Preview) ReplacePreview(null);
            UpdateButtons();
        };
        calibrate.Click += (_,_) => BeginCalibration();
        toggle.Click += (_,_) => Toggle();
        trayToggle.Click += (_,_) => Toggle();
        tray.Icon = Icon;
        tray.ContextMenuStrip = new();
        tray.ContextMenuStrip.Items.Add("显示主窗口",null,(_,_) => Restore());
        tray.ContextMenuStrip.Items.Add(trayToggle);
        tray.ContextMenuStrip.Items.Add("退出头控鼠标",null,(_,_) => Quit());
        tray.MouseClick += (_,e) => { if (e.Button == MouseButtons.Left) Restore(); };
        watchdog.Tick += (_,_) => Tick();
        Shown += async (_,_) =>
        {
            tray.Visible = true;
            watchdog.Start();
            await ChangeCamera(true,true);
        };
        ResumeLayout();
    }

    void Restore()
    {
        if (overlay != null) { overlay.Activate(); return; }
        Show();
        WindowState = FormWindowState.Normal;
        Activate();
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!exiting && e.CloseReason == CloseReason.UserClosing)
        {
            e.Cancel = true;
            CancelCalibration();
            Hide();
        }
        base.OnFormClosing(e);
    }

    async void Quit()
    {
        if (exiting) return;
        exiting = true;
        watchdog.Stop();
        CancelCalibration();
        Pause("正在退出");
        tray.Visible = false;
        Hide();
        if (!busy && camera != null) await camera.DisposeAsync();
        Close();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            watchdog.Dispose();
            tray.Dispose();
            preview.Image?.Dispose();
        }
        base.Dispose(disposing);
    }

    void RefreshLayout(string? id)
    {
        desktop = Desktop.Screens();
        screens.Items.Clear();
        screens.Items.Add($"全部显示器（{desktop.Length} 块）");
        for (int i = 0; i < desktop.Length; i++)
        {
            var d = desktop[i];
            screens.Items.Add($"{i+1} · {(i == 0 ? "主屏" : "副屏")}   {d.Size.X} × {d.Size.Y}   ({d.Origin.X}, {d.Origin.Y})");
        }
        screens.SelectedIndex = Array.FindIndex(desktop,d => d.Id == id) + 1;
        SelectLayout();
    }

    void SelectLayout()
    {
        CancelCalibration();
        Pause("等待校准");
        layout = screens.SelectedIndex > 0 ? [desktop[screens.SelectedIndex-1]] : desktop;
        map.Desktop = desktop;
        map.Selected = layout;
        map.Invalidate();
        displayText.Text = "绿色为头控范围，白线标记主屏。\n转头移动指针，鼠标或触控板可随时接管。";
        if (setup != null)
        {
            LoadProfile(setup with { Displays = layout });
            SaveSettings();
        }
        UpdateButtons();
    }

    void LoadProfile(Setup key)
    {
        setup = key;
        profile = store.Load(key);
        status.Text = profile == null ? "等待校准" : "已载入校准";
        autoStart &= profile != null;
    }

    void SaveSettings()
    {
        if (Selected == null) return;
        var saved = new Settings(Selected.Group.Id, ScreenId, HeightChoice);
        try { store.SaveSettings(saved); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { message.Text = "无法保存相机设置"; }
    }

    async Task ChangeCamera(bool open, bool first = false)
    {
        if (busy || exiting) return;
        busy = true;
        CancelCalibration();
        Pause("等待相机");
        var old = camera;
        camera = null;
        setup = null;
        profile = null;
        ready = false;
        lastGood = statsStart = 0;
        performance.Text = "";
        ReplacePreview(null);
        UpdateButtons();
        try
        {
            if (old != null) await old.DisposeAsync();
            if (!open) { message.Text = "相机已关闭"; SaveSettings(); return; }
            message.Text = "正在连接相机…";
            var wanted = Selected?.Group.Id ?? lastCamera;
            var choices = await Camera.ListAsync();
            if (exiting) return;
            cameras.Items.Clear();
            cameras.Items.AddRange(choices);
            if (choices.Length == 0) { message.Text = "未发现相机，请连接后重新打开"; return; }
            int index = Array.FindIndex(choices,c => c.Group.Id == wanted);
            if (wanted != null && index < 0)
            {
                lastCamera = null;
                message.Text = "原相机已断开，请选择其他相机";
                return;
            }
            cameras.SelectedIndex = Math.Max(0,index);
            lastCamera = Selected!.Group.Id;
            Camera? next = null;
            next = new Camera(frame => Post(next!,frame));
            camera = next;
            autoStart = first;
            lastFrame = Camera.Now + 5;
            await next.StartAsync(Selected!, HeightChoice);
            SaveSettings();
        }
        catch (Exception e)
        {
            if (camera != null) await camera.DisposeAsync();
            camera = null;
            autoStart = false;
            status.Text = "相机未启动";
            message.Text = e switch
            {
                UnauthorizedAccessException => "请在 Windows 隐私设置中允许桌面应用访问相机",
                TypeInitializationException or DllNotFoundException => "请安装微软 Visual C++ x64 运行库后重试",
                _ => e.GetBaseException().Message
            };
        }
        finally { busy = false; UpdateButtons(); }
    }

    void ReplacePreview(Bitmap? image)
    {
        var old = preview.Image;
        preview.Image = image;
        old?.Dispose();
    }

    void Post(Camera source, Reading frame)
    {
        if (Interlocked.Exchange(ref posted,1) != 0) { frame.Preview?.Dispose(); return; }
        try
        {
            BeginInvoke(() =>
            {
                Interlocked.Exchange(ref posted,0);
                if (camera != source || exiting || Camera.Now - frame.Time > .15)
                {
                    frame.Preview?.Dispose();
                    return;
                }
                if (source.Preview) ReplacePreview(frame.Preview);
                else frame.Preview?.Dispose();
                Receive(frame);
            });
        }
        catch (InvalidOperationException) { frame.Preview?.Dispose(); Interlocked.Exchange(ref posted,0); }
    }

    void Tick()
    {
        if (!desktop.SequenceEqual(Desktop.Screens())) RefreshLayout(ScreenId);
        if (camera == null || busy || Camera.Now - lastFrame < 3) return;
        ready = false;
        statsStart = 0;
        performance.Text = "";
        message.Text = "等待视频恢复，请检查连接或重新打开相机";
        if (running) status.Text = "等待视频恢复";
        overlay?.Present(message.Text);
        UpdateButtons();
    }

    void Receive(Reading f)
    {
        lastFrame = f.Time;
        message.Text = f.Message;
        if (f.Width > 0 && (setup == null || setup.Width != f.Width || setup.Height != f.Height))
        {
            if (setup != null) { CancelCalibration(); Pause("相机分辨率已变更"); }
            LoadProfile(new(Selected!.Group.Id, layout, f.Width, f.Height));
        }
        if (statsStart == 0) { statsStart = f.Time; count = 0; totalCost = 0; }
        count++;
        totalCost += f.Cost;
        if (f.Time - statsStart >= 1)
        {
            performance.Text = $"{f.Width} × {f.Height}   ·   {(count-1)/(f.Time-statsStart):F1} 帧/秒   ·   {totalCost*1000/count:F1} 毫秒/帧";
            statsStart = 0;
        }
        if (f.Sample != null) lastGood = f.Time;
        ready = lastGood > 0 && f.Time - lastGood < Motion.TrackingGap;
        if (calibration != null) Calibrate(f);
        else
        {
            if (autoStart && ready && !busy) Toggle();
            if (running && profile != null) MovePointer(f);
        }
        UpdateButtons();
    }

    void BeginCalibration()
    {
        if (!ready || running || setup == null || layout.Length == 0) return;
        Pause("校准中");
        calibration = new(layout);
        overlay = new(calibration,layout.Length,CancelCalibration);
        overlay.Present("脸转向圆点并稳住，等待圆环填满");
        UpdateButtons();
    }

    void Calibrate(Reading f)
    {
        var state = calibration!;
        state.Add(f.Sample,f.Time);
        if (state.Result == null && state.Error == null)
        {
            overlay!.Present(f.Sample != null ? "脸转向圆点并稳住，等待圆环填满" : f.Message);
            return;
        }
        CancelCalibration();
        if (state.Error != null) { status.Text = state.Error; return; }
        try
        {
            store.Save(setup!,state.Result!);
            profile = state.Result;
            status.Text = "校准已保存";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException)
        { status.Text = "校准保存失败，请检查存储空间"; }
    }

    void CancelCalibration()
    {
        if (overlay == null) return;
        overlay.Dispose();
        overlay = null;
        calibration = null;
        status.Text = profile == null ? "等待校准" : "已暂停";
        UpdateButtons();
    }

    void Pause(string reason)
    {
        autoStart = false;
        if (running) Desktop.Observe(0);
        running = false;
        status.Text = reason;
        UpdateButtons();
    }

    void Toggle()
    {
        if (running) { Pause("已暂停"); return; }
        if (!ready || profile == null || calibration != null || busy) return;
        autoStart = false;
        if (!Desktop.Observe(Handle)) { status.Text = "无法监听鼠标操作，头控未启动"; return; }
        motion = new();
        running = true;
        status.Text = "等待转头";
        UpdateButtons();
    }

    protected override void WndProc(ref Message m)
    {
        // WM_INPUT 只监听物理鼠标，不截获或改写系统输入。
        if (m.Msg == 0x00FF && running) motion.TakeOver(Camera.Now);
        if (m.Msg == 0x007E && desktop is { Length: > 0 } && !exiting)
        {
            Pause("屏幕布局已变更");
            CancelCalibration();
            BeginInvoke(() => RefreshLayout(ScreenId));
        }
        base.WndProc(ref m);
    }

    void MovePointer(Reading frame)
    {
        var p = Cursor.Position;
        var target = frame.Sample == null ? null : profile!.Predict(layout,frame.Sample);
        var goal = motion.Step(frame.Sample,target,frame.Time,new(p.X,p.Y),MouseButtons != MouseButtons.None,layout);
        status.Text = motion.Status;
        if (goal == null) return;
        if (MouseButtons != MouseButtons.None || Cursor.Position != p) { motion.TakeOver(Camera.Now); return; }
        if (!Desktop.SetCursorPos((int)goal.Value.X,(int)goal.Value.Y)) Pause("系统未能移动指针");
    }

    void UpdateButtons()
    {
        bool free = !busy && calibration == null;
        cameras.Enabled = screens.Enabled = power.Enabled = free;
        resolution.Enabled = free && !running;
        video.Enabled = free && camera != null;
        power.Text = camera == null ? "打开相机" : "关闭相机";
        video.Text = camera?.Preview == true ? "隐藏预览" : "显示预览";
        calibrate.Enabled = free && !running && ready && setup != null && layout.Length > 0;
        calibrate.Text = profile == null ? "开始校准" : "重新校准";
        toggle.Enabled = trayToggle.Enabled = free && (running || ready && profile != null);
        toggle.Text = trayToggle.Text = running ? "暂停" : "启动头控";
        report.Text = profile == null ? $"共 {layout.Length} 块屏幕，每屏 9 点校准、4 点验证\n脸依次转向圆点并稳住，等待自动采样" :
            $"中位误差  {profile.Error:F0} 像素\n100 × 32 像素命中  {profile.Hits} / {4*layout.Length}";
    }

    void ShowLicenses()
    {
        using var dialog = new Form { Text = "第三方许可", Size = new(660,510), StartPosition = FormStartPosition.CenterParent };
        var text = new TextBox { ReadOnly = true, Multiline = true, ScrollBars = ScrollBars.Vertical, Dock = DockStyle.Fill,
            MaxLength = 0 };
        var app = typeof(Program).Assembly;
        var core = typeof(Detector).Assembly;
        var notes = new System.Text.StringBuilder();
        foreach (var assembly in new[] {core,app})
        foreach (var name in assembly.GetManifestResourceNames().Where(n => n.EndsWith(".LICENSE") || n.StartsWith("Notices.")))
        {
            using var reader = new StreamReader(assembly.GetManifestResourceStream(name)!);
            notes.AppendLine(name).AppendLine(reader.ReadToEnd()).AppendLine();
        }
        text.Text = notes.ToString().ReplaceLineEndings();
        dialog.Controls.Add(text);
        dialog.ShowDialog(this);
    }
}
