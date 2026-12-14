using HeadMouse;

namespace HeadMouse.App;

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args is ["--self-test"])
        {
            using var detector = new Detector();
            using var form = new MainWindow();
            return detector.Detect(new byte[640*360*4],640,360).Count == 0 && Desktop.Screens().Length > 0 ? 0 : 1;
        }
        using var mutex = new Mutex(true, @"Local\GazeMouseController", out bool first);
        if (!first) { MessageBox.Show("头控鼠标已经在运行，请从系统托盘打开。","头控鼠标"); return 0; }
        Application.Run(new MainWindow());
        return 0;
    }
}
