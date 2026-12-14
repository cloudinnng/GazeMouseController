using HeadMouse;

static void Check(bool ok, string name)
{
    if (!ok) throw new Exception(name);
    Console.WriteLine($"通过：{name}");
}

using (var detector = new Detector())
{
    Check(detector.Detect(new byte[640*360*4], 640, 360).Count == 0, "加载内置模型，空白画面无人脸");
    if (args.Length == 1)
    {
        var faces = detector.Detect(File.ReadAllBytes(args[0]), 512, 512);
        Check(faces.Count == 1 && (faces[0].Center - new Vec(.44,.24)).Length < .06 && faces[0].Sample.Span > 30,
            "公开宇航员样图检测到一张脸，位置与眼距符合预期");
    }
}

Sample SampleAt(Vec v, Vec nose = default) => new([v.X * 4, v.Y * 3, v.X + v.Y, v.X - v.Y], nose, 120);
var main = new Display("主屏", default, new(2560,1440), 0);
var left = new Display("左屏", new(-1280,253), new(1280,720), 0);
Display[] screens = [main, left];
Calibration Simulate(bool overlap = false, bool flat = false)
{
    var c = new Calibration(screens);
    for (int i = 0; i < 2500 && c.Error == null && c.Result == null; i++)
    {
        var p = Calibration.Points[c.Index];
        var v = (c.Current.Origin + p * c.Current.Size) * new Vec(1.0 / 2560, 1.0 / 1440);
        c.Add(SampleAt(flat ? default : overlap ? p : v), i * .04);
    }
    return c;
}
var pair = Simulate().Result!;
Check(pair is { Hits: 8, Error: < 10 }, "错位双屏自动校准和独立验证");
Check(Simulate(true).Error != null && Simulate(flat:true).Error != null, "拒绝跨屏重叠和固定头姿");
Check(pair.Predict(screens, SampleAt(new(-.25, .4)))?.Screen == left &&
      left.Clamp(new(1, -30)) == new Vec(-1,253), "负坐标选屏和边界");
var partial = new Calibration(screens);
for (int i = 0; i < 25; i++) partial.Add(SampleAt(default), i * .04);
partial.Add(null,1);
Check(partial.Progress > 0, "短暂丢帧保留进度");
partial.Add(null,1.5);
Check(partial.Progress == 0, "视频中断后重采当前点");

string dir = Directory.CreateTempSubdirectory().FullName;
try
{
    var store = new Store(dir);
    var setup = new Setup("摄像头", screens, 1920, 1080);
    store.Save(setup, pair);
    var restored = store.Load(setup)!;
    Check(restored.Hits == 8 && restored.Predict(screens, SampleAt(new(.5,.5))) ==
        pair.Predict(screens, SampleAt(new(.5,.5))), "保存并读取模型系数");
    Check(store.Load(setup with { Camera = "另一台" }) == null &&
        store.Load(setup with { Width = 1280 }) == null &&
        store.Load(setup with { Displays = [main, left with { Rotation = 180 }] }) == null, "配置隔离");
    File.WriteAllText(Directory.GetFiles(dir).Single(), "{}");
    Check(store.Load(setup) == null, "忽略损坏的校准");
}
finally { Directory.Delete(dir, true); }

var tracker = new FaceTracker();
Face FaceAt(double x) => new(new(x,.5), new(.14,.28), SampleAt(default), .9);
Check(tracker.Select([FaceAt(.9)], 0) == null && tracker.Select([FaceAt(.5)], .1) == null &&
    tracker.Select([FaceAt(.51)], .2) == null && tracker.Select([FaceAt(.5),FaceAt(.85)], .31) != null &&
    tracker.Select([FaceAt(.49),FaceAt(.51)], .4) == null && tracker.Select([FaceAt(.51)], .6) != null,
    "中央人脸锁定、重叠暂停和恢复");

var center = new Vec(.5,.5);
var turn = new Vec(25,-12);
var right = new Vec(.8,.25);
foreach (double fps in new double[] {20,25,30})
{
    for (int length = 1; length <= 32; length++)
    {
        Motion m = new();
        Vec pos = main.Size / 2;
        List<int> updates = [];
        for (int i = -5; i <= length + 10; i++)
        {
            var k = Math.Clamp((double)i / length, 0, 1);
            var v = center + (right - center) * k;
            if (m.Step(SampleAt(v, turn * k), new(main, main.Size * v), 10 + i / fps, pos, false, screens) is Vec goal)
            {
                if (goal.X <= pos.X || goal.Y >= pos.Y) throw new Exception("转头方向异常");
                updates.Add(i);
                pos = goal;
            }
        }
        if (updates.First() < 2 || updates.First() > Math.Max(2, Math.Ceiling(length*.13)) ||
            updates.Last() > length + 1 || (pos - right * main.Size).Length >= 22) throw new Exception("跟随误差过大");
    }
    Console.WriteLine($"通过：每秒 {fps} 帧下 32 种转头速度");
}

Motion motion = new();
var cursor = main.Size / 2;
double time = 0;
void Frame(Display d, Vec p, Vec nose, bool pressed = false)
{
    time += .04;
    cursor = motion.Step(SampleAt(p,nose), new(d,d.Origin + d.Size * p), time, cursor, pressed, screens) ?? cursor;
}
void Noise()
{
    for (int i = 0; i < 300; i++)
    {
        var wobble = Math.Sin(i * .8);
        Frame(main,center + new Vec(wobble*.23,0),new(2*wobble,-wobble));
    }
}
Noise();
Check(cursor == main.Size / 2, "启动时已有抖动不误移");
motion = new();
for (int i = 0; i < 10; i++) Frame(main,center,default);
Noise();
Check(cursor == main.Size / 2, "静止噪声不触发移动");
for (int i = 0; i < 20; i++) Frame(i%2 == 0 ? left : main,center,i%2 == 0 ? turn : default);
Check(cursor == main.Size / 2, "接缝交替预测不跳屏");
for (int i = 0; i < 8; i++) Frame(left,center,turn);
Check(cursor == left.Origin + left.Size / 2, "持续转头到达左屏");
var manual = cursor += new Vec(2,1);
for (int i = 0; i < 30; i++) Frame(main,center,default,i is > 10 and < 15);
Check(cursor == manual, "手动微调和拖动后不回弹");
time += 1;
for (int i = 0; i < 20; i++) Frame(main,right,turn);
Check(cursor == manual, "断流恢复后不补跳");
