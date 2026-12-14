using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace HeadMouse;

public record Face(Vec Center, Vec Size, Sample Sample, double Score)
{
    public double Overlap(Face b)
    {
        var a0 = Center - Size / 2;
        var a1 = Center + Size / 2;
        var b0 = b.Center - b.Size / 2;
        var b1 = b.Center + b.Size / 2;
        double area = Math.Max(0, Math.Min(a1.X,b1.X) - Math.Max(a0.X,b0.X)) *
                      Math.Max(0, Math.Min(a1.Y,b1.Y) - Math.Max(a0.Y,b0.Y));
        return area / (Size.X * Size.Y + b.Size.X * b.Size.Y - area);
    }
}

public sealed class Detector : IDisposable
{
    const int Side = 640, Plane = Side * Side;
    readonly InferenceSession session;
    readonly float[] input = new float[3 * Plane];
    readonly NamedOnnxValue[] values;

    public Detector()
    {
        OrtEnv.Instance().DisableTelemetryEvents();
        using var options = new SessionOptions { IntraOpNumThreads = Math.Min(4, Environment.ProcessorCount) };
        using var stream = typeof(Detector).Assembly.GetManifestResourceStream("Core.yunet.onnx")!;
        var bytes = new byte[stream.Length];
        stream.ReadExactly(bytes);
        session = new(bytes, options);
        values = [NamedOnnxValue.CreateFromTensor("input", new DenseTensor<float>(input, [1, 3, Side, Side]))];
    }

    public void Dispose() => session.Dispose();

    // 等比缩放，黑边居中填充。模型输入按蓝、绿、红三个平面排列。
    public List<Face> Detect(byte[] bgra, int width, int height)
    {
        if (width <= 0 || height <= 0 || bgra.LongLength < 4L * width * height)
            throw new ArgumentException("视频帧大小不正确");
        double scale = (double)Side / Math.Max(width, height);
        int w = (int)Math.Round(width * scale), h = (int)Math.Round(height * scale);
        int dx = (Side - w) / 2, dy = (Side - h) / 2;
        Array.Clear(input);
        for (int y = 0; y < h; y++)
        {
            int row = (y * height / h) * width;
            int dest = (dy + y) * Side + dx;
            for (int x = 0; x < w; x++, dest++)
            {
                int src = (row + x * width / w) * 4;
                input[dest] = bgra[src];
                input[dest + Plane] = bgra[src + 1];
                input[dest + Plane * 2] = bgra[src + 2];
            }
        }
        using var outputs = session.Run(values);
        var data = outputs.ToDictionary(v => v.Name, v => ((DenseTensor<float>)v.AsTensor<float>()).Buffer);
        List<Face> candidates = [];
        foreach (int stride in new[] { 8, 16, 32 })
        {
            var cls = data[$"cls_{stride}"].Span;
            var obj = data[$"obj_{stride}"].Span;
            var box = data[$"bbox_{stride}"].Span;
            var kps = data[$"kps_{stride}"].Span;
            for (int i = 0; i < cls.Length; i++)
            {
                double score = Math.Sqrt(Math.Clamp(cls[i], 0, 1) * Math.Clamp(obj[i], 0, 1));
                if (!(score >= .75)) continue;
                int col = i % (Side / stride), row = i / (Side / stride);
                Vec Pixel(double x, double y) => new((col + x) * stride - dx, (row + y) * stride - dy);
                Vec center = Pixel(box[i*4], box[i*4+1]) * new Vec(1.0/w, 1.0/h);
                Vec size = new(Math.Exp(box[i*4+2]) * stride / w, Math.Exp(box[i*4+3]) * stride / h);
                var pts = new Vec[5];
                for (int j = 0; j < 5; j++) pts[j] = Pixel(kps[i*10+j*2], kps[i*10+j*2+1]);
                var sample = Measure(pts);
                if (sample != null && center.Valid && size.Valid) candidates.Add(new(center, size, sample, score));
            }
        }
        List<Face> faces = [];
        foreach (var face in candidates.OrderByDescending(f => f.Score))
            if (faces.All(b => b.Overlap(face) < .3)) faces.Add(face);
        return faces;
    }

    // 以双眼连线为横轴，以眼距为单位，消除平移、距离和侧倾的影响。
    static Sample? Measure(Vec[] p)
    {
        var eye = p[1] - p[0];
        double span = eye.Length;
        if (span < 14 || !p.All(v => v.Valid)) return null;
        var u = eye / span;
        var v = new Vec(-u.Y, u.X);
        var eyes = (p[0] + p[1]) / 2;
        var mouth = (p[3] + p[4]) / 2;
        if ((mouth - eyes).Dot(v) < .35 * span) return null;
        var a = (p[2] - eyes) / span;
        var b = (p[2] - mouth) / span;
        return new([a.Dot(u) * 7, a.Dot(v) * 12, b.Dot(u) * 7, b.Dot(v) * 12], p[2], span);
    }
}

public class FaceTracker
{
    Face? tracked, pending;
    double lastSeen, lastFrame, since;
    int count;

    static double Distance(Face f) => new Vec((f.Center.X - .5) / .20, (f.Center.Y - .5) / .30).Length;
    static bool Matches(Face f, Face prev)
    {
        var d = f.Center - prev.Center;
        return new Vec(d.X / prev.Size.X, d.Y / prev.Size.Y).Length < .40 &&
            f.Size.X / prev.Size.X is >= .75 and <= 1.33 && f.Size.Y / prev.Size.Y is >= .75 and <= 1.33;
    }

    public Sample? Select(List<Face> faces, double time)
    {
        if (time - lastFrame > Motion.TrackingGap) pending = null;
        lastFrame = time;
        if (time - lastSeen > .8) tracked = null;
        if (tracked != null)
        {
            var nearby = faces.Where(f => Distance(f) <= 1.15 && Matches(f, tracked)).ToArray();
            if (nearby.Length != 1) return null;
            lastSeen = time;
            tracked = nearby[0];
            return tracked.Sample;
        }
        var candidates = faces.Where(f => f.Size.X >= .06 && f.Size.Y >= .08 && Distance(f) <= 1)
            .OrderBy(Distance).ToArray();
        if (candidates.Length == 0 || candidates.Length > 1 && Distance(candidates[1]) - Distance(candidates[0]) <= .15)
        {
            pending = null;
            return null;
        }
        var best = candidates[0];
        if (pending == null || !Matches(best, pending))
        {
            pending = best;
            since = time;
            count = 1;
            return null;
        }
        if (++count < 3 || time - since < .18) return null;
        pending = null;
        tracked = best;
        lastSeen = time;
        return best.Sample;
    }
}
