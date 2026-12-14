namespace HeadMouse;

public readonly record struct Vec(double X, double Y)
{
    public double Length => Math.Sqrt(X * X + Y * Y);
    public bool Valid => double.IsFinite(X) && double.IsFinite(Y);
    public static Vec operator +(Vec a, Vec b) => new(a.X + b.X, a.Y + b.Y);
    public static Vec operator -(Vec a, Vec b) => new(a.X - b.X, a.Y - b.Y);
    public static Vec operator *(Vec a, double b) => new(a.X * b, a.Y * b);
    public static Vec operator *(Vec a, Vec b) => new(a.X * b.X, a.Y * b.Y);
    public static Vec operator /(Vec a, double b) => a * (1 / b);
    public double Dot(Vec b) => X * b.X + Y * b.Y;
    public Vec Clamp(Vec low, Vec high) => new(Math.Clamp(X, low.X, high.X), Math.Clamp(Y, low.Y, high.Y));
    public Vec Round() => new(Math.Round(X, MidpointRounding.AwayFromZero), Math.Round(Y, MidpointRounding.AwayFromZero));
}

public record Display(string Id, Vec Origin, Vec Size, int Rotation)
{
    public double ShortSide => Math.Min(Size.X, Size.Y);
    public bool Contains(Vec p) => p.X >= Origin.X && p.Y >= Origin.Y &&
        p.X < Origin.X + Size.X && p.Y < Origin.Y + Size.Y;
    public Vec Clamp(Vec p) => p.Clamp(Origin, Origin + Size - new Vec(1, 1));
}

public record Target(Display Screen, Vec Point);
public record Sample(double[] Features, Vec Nose, double Span)
{
    public const int Count = 4;
    public static double Median(IEnumerable<double> values)
    {
        var v = values.Order().ToArray();
        return (v[(v.Length - 1) / 2] + v[v.Length / 2]) / 2;
    }

    public static Sample Center(List<Sample> frames) => new(
        Enumerable.Range(0, Count).Select(i => Median(frames.Select(x => x.Features[i]))).ToArray(),
        new(Median(frames.Select(x => x.Nose.X)), Median(frames.Select(x => x.Nose.Y))),
        Median(frames.Select(x => x.Span)));
}

public record HeadMap(Vec Bias, Vec[] Weights)
{
    public static readonly Vec[] Targets = [new(.5,.5), new(.08,.1), new(.5,.1), new(.92,.1),
        new(.92,.5), new(.92,.9), new(.5,.9), new(.08,.9), new(.08,.5)];
    public static readonly Vec[] Checks = [new(.28,.3), new(.72,.7), new(.72,.3), new(.28,.7)];

    // 与 macOS 版相同的岭回归。先消去各特征的均值，再求九个点的对偶方程。
    public static HeadMap Fit(IReadOnlyList<Sample> samples)
    {
        int n = Targets.Length;
        var center = new Vec(.5, .5);
        var avg = Enumerable.Range(0, Sample.Count).Select(k => samples.Take(n).Average(s => s.Features[k])).ToArray();
        var x = samples.Take(n).Select(s => s.Features.Zip(avg, (a,b) => a-b).ToArray()).ToArray();
        var matrix = new double[n,n];
        var b = Targets.Select(v => v - center).ToArray();
        for (int i = 0; i < n; i++)
            for (int j = 0; j < n; j++)
                matrix[i,j] = x[i].Zip(x[j], (a,c) => a*c).Sum() + (i == j ? .12 : 0);
        for (int i = 0; i < n; i++)
        {
            double pivot = matrix[i,i];
            for (int k = i; k < n; k++) matrix[i,k] /= pivot;
            b[i] /= pivot;
            for (int j = 0; j < n; j++)
            {
                if (i == j) continue;
                double f = matrix[j,i];
                for (int k = i; k < n; k++) matrix[j,k] -= f * matrix[i,k];
                b[j] -= b[i] * f;
            }
        }
        var weights = new Vec[Sample.Count];
        for (int k = 0; k < weights.Length; k++)
        {
            for (int i = 0; i < n; i++) weights[k] += b[i] * x[i][k];
            center -= weights[k] * avg[k];
        }
        return new(center, weights);
    }

    public Vec Predict(Sample sample)
    {
        Vec v = Bias;
        for (int i = 0; i < Weights.Length; i++) v += Weights[i] * sample.Features[i];
        return v;
    }
}

public record Profile(HeadMap[] Maps, double Error, int Hits)
{
    public bool Valid(int count) => count > 0 && Maps?.Length == count && double.IsFinite(Error) && Error >= 0 &&
        Hits >= 0 && Hits <= count * HeadMap.Checks.Length && Maps.All(m => m != null && m.Bias.Valid &&
        m.Weights?.Length == Sample.Count && m.Weights.All(v => v.Valid));

    public Target? Predict(Display[] screens, Sample sample)
    {
        if (Maps.Length != screens.Length) return null;
        Target? best = null;
        var score = (double.PositiveInfinity, double.PositiveInfinity);
        for (int i = 0; i < Maps.Length; i++)
        {
            var p = Maps[i].Predict(sample);
            if (!p.Valid) continue;
            // 优先选屏内点。两屏都命中时比较与各自中心的距离。
            var next = ((p - p.Clamp(default, new(1, 1))).Length, (p - new Vec(.5, .5)).Length);
            if (next.CompareTo(score) >= 0) continue;
            score = next;
            var d = screens[i];
            best = new(d, d.Clamp(d.Origin + p * d.Size));
        }
        return best;
    }
}

public class Calibration(Display[] screens)
{
    public static readonly Vec[] Points = [.. HeadMap.Targets, .. HeadMap.Checks];
    readonly List<Sample> frames = [], samples = [];
    readonly List<HeadMap> maps = [];
    readonly List<Sample[]> checks = [];
    double? start, last;
    double resume;
    public double Progress { get; private set; }
    public int Index => samples.Count;
    public int ScreenIndex => maps.Count;
    public Display Current => screens[ScreenIndex];
    public Profile? Result { get; private set; }
    public string? Error { get; private set; }

    void Restart()
    {
        frames.Clear();
        start = null;
        Progress = 0;
    }

    public void Add(Sample? s, double time)
    {
        if (Result != null || Error != null || time < resume) return;
        if (time - last > .25) Restart();
        if (s == null) return;
        last = time;
        start ??= time;
        double elapsed = time - start.Value;
        if (elapsed < .65) return;
        if (frames.Count > 0 && (frames[0].Nose - s.Nose).Length > .1 * frames[0].Span)
        {
            Restart();
            return;
        }
        frames.Add(s);
        Progress = Math.Min(1, Math.Min((elapsed - .65) / .70, frames.Count / 6.0));
        if (Progress < 1) return;
        samples.Add(Sample.Center(frames));
        Restart();
        if (Index != Points.Length) return;
        var map = HeadMap.Fit(samples);
        double Gap(Func<Vec,double> axis)
        {
            double Group(int sign) => Sample.Median(Enumerable.Range(0, HeadMap.Targets.Length)
                .Where(i => Math.Sign(axis(HeadMap.Targets[i]) - .5) == sign)
                .Select(i => axis(map.Predict(samples[i]))));
            return Group(1) - Group(-1);
        }
        if (Gap(v => v.X) <= .25 || Gap(v => v.Y) <= .25)
        {
            Error = "方向变化不足，请尝试左右转头、抬头和低头";
            return;
        }
        maps.Add(map);
        checks.Add(samples.Skip(HeadMap.Targets.Length).ToArray());
        samples.Clear();
        resume = time + 2;
        if (ScreenIndex == screens.Length) Validate();
    }

    void Validate()
    {
        var model = new Profile(maps.ToArray(), 0, 0);
        List<double> errors = [];
        int hits = 0;
        for (int i = 0; i < screens.Length; i++)
        {
            int correct = 0;
            var d = screens[i];
            for (int j = 0; j < HeadMap.Checks.Length; j++)
            {
                var target = model.Predict(screens, checks[i][j]);
                if (target == null) { Error = "无法预测落点，请重新校准"; return; }
                var delta = target.Point - (d.Origin + HeadMap.Checks[j] * d.Size);
                errors.Add(delta.Length);
                if (target.Screen != d) continue;
                correct++;
                if (Math.Abs(delta.X) <= 50 && Math.Abs(delta.Y) <= 16) hits++;
            }
            if (correct <= HeadMap.Checks.Length / 2) { Error = "无法区分屏幕，请重新校准"; return; }
        }
        Result = model with { Error = Sample.Median(errors), Hits = hits };
    }
}
