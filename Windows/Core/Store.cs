using System.Security.Cryptography;
using System.Text.Json;

namespace HeadMouse;

public record Settings(string Camera, string? DisplayId, int Height);
public record Setup(string Camera, Display[] Displays, int Width, int Height);

public class Store(string directory)
{
    static readonly JsonSerializerOptions Options = new() { IgnoreReadOnlyProperties = true };

    static T? Read<T>(string path) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllBytes(path), Options); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    void Write<T>(string path, T value)
    {
        Directory.CreateDirectory(directory);
        string temp = path + "." + Guid.NewGuid().ToString("N");
        try
        {
            File.WriteAllBytes(temp, JsonSerializer.SerializeToUtf8Bytes(value, Options));
            File.Move(temp, path, true);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }

    string PathFor(Setup setup)
    {
        var digest = SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(setup, Options));
        return Path.Combine(directory, $"yunet-v1-{Convert.ToHexString(digest)}.json");
    }

    public Settings? LoadSettings() => Read<Settings>(Path.Combine(directory, "settings.json"));
    public void SaveSettings(Settings settings) => Write(Path.Combine(directory, "settings.json"), settings);

    public Profile? Load(Setup setup)
    {
        var profile = Read<Profile>(PathFor(setup));
        return profile?.Valid(setup.Displays.Length) == true ? profile : null;
    }

    public void Save(Setup setup, Profile profile)
    {
        if (!profile.Valid(setup.Displays.Length)) throw new ArgumentException("校准数据无效");
        Write(PathFor(setup), profile);
    }
}
