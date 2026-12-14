using System.Drawing.Drawing2D;
using HeadMouse;
using Display = HeadMouse.Display;

namespace HeadMouse.App;

static class Style
{
    public static readonly Color Teal = Color.FromArgb(0,115,105);
    public static readonly Color Ink = Color.FromArgb(23,45,54);
    public static readonly Color Slate = Color.FromArgb(81,101,114);
    public static readonly Color Mist = Color.FromArgb(229,245,241);
    public static Font Font(float points = 10, bool bold = false) =>
        new("Microsoft YaHei UI", points, bold ? FontStyle.Bold : FontStyle.Regular);

    public static Button Button(string text, bool primary = false)
    {
        var button = new Button
        {
            Text = text, FlatStyle = FlatStyle.Flat, BackColor = primary ? Teal : Color.White,
            ForeColor = primary ? Color.White : Ink, Cursor = Cursors.Hand,
            UseVisualStyleBackColor = false, TabStop = true
        };
        button.FlatAppearance.BorderColor = primary ? Teal : Color.FromArgb(190,207,209);
        return button;
    }
}

class LayoutMap : Control
{
    public Display[] Desktop = [], Selected = [];
    public LayoutMap() { DoubleBuffered = true; }
    protected override void OnPaint(PaintEventArgs e)
    {
        if (Desktop.Length == 0) return;
        var x = Desktop.Min(d => d.Origin.X);
        var y = Desktop.Min(d => d.Origin.Y);
        var w = Desktop.Max(d => d.Origin.X + d.Size.X) - x;
        var h = Desktop.Max(d => d.Origin.Y + d.Size.Y) - y;
        var scale = Math.Min((Width - 4) / w, (Height - 4) / h);
        for (int i = 0; i < Desktop.Length; i++)
        {
            var d = Desktop[i];
            var rect = new Rectangle((int)((d.Origin.X - x)*scale + (Width-w*scale)/2),
                (int)((d.Origin.Y - y)*scale + (Height-h*scale)/2),
                Math.Max(1,(int)(d.Size.X*scale)-2), Math.Max(1,(int)(d.Size.Y*scale)-2));
            using SolidBrush brush = new(Selected.Contains(d) ? Style.Teal : Style.Slate);
            e.Graphics.FillRectangle(brush, rect);
            if (i == 0) e.Graphics.FillRectangle(Brushes.White,rect.X+rect.Width/4,rect.Y+3,rect.Width/2,2);
            TextRenderer.DrawText(e.Graphics,(i+1).ToString(),Font,rect,Color.White,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }
    }
}

sealed class TargetWindow(Calibration state, int total, Action cancel) : Form
{
    readonly Button stop = Style.Button("取消校准",true);
    string hint = "";
    public void Present(string text)
    {
        hint = text;
        var d = state.Current;
        var bounds = new Rectangle((int)d.Origin.X,(int)d.Origin.Y,(int)d.Size.X,(int)d.Size.Y);
        if (!Visible)
        {
            DoubleBuffered = true;
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            BackColor = Style.Ink;
            ForeColor = Color.White;
            TopMost = true;
            Font = Style.Font(12,true);
            Controls.Add(stop);
            stop.Click += (_,_) => cancel();
            KeyPreview = true;
            KeyDown += (_,e) => { if (e.KeyCode == Keys.Escape) cancel(); };
            FormClosing += (_,e) => { if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; BeginInvoke(cancel); } };
            Bounds = bounds;
            Show();
        }
        if (Bounds != bounds) Bounds = bounds;
        float s = DeviceDpi/96f;
        stop.SetBounds((int)(Width*.70-65*s),Height-(int)(62*s),(int)(130*s),(int)(42*s));
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var p = Calibration.Points[state.Index];
        float s = DeviceDpi/96f;
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float radius = 23*s, x = (float)p.X*Width, y = (float)p.Y*Height;
        using Pen track = new(Color.FromArgb(83,110,120),4*s);
        using Pen arc = new(Color.Turquoise,4*s);
        var ring = new RectangleF(x-radius,y-radius,2*radius,2*radius);
        g.DrawEllipse(track,ring);
        if (state.Progress > 0) g.DrawArc(arc,ring,-90,(float)state.Progress*360);
        g.FillEllipse(Brushes.White,x-7*s,y-7*s,14*s,14*s);
        g.FillEllipse(Brushes.Black,x-2*s,y-2*s,4*s,4*s);
        string stage = state.Index < 9 ? $"校准  {state.Index+1} / 9" : $"验证  {state.Index-8} / 4";
        int top = p.Y < .2 && p.X == .5 ? (int)(y+radius+12*s) : (int)(18*s);
        TextRenderer.DrawText(g,$"屏幕  {state.ScreenIndex+1} / {total}      ·      {stage}\n{hint}",Font,
            new Rectangle(0,top,Width,(int)(82*s)),Color.White,TextFormatFlags.HorizontalCenter);
    }
}
