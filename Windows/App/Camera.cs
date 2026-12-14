using System.Diagnostics;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Media.Capture;
using Windows.Media.Capture.Frames;
using Windows.Media.MediaProperties;
using Windows.Graphics.Imaging;
using HeadMouse;

namespace HeadMouse.App;

record CameraChoice(MediaFrameSourceGroup Group)
{
    public override string ToString() => Group.DisplayName;
}
record Reading(double Time, int Width, int Height, Sample? Sample, Bitmap? Preview, string Message, double Cost);

sealed class Camera(Action<Reading> receive) : IAsyncDisposable
{
    readonly MediaCapture capture = new();
    readonly FaceTracker tracker = new();
    readonly object gate = new();
    MediaFrameReader? reader;
    Detector? detector;
    byte[] pixels = [];
    bool stopped;
    public volatile bool Preview;
    public static double Now => Stopwatch.GetTimestamp() / (double)Stopwatch.Frequency;

    static bool ColorSource(MediaFrameSourceInfo info) => info.SourceKind == MediaFrameSourceKind.Color &&
        info.MediaStreamType is MediaStreamType.VideoPreview or MediaStreamType.VideoRecord;

    public static async Task<CameraChoice[]> ListAsync() => (await MediaFrameSourceGroup.FindAllAsync())
        .Where(g => g.SourceInfos.Any(ColorSource)).OrderByDescending(g => g.DisplayName.Contains("C930",
            StringComparison.OrdinalIgnoreCase)).Select(g => new CameraChoice(g)).ToArray();

    public async Task StartAsync(CameraChoice choice, int height)
    {
        await capture.InitializeAsync(new MediaCaptureInitializationSettings
        {
            SourceGroup = choice.Group,
            StreamingCaptureMode = StreamingCaptureMode.Video,
            MemoryPreference = MediaCaptureMemoryPreference.Cpu,
            SharingMode = MediaCaptureSharingMode.ExclusiveControl
        });
        var sources = capture.FrameSources.Values.Where(s => ColorSource(s.Info));
        var selected = sources.SelectMany(s => s.SupportedFormats
            .Where(f => f.VideoFormat != null && f.FrameRate.Denominator != 0)
            .Select(f => (Source:s, Format:f, Rate:(double)f.FrameRate.Numerator / f.FrameRate.Denominator)))
            .OrderBy(p => p.Rate < 20)
            .ThenBy(p => Math.Abs(p.Format.VideoFormat.Height - height) +
                         Math.Abs(p.Format.VideoFormat.Width - height * 16 / 9))
            .ThenBy(p => Math.Abs(p.Rate - 30)).ThenBy(p => p.Source.Info.MediaStreamType != MediaStreamType.VideoPreview)
            .FirstOrDefault();
        if (selected.Source == null) throw new InvalidOperationException("相机没有可用的彩色视频格式");
        await selected.Source.SetFormatAsync(selected.Format);
        detector = await Task.Run(() => new Detector());
        reader = await capture.CreateFrameReaderAsync(selected.Source, MediaEncodingSubtypes.Bgra8);
        reader.AcquisitionMode = MediaFrameReaderAcquisitionMode.Realtime;
        reader.FrameArrived += Arrived;
        if (await reader.StartAsync() != MediaFrameReaderStartStatus.Success)
            throw new InvalidOperationException("相机无法启动，请检查是否被占用");
    }

    void Arrived(MediaFrameReader sender, MediaFrameArrivedEventArgs args)
    {
        // 分析期间丢弃排队的帧，避免转头后延迟执行积压的移动。
        if (!Monitor.TryEnter(gate)) return;
        try
        {
            if (stopped) return;
            using var frame = sender.TryAcquireLatestFrame();
            using var image = frame?.VideoMediaFrame?.SoftwareBitmap;
            if (image == null) return;
            int w = image.PixelWidth, h = image.PixelHeight;
            var time = Now;
            if (pixels.Length != w * h * 4) pixels = new byte[checked(w * h * 4)];
            image.CopyToBuffer(pixels.AsBuffer());
            var faces = detector!.Detect(pixels,w,h);
            var sample = tracker.Select(faces,time);
            string message = sample != null ? "已锁定中央人脸" : faces.Count > 1 ? "等待确认中央人脸" : "请将脸对准中央并稳住";
            receive(new(time,w,h,sample,Preview ? Thumbnail(w,h) : null,message,Now-time));
        }
        catch (Exception e)
        {
            receive(new(Now,0,0,null,null,"读取失败，请重新打开相机 · " + e.Message,0));
        }
        finally { Monitor.Exit(gate); }
    }

    Bitmap Thumbnail(int w, int h)
    {
        var handle = GCHandle.Alloc(pixels, GCHandleType.Pinned);
        try
        {
            using var full = new Bitmap(w,h,w*4,PixelFormat.Format32bppRgb,handle.AddrOfPinnedObject());
            var thumb = new Bitmap(full,400,Math.Max(1,400*h/w));
            thumb.RotateFlip(RotateFlipType.RotateNoneFlipX);
            using var g = Graphics.FromImage(thumb);
            using Pen pen = new(Color.White,2) { DashStyle = System.Drawing.Drawing2D.DashStyle.Dash };
            g.DrawEllipse(pen,thumb.Width*.3f,thumb.Height*.2f,thumb.Width*.4f,thumb.Height*.6f);
            return thumb;
        }
        finally { handle.Free(); }
    }

    public async ValueTask DisposeAsync()
    {
        lock (gate) stopped = true;
        if (reader != null)
        {
            reader.FrameArrived -= Arrived;
            try { await reader.StopAsync(); } catch (Exception) { /* 设备断开后仍需释放会话。 */ }
            reader.Dispose();
        }
        capture.Dispose();
        detector?.Dispose();
    }
}
