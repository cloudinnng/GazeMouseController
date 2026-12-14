using System.Runtime.InteropServices;
using HeadMouse;
using Display = HeadMouse.Display;

namespace HeadMouse.App;

static class Desktop
{
    [StructLayout(LayoutKind.Sequential)]
    struct RawDevice
    {
        public ushort Page, Usage;
        public uint Flags;
        public IntPtr Target;
    }

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterRawInputDevices(RawDevice[] devices, uint count, uint size);
    [DllImport("user32.dll")]
    public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplaySettings(string name, int index, ref DisplayMode mode);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string name, int index, ref DisplayDevice device, int flags);

    // 仅使用宽字符版 DEVMODEW 的长度和旋转字段。
    [StructLayout(LayoutKind.Explicit, Size = 220)]
    struct DisplayMode
    {
        [FieldOffset(68)] public ushort Size;
        [FieldOffset(84)] public int Orientation;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DisplayDevice
    {
        public int Size;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Description;
        public int State;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
    }

    public static bool Observe(IntPtr window) => RegisterRawInputDevices(
        [new() {Page = 1, Usage = 2, Flags = window == 0 ? 1u : 0x100u, Target = window}],
        1, (uint)Marshal.SizeOf<RawDevice>());

    public static Display[] Screens() => Screen.AllScreens.OrderByDescending(s => s.Primary)
        .ThenBy(s => s.Bounds.X).ThenBy(s => s.Bounds.Y).DistinctBy(s => s.Bounds)
        .Select(s =>
        {
            var b = s.Bounds;
            var device = new DisplayDevice { Size = Marshal.SizeOf<DisplayDevice>() };
            string id = EnumDisplayDevices(s.DeviceName, 0, ref device, 1) && !string.IsNullOrEmpty(device.Id)
                ? device.Id : s.DeviceName;
            var mode = new DisplayMode { Size = (ushort)Marshal.SizeOf<DisplayMode>() };
            int angle = EnumDisplaySettings(s.DeviceName,-1,ref mode) ? mode.Orientation * 90 : 0;
            return new Display(id, new(b.X,b.Y), new(b.Width,b.Height), angle);
        }).ToArray();
}
