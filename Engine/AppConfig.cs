using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;
using Iap2Loc.Protocol;

namespace Iap2Loc.Engine;

/// <summary>
/// The single file next to the executable: accessory identity and saved points.
///
/// The serial rotates on every start, because iOS keeps per-accessory location state and drops
/// fixes from an accessory whose last known position is far away. The Bluetooth address is
/// generated once and then reused, so the link still belongs to the same paired device.
/// </summary>
internal sealed class AppConfig
{
    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    private readonly object _gate = new();

    public bool RandomizeIdentity { get; set; } = true;

    public bool RandomizeAdapter { get; set; } = true;

    public AccessoryProfile Accessory { get; set; } = AccessoryProfile.Default;

    public List<Favorite> Favorites { get; set; } = new();

    /// <summary>
    /// Directory holding identity.pk8 + certificate.p7b. The console asks for it once; keeping it here
    /// means a restart does not silently drop authentication. Null or blank means "no material", and
    /// then the link still identifies but never authenticates.
    /// </summary>
    public string? IdentityDirectory { get; set; }

    /// <summary>Runtime switch for --fixed-identity; never written to the file.</summary>
    [JsonIgnore]
    public bool RotateIdentityOnStart { get; set; } = true;

    /// <summary>Runtime switch for --fixed-adapter; never written to the file.</summary>
    [JsonIgnore]
    public bool UseAdapterOverride { get; set; } = true;

    [JsonIgnore]
    public AccessoryProfile EffectiveProfile =>
        RandomizeAdapter && UseAdapterOverride ? Accessory : Accessory with { AdapterAddress = null };

    [JsonIgnore]
    public string FilePath { get; private set; } = DefaultPath;

    /// <summary>
    /// iap2loc.json next to the executable; on macOS ~/Library/Application Support/iap2loc,
    /// because files written into a signed .app bundle break its signature.
    /// </summary>
    public static string DefaultPath => OperatingSystem.IsMacOS()
        ? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "iap2loc", "iap2loc.json")
        : Path.Combine(AppContext.BaseDirectory, "iap2loc.json");

    public static AppConfig Load(string? path)
    {
        var config = new AppConfig
        {
            FilePath = string.IsNullOrWhiteSpace(path) ? DefaultPath : Path.GetFullPath(path),
        };

        try
        {
            if (!File.Exists(config.FilePath))
            {
                return config;
            }

            var loaded = JsonSerializer.Deserialize<AppConfig>(File.ReadAllText(config.FilePath), Json);
            if (loaded is null)
            {
                return config;
            }

            loaded.FilePath = config.FilePath;
            loaded.Accessory = (loaded.Accessory ?? AccessoryProfile.Default).Sanitize();
            loaded.Favorites ??= new List<Favorite>();
            loaded.IdentityDirectory = NormalizeIdentityDirectory(loaded.IdentityDirectory);
            return loaded;
        }
        catch (Exception ex)
        {
            Log.Warn($"配置文件无法读取，改用默认值：{ex.Message}");
            return config;
        }
    }

    /// <summary>Rotates the identity and fills in the adapter address on first run, then persists both.</summary>
    public void PrepareForRun(byte[]? localAdapter)
    {
        lock (_gate)
        {
            if (RandomizeIdentity && RotateIdentityOnStart)
            {
                Accessory = Accessory.Rotate();
            }

            if (RandomizeAdapter && UseAdapterOverride && Accessory.AdapterOverride() is null)
            {
                Accessory = Accessory with { AdapterAddress = AccessoryProfile.RandomAdapterAddress(localAdapter) };
            }

            Log.Info($"配置 {FilePath}");
            Log.Info($"配件身份 {EffectiveProfile.Serial}，蓝牙地址 {EffectiveProfile.AdapterAddress ?? "本机"}");
            SaveLocked();
        }
    }

    /// <summary>Rotates the identity and the reported adapter address together, then persists both.</summary>
    public AccessoryProfile RotateIdentity(byte[]? localAdapter)
    {
        lock (_gate)
        {
            var next = Accessory.Rotate();
            if (RandomizeAdapter && UseAdapterOverride)
            {
                next = next with { AdapterAddress = AccessoryProfile.RandomAdapterAddress(localAdapter) };
            }

            Accessory = next;
            SaveLocked();
            return EffectiveProfile;
        }
    }

    public void Save()
    {
        lock (_gate)
        {
            SaveLocked();
        }
    }

    public IReadOnlyList<Favorite> FavoritesSnapshot()
    {
        lock (_gate)
        {
            return Favorites.ToArray();
        }
    }

    /// <summary>Remembers the MFi directory so the next start authenticates without asking again.</summary>
    public void SetIdentityDirectory(string? directory)
    {
        var normalized = NormalizeIdentityDirectory(directory);
        lock (_gate)
        {
            if (string.Equals(IdentityDirectory, normalized, StringComparison.OrdinalIgnoreCase))
            {
                return;
            }

            IdentityDirectory = normalized;
            SaveLocked();
        }
    }

    private static string? NormalizeIdentityDirectory(string? directory) =>
        string.IsNullOrWhiteSpace(directory) ? null : directory.Trim();

    public Favorite AddFavorite(string? name, double latitude, double longitude, double? altitude, double? accuracy)
    {
        var label = string.IsNullOrWhiteSpace(name) ? $"{latitude:F4}, {longitude:F4}" : name.Trim();
        var favorite = new Favorite(
            Guid.NewGuid().ToString("N")[..8], label, latitude, longitude, altitude, accuracy);

        lock (_gate)
        {
            Favorites.Insert(0, favorite);
            if (Favorites.Count > 200)
            {
                Favorites.RemoveRange(200, Favorites.Count - 200);
            }

            SaveLocked();
        }

        return favorite;
    }

    public bool RemoveFavorite(string id)
    {
        lock (_gate)
        {
            var removed = Favorites.RemoveAll(item => item.Id == id) > 0;
            if (removed)
            {
                SaveLocked();
            }

            return removed;
        }
    }

    private void SaveLocked()
    {
        try
        {
            var directory = Path.GetDirectoryName(FilePath);
            if (!string.IsNullOrEmpty(directory))
            {
                Directory.CreateDirectory(directory);
            }

            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Json));
        }
        catch (Exception ex)
        {
            Log.Warn($"配置保存失败（{FilePath}）：{ex.Message}");
        }
    }
}
