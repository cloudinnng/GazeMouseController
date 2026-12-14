namespace HeadMouse;

public class Motion
{
    public const double TrackingGap = .28;
    public string Status { get; private set; } = "等待头部";
    Vec? expected;
    double manualUntil, lastTime, followUntil, noise;
    Vec direction;
    Pose? reference, previous, earlier;

    record Pose(Vec Nose, Vec Point, Display Screen)
    {
        public bool Near(Pose other, double span) => Screen == other.Screen &&
            (Nose - other.Nose).Length <= span * .025 && (Point - other.Point).Length <= Screen.ShortSide * .07;
        public Pose Mid(Pose other) => new((Nose + other.Nose) / 2, (Point + other.Point) / 2, Screen);
    }

    void Reset()
    {
        reference = previous = earlier = null;
        followUntil = noise = 0;
        direction = default;
    }

    public void TakeOver(double time)
    {
        Reset();
        manualUntil = Math.Max(manualUntil, time + .08);
        expected = null;
        Status = "手动操作优先";
    }

    static bool Advances(Vec a, Vec b) => a.Length <= 3 * b.Length && b.Length <= 3 * a.Length &&
        a.Dot(b) > .5 * a.Length * b.Length;

    public Vec? Step(Sample? sample, Target? target, double time, Vec cursor, bool pressed, Display[] screens)
    {
        if (pressed || expected is Vec p && (p - cursor).Length >= .5) TakeOver(time);
        expected = cursor;
        if (time < manualUntil || !screens.Any(d => d.Contains(cursor)))
        {
            Reset();
            Status = "手动操作优先";
            return null;
        }
        if (sample == null || sample.Span <= 0 || target == null || !target.Point.Valid || !screens.Contains(target.Screen))
        {
            Reset();
            Status = "等待头部";
            return null;
        }

        double gap = time - lastTime;
        lastTime = time;
        if (gap > TrackingGap) Reset();
        var pose = new Pose(sample.Nose, target.Point, target.Screen);
        var prev = previous;
        var old = earlier;
        earlier = prev;
        previous = pose;
        Status = "等待转头";
        if (prev == null) return null;
        double span = sample.Span, side = pose.Screen.ShortSide;
        if (reference is not Pose origin || old == null)
        {
            if (old != null && pose.Near(prev, span) && prev.Near(old, span) && pose.Near(old, span)) reference = pose.Mid(prev);
            return null;
        }

        bool following = time < followUntil && origin.Screen == pose.Screen;
        if (following) Status = "跟随中";
        Vec step = pose.Point - prev.Point, lastStep = prev.Point - old.Point;
        Vec noseStep = pose.Nose - prev.Nose, lastNoseStep = prev.Nose - old.Nose;
        bool advancing = Advances(lastNoseStep, noseStep) && Advances(lastStep, step);
        // 近期鼻部步长的变化量反映静止时的抖动，连续转动时降低门槛。
        double variation = (noseStep - lastNoseStep).Length / span;
        noise += (Math.Min(variation, .05) - noise) * (1 - Math.Exp(-gap / .2));
        Vec noseDelta = pose.Nose - origin.Nose, shift = pose.Point - origin.Point;
        bool forward = following && direction.Dot(shift) > .75 * direction.Length * shift.Length;
        double noseLimit = span * (!forward ? Math.Max(.027, noise * 1.25) : advancing ? .006 : .014);
        double pointLimit = side * (!forward ? .04 : advancing ? .009 : .022);
        if (noseDelta.Length < noseLimit || shift.Length < pointLimit)
        {
            if (origin.Screen == pose.Screen)
            {
                double drift = 1 - Math.Exp(-gap / (following && !forward ? .08 : 1.5));
                reference = new(origin.Nose + noseDelta * drift, origin.Point + shift * drift, pose.Screen);
            }
            return null;
        }

        if (prev.Screen != pose.Screen) return null;
        var middle = pose.Mid(prev);
        if (!advancing && (!pose.Near(prev, span) || (middle.Nose - origin.Nose).Length < noseLimit ||
            (middle.Point - origin.Point).Length < pointLimit || !Advances(prev.Nose - origin.Nose, noseDelta) ||
            !Advances(prev.Point - origin.Point, shift))) return null;

        var accepted = advancing ? pose : middle;
        reference = accepted;
        if (!following && (accepted.Point - cursor).Length < pointLimit) return null;
        followUntil = time + .12;
        direction = accepted.Point - origin.Point;
        Status = "跟随中";

        double Smooth(double start, double end, double a, double b)
        {
            double travel = a * b > 0 ? Math.Min(Math.Abs(a), Math.Abs(b)) : 0;
            double speed = travel / side / Math.Max(gap, .001);
            return start + (end - start) * Math.Min(1, .2 + speed * 1.95);
        }
        var result = following && advancing
            ? new Vec(Smooth(cursor.X, pose.Point.X, lastStep.X, step.X),
                      Smooth(cursor.Y, pose.Point.Y, lastStep.Y, step.Y))
            : accepted.Point;
        var goal = pose.Screen.Clamp(result.Round());
        if (goal == cursor) return null;
        expected = goal;
        return goal;
    }
}
