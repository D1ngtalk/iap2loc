using System.Net;
using System.Net.Sockets;
using System.Reflection;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using Iap2Loc.Engine;
using Iap2Loc.Protocol;
using Iap2Loc.Transport;

namespace Iap2Loc.Web;

/// <summary>
/// Minimal HTTP server for the local control page. Written on TcpListener so it needs no URL
/// reservation and no extra packages. Serves one embedded page plus a small JSON API.
/// </summary>
internal sealed class WebServer : IDisposable
{
    private static readonly JsonSerializerOptions Json = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };

    private readonly TcpListener _listener;
    private readonly CancellationTokenSource _cancellation = new();
    private readonly byte[] _index;
    private readonly SessionManager _manager;
    private readonly FavoriteStore _favorites;
    private readonly object _logGate = new();
    private readonly List<LogEntry> _log = new();
    private long _sequence;

    /// <summary>Candidates from the last generation, so a reloaded page can still offer them.</summary>
    private LoopOption[] _lastOptions = Array.Empty<LoopOption>();

    public WebServer(int port, SessionManager manager, FavoriteStore favorites)
    {
        _manager = manager;
        _favorites = favorites;
        _index = LoadIndex();
        _listener = new TcpListener(IPAddress.Parse("0.0.0.0"), port);
        _listener.Start();
        Port = ((IPEndPoint)_listener.LocalEndpoint).Port;
        Log.Emitted += OnLog;
    }

    public int Port { get; }

    public void Start()
    {
        var thread = new Thread(AcceptLoop) { IsBackground = true, Name = "web-accept" };
        thread.Start();
        Log.Ok($"控制页面：http://localhost:{Port}/");
    }

    private static byte[] LoadIndex()
    {
        var assembly = Assembly.GetExecutingAssembly();
        using var stream = assembly.GetManifestResourceStream("Iap2Loc.Web.index.html")
                           ?? throw new InvalidOperationException("embedded index.html not found");
        using var memory = new MemoryStream();
        stream.CopyTo(memory);
        return memory.ToArray();
    }

    private void OnLog(DateTime timestamp, string level, string message)
    {
        lock (_logGate)
        {
            _log.Add(new LogEntry(++_sequence, timestamp.ToString("HH:mm:ss.fff"), level, message));
            if (_log.Count > 800)
            {
                _log.RemoveRange(0, _log.Count - 800);
            }
        }
    }

    private void AcceptLoop()
    {
        while (!_cancellation.IsCancellationRequested)
        {
            TcpClient client;
            try
            {
                client = _listener.AcceptTcpClient();
            }
            catch (Exception)
            {
                return;
            }

            _ = Task.Run(() => Handle(client));
        }
    }

    private void Handle(TcpClient client)
    {
        using (client)
        {
            try
            {
                client.NoDelay = true;
                using var stream = client.GetStream();
                var request = ReadRequest(stream);
                if (request is null)
                {
                    return;
                }

                var (method, path, query, body) = request.Value;
                switch (path)
                {
                    case "/" or "/index.html":
                        Respond(stream, 200, "text/html; charset=utf-8", _index);
                        return;

                    case "/api/state":
                        RespondJson(stream, _manager.Snapshot());
                        return;

                    case "/api/devices":
                        RespondJson(stream, BluetoothDevices.GetDevices());
                        return;

                    case "/api/target" when method == "POST":
                        RespondJson(stream, ApplyTarget(body));
                        return;

                    case "/api/route/loop" when method == "POST":
                        RespondJson(stream, BuildLoop(body));
                        return;

                    case "/api/route/options":
                        RespondJson(stream, new { ok = true, options = _lastOptions });
                        return;

                    case "/api/sessions" when method == "POST":
                        RespondJson(stream, StartSession(body));
                        return;

                    case "/api/sessions/remove" when method == "POST":
                        RespondJson(stream, RemoveSession(body));
                        return;

                    case "/api/stop-all" when method == "POST":
                        _manager.StopAll();
                        RespondJson(stream, new { ok = true });
                        return;

                    case "/api/identity/rotate" when method == "POST":
                        RespondJson(stream, RotateIdentity());
                        return;

                    case "/api/favorites" when method == "POST":
                        RespondJson(stream, AddFavorite(body));
                        return;

                    case "/api/favorites":
                        RespondJson(stream, _favorites.All);
                        return;

                    case "/api/favorites/remove" when method == "POST":
                        RespondJson(stream, RemoveFavorite(body));
                        return;

                    case "/api/log":
                        var since = query.TryGetValue("since", out var raw) && long.TryParse(raw, out var value) ? value : 0;
                        RespondJson(stream, LogSince(since));
                        return;

                    default:
                        Respond(stream, 404, "text/plain; charset=utf-8", Encoding.UTF8.GetBytes("not found"));
                        return;
                }
            }
            catch (Exception ex)
            {
                try
                {
                    using var stream = client.GetStream();
                    Respond(stream, 500, "text/plain; charset=utf-8", Encoding.UTF8.GetBytes(ex.Message));
                }
                catch
                {
                    // Client already gone.
                }
            }
        }
    }

    private object ApplyTarget(string body)
    {
        var payload = Deserialize<TargetPayload>(body);
        if (payload is null)
        {
            return new { ok = false, error = "请求格式错误" };
        }

        _manager.ApplyTarget(payload.ToUpdate(), payload.Rate);
        return new { ok = true, target = _manager.Target.Snapshot() };
    }

    /// <summary>Builds a closed loop of ~DistanceMeters around one point; the console applies it as a path.</summary>
    private object BuildLoop(string body)
    {
        var payload = Deserialize<LoopPayload>(body);
        if (payload is null)
        {
            return new { ok = false, error = "请求格式错误" };
        }

        if (payload.Latitude is not { } latitude || payload.Longitude is not { } longitude ||
            double.IsNaN(latitude) || double.IsNaN(longitude) ||
            Math.Abs(latitude) > 90 || Math.Abs(longitude) > 180)
        {
            return new { ok = false, error = "请填写有效的起点经纬度" };
        }

        var target = payload.DistanceMeters ?? 1200;
        var origin = new GeoPoint(
            Geo.NormalizeLatitude(latitude),
            Geo.NormalizeLongitude(longitude));
        var mode = (payload.Engine ?? (payload.Streets == true ? "auto" : "ring")).Trim().ToLowerInvariant();
        var optionList = new List<LoopOption>();
        string? note = null;

        // Overpass first: one query returns the whole neighbourhood, so it answers in about a second
        // with several candidates. OSRM needs a probe request per direction, which is why it is the
        // second choice for "auto" and still available on its own.
        if (mode is "auto" or "overpass" or "osrm")
        {
            var order = mode == "osrm"
                ? new[] { "osrm", "overpass" }
                : new[] { "overpass", "osrm" };

            foreach (var engine in order)
            {
                if (optionList.Count > 0)
                {
                    break;
                }

                if (engine == "overpass")
                {
                    var candidates = OverpassLoop.BuildOptions(origin, target, out var reason);
                    if (candidates.Count > 0)
                    {
                        foreach (var candidate in candidates)
                        {
                            optionList.Add(BuildOption(optionList.Count, candidate.Label, "osm", candidate.Route));
                        }
                    }
                    else
                    {
                        note = Combine(note, reason ?? "Overpass 没有返回可用的闭环");
                    }

                    continue;
                }

                var streets = OsrmLoop.BuildOptions(origin, target, out var osrmReason);
                if (streets.Count > 0)
                {
                    foreach (var candidate in streets)
                    {
                        optionList.Add(BuildOption(optionList.Count, candidate.Label, "streets", candidate.Route));
                    }
                }
                else
                {
                    note = Combine(note, osrmReason ?? "OSRM 没有返回可用的闭环");
                }
            }
        }

        if (optionList.Count == 0)
        {
            var ring = LoopRoute.Build(
                latitude,
                longitude,
                target,
                payload.Vertices ?? LoopRoute.DefaultVertices);
            optionList.Add(BuildOption(0, "环形", "ring", ring));
        }

        if (note is not null)
        {
            Log.Warn($"路网生成回退：{note}");
        }

        _lastOptions = optionList.ToArray();
        var best = _lastOptions[0];

        return new
        {
            ok = true,
            engine = best.Engine,
            note,
            options = _lastOptions,
            selected = 0,
            lengthMeters = best.LengthMeters,
            points = best.Points,
            route = best.Route,
        };
    }

    private static LoopOption BuildOption(int index, string label, string engine, IReadOnlyList<RouteVertex> route)
    {
        var view = route
            .Select(vertex => new RoutePointView(
                Math.Round(vertex.Point.Latitude, 7),
                Math.Round(vertex.Point.Longitude, 7),
                vertex.Point.Altitude,
                null))
            .ToArray();

        return new LoopOption(
            index,
            label,
            engine,
            Math.Round(LoopRoute.Length(route), 1),
            view.Length,
            view);
    }

    /// <summary>One candidate the console can offer; the page picks one and applies it as the path.</summary>
    private sealed record LoopOption(
        int Index,
        string Label,
        string Engine,
        double LengthMeters,
        int Points,
        RoutePointView[] Route);

    private object StartSession(string body)
    {
        var payload = Deserialize<StartSessionPayload>(body);
        if (payload is null)
        {
            return new { ok = false, error = "请求格式错误" };
        }

        var transport = string.IsNullOrWhiteSpace(payload.Transport) ? "bt" : payload.Transport!;
        if (transport.Equals("bt", StringComparison.OrdinalIgnoreCase) && string.IsNullOrWhiteSpace(payload.Mac))
        {
            return new { ok = false, error = "请先选择设备" };
        }

        // The console field wins; otherwise the directory remembered from the last session (or from
        // --identity) is used, so a restart does not silently drop authentication.
        var identityDirectory = string.IsNullOrWhiteSpace(payload.Identity)
            ? _manager.IdentityDirectory
            : payload.Identity.Trim();
        if (!string.IsNullOrWhiteSpace(payload.Identity) &&
            !string.Equals(identityDirectory, _manager.IdentityDirectory, StringComparison.OrdinalIgnoreCase))
        {
            _manager.SetIdentityDirectory(identityDirectory);
        }

        var request = new RunRequest
        {
            Transport = transport,
            Mac = payload.Mac,
            Host = payload.Host,
            Port = payload.Port ?? 0,
            IdentityDirectory = identityDirectory,
            Rate = payload.Rate ?? 250,
            Label = string.IsNullOrWhiteSpace(payload.Label) ? (payload.Mac ?? "iPhone") : payload.Label!,
        };

        var session = _manager.Add(request);
        return new { ok = session.Error is null, error = session.Error, id = session.Id };
    }

    private object RotateIdentity()
    {
        var profile = _manager.RotateIdentity(BluetoothDevices.TryGetLocalAdapterAddress());
        return new
        {
            ok = true,
            identity = new
            {
                name = profile.Name,
                model = profile.Model,
                serial = profile.Serial,
                adapter = profile.AdapterAddress,
            },
        };
    }

    private object RemoveSession(string body)
    {
        var payload = Deserialize<IdPayload>(body);
        if (payload?.Id is not { } id)
        {
            return new { ok = false, error = "缺少 id" };
        }

        return new { ok = _manager.Remove(id) };
    }

    private object AddFavorite(string body)
    {
        var payload = Deserialize<FavoritePayload>(body);
        if (payload?.Latitude is not { } latitude || payload.Longitude is not { } longitude)
        {
            return new { ok = false, error = "缺少坐标" };
        }

        var favorite = _favorites.Add(payload.Name, latitude, longitude, payload.Altitude, payload.Accuracy);
        return new { ok = true, favorite };
    }

    private object RemoveFavorite(string body)
    {
        var payload = Deserialize<IdPayload>(body);
        return payload?.Id is { } id ? new { ok = _favorites.Remove(id) } : new { ok = false };
    }

    private object LogSince(long since)
    {
        lock (_logGate)
        {
            var entries = _log.Where(entry => entry.Id > since)
                .Select(entry => new { id = entry.Id, time = entry.Time, level = entry.Level, text = entry.Text })
                .ToArray();
            return new { last = _sequence, entries };
        }
    }

    private static T? Deserialize<T>(string body)
    {
        try
        {
            return JsonSerializer.Deserialize<T>(body, Json);
        }
        catch
        {
            return default;
        }
    }

    private static void RespondJson(NetworkStream stream, object payload) =>
        Respond(stream, 200, "application/json; charset=utf-8", JsonSerializer.SerializeToUtf8Bytes(payload, Json));

    private static void Respond(NetworkStream stream, int status, string contentType, byte[] body)
    {
        var header = new StringBuilder()
            .Append("HTTP/1.1 ").Append(status).Append(status == 200 ? " OK" : " Error").Append("\r\n")
            .Append("Content-Type: ").Append(contentType).Append("\r\n")
            .Append("Content-Length: ").Append(body.Length).Append("\r\n")
            .Append("Cache-Control: no-store\r\n")
            .Append("Connection: close\r\n\r\n")
            .ToString();

        var headerBytes = Encoding.ASCII.GetBytes(header);
        stream.Write(headerBytes, 0, headerBytes.Length);
        stream.Write(body, 0, body.Length);
        stream.Flush();
    }

    private static (string Method, string Path, Dictionary<string, string> Query, string Body)? ReadRequest(NetworkStream stream)
    {
        var buffer = new List<byte>(1024);
        var single = new byte[1];
        while (buffer.Count < 65536)
        {
            var read = stream.Read(single, 0, 1);
            if (read <= 0)
            {
                return null;
            }

            buffer.Add(single[0]);
            if (buffer.Count >= 4 &&
                buffer[^4] == '\r' && buffer[^3] == '\n' && buffer[^2] == '\r' && buffer[^1] == '\n')
            {
                break;
            }
        }

        var head = Encoding.ASCII.GetString(buffer.ToArray());
        var lines = head.Split("\r\n", StringSplitOptions.RemoveEmptyEntries);
        if (lines.Length == 0)
        {
            return null;
        }

        var parts = lines[0].Split(' ');
        if (parts.Length < 2)
        {
            return null;
        }

        var method = parts[0];
        var target = parts[1];
        var query = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var path = target;
        var question = target.IndexOf('?');
        if (question >= 0)
        {
            path = target[..question];
            foreach (var pair in target[(question + 1)..].Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var equals = pair.IndexOf('=');
                if (equals > 0)
                {
                    query[Uri.UnescapeDataString(pair[..equals])] = Uri.UnescapeDataString(pair[(equals + 1)..]);
                }
            }
        }

        var contentLength = 0;
        foreach (var line in lines.Skip(1))
        {
            var colon = line.IndexOf(':');
            if (colon > 0 && line[..colon].Trim().Equals("Content-Length", StringComparison.OrdinalIgnoreCase))
            {
                int.TryParse(line[(colon + 1)..].Trim(), out contentLength);
            }
        }

        var body = string.Empty;
        if (contentLength > 0)
        {
            var payload = new byte[contentLength];
            var offset = 0;
            while (offset < contentLength)
            {
                var read = stream.Read(payload, offset, contentLength - offset);
                if (read <= 0)
                {
                    break;
                }

                offset += read;
            }

            body = Encoding.UTF8.GetString(payload, 0, offset);
        }

        return (method, path, query, body);
    }

    public void Dispose()
    {
        Log.Emitted -= OnLog;
        _cancellation.Cancel();
        _listener.Stop();
    }

    private sealed record LogEntry(long Id, string Time, string Level, string Text);

    private static string Combine(string? note, string next) =>
        string.IsNullOrWhiteSpace(note) ? next : note + "；" + next;

    private sealed class LoopPayload
    {
        public double? Latitude { get; set; }
        public double? Longitude { get; set; }
        public double? DistanceMeters { get; set; }
        public int? Vertices { get; set; }

        /// <summary>auto (Overpass then OSRM), overpass, osrm or ring.</summary>
        public string? Engine { get; set; }

        /// <summary>Legacy switch: true means "auto".</summary>
        public bool? Streets { get; set; }
    }

    private sealed class TargetPayload
    {
        public string? Mode { get; set; }
        public List<RoutePointPayload>? Route { get; set; }
        public double? PathSpeedKmh { get; set; }
        public bool? PathLoop { get; set; }
        public double? Latitude { get; set; }
        public double? Longitude { get; set; }
        public double? Altitude { get; set; }
        public double? Accuracy { get; set; }
        public double? Speed { get; set; }
        public double? Bearing { get; set; }
        public double? JitterMeters { get; set; }
        public bool? JitterAccuracy { get; set; }
        public double? AccuracyMin { get; set; }
        public double? AccuracyMax { get; set; }
        public int? Quality { get; set; }
        public int? Satellites { get; set; }
        public bool? JitterAltitude { get; set; }
        public double? AltitudeMin { get; set; }
        public double? AltitudeMax { get; set; }
        public int? Rate { get; set; }

        /// <summary>manual, gpx, ring or streets — shown in the console next to the applied route.</summary>
        public string? RouteEngine { get; set; }

        public TargetUpdate ToUpdate() => new()
        {
            Mode = ParseMode(Mode),
            Route = ParseRoute(Route),
            PathSpeedMps = PathSpeedKmh is { } kmh ? Math.Clamp(kmh, 0.1, 180) / 3.6 : null,
            PathLoop = PathLoop,
            Latitude = Latitude,
            Longitude = Longitude,
            Altitude = Altitude,
            Accuracy = Accuracy,
            Speed = Speed,
            Bearing = Bearing,
            JitterMeters = JitterMeters,
            JitterAccuracy = JitterAccuracy,
            AccuracyMin = AccuracyMin,
            AccuracyMax = AccuracyMax,
            Quality = Quality,
            Satellites = Satellites,
            JitterAltitude = JitterAltitude,
            AltitudeMin = AltitudeMin,
            AltitudeMax = AltitudeMax,
            RouteEngine = RouteEngine,
        };

        private static TargetMode? ParseMode(string? text) => text?.Trim().ToLowerInvariant() switch
        {
            "path" or "route" => TargetMode.Path,
            "point" or "single" => TargetMode.Point,
            _ => null,
        };

        /// <summary>null keeps the current route; an empty array clears it.</summary>
        private static IReadOnlyList<RouteVertex>? ParseRoute(List<RoutePointPayload>? points)
        {
            if (points is null)
            {
                return null;
            }

            var parsed = new List<RouteVertex>(Math.Min(points.Count, LocationTarget.MaxRoutePoints));
            foreach (var point in points)
            {
                if (point.Latitude is not { } latitude || point.Longitude is not { } longitude)
                {
                    continue;
                }

                if (double.IsNaN(latitude) || double.IsNaN(longitude) ||
                    Math.Abs(latitude) > 90 || Math.Abs(longitude) > 180)
                {
                    continue;
                }

                var altitude = point.Altitude is { } value && !double.IsNaN(value) ? value : (double?)null;
                var time = point.Time is { } milliseconds && !double.IsNaN(milliseconds) && milliseconds > 0
                    ? milliseconds / 1000.0
                    : (double?)null;
                parsed.Add(new RouteVertex(new GeoPoint(latitude, longitude, altitude), time));

                if (parsed.Count >= LocationTarget.MaxRoutePoints)
                {
                    break;
                }
            }

            return parsed;
        }
    }

    private sealed class RoutePointPayload
    {
        public double? Latitude { get; set; }
        public double? Longitude { get; set; }
        public double? Altitude { get; set; }

        /// <summary>GPX timestamp in epoch milliseconds.</summary>
        public double? Time { get; set; }
    }

    private sealed class StartSessionPayload
    {
        public string? Transport { get; set; }
        public string? Mac { get; set; }
        public string? Host { get; set; }
        public int? Port { get; set; }
        public string? Identity { get; set; }
        public int? Rate { get; set; }
        public string? Label { get; set; }
    }

    private sealed class IdPayload
    {
        public string? Id { get; set; }
    }

    private sealed class FavoritePayload
    {
        public string? Name { get; set; }
        public double? Latitude { get; set; }
        public double? Longitude { get; set; }
        public double? Altitude { get; set; }
        public double? Accuracy { get; set; }
    }
}
