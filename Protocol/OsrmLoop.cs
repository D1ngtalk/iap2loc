using System.Diagnostics;
using System.Net;
using System.Text;
using System.Text.Json;

namespace Iap2Loc.Protocol;

/// <summary>One candidate loop produced for a single point: a label, the geometry and its length.</summary>
internal sealed record LoopCandidate(string Label, IReadOnlyList<RouteVertex> Route, double LengthMeters);

/// <summary>
/// Builds walking loops that follow real streets via the public OSRM trip service: the walk leaves the
/// point through a probe waypoint and comes back on another street. Several probe directions are tried
/// so the console can offer more than one candidate, and each candidate's radius is rescaled until the
/// round trip is close to the requested length.
///
/// OSRM is an external service; when no mirror is reachable the caller falls back to the synthetic
/// ring in <see cref="LoopRoute"/>, so the console keeps working offline.
/// </summary>
internal static class OsrmLoop
{
    private const string BaseEnv = "IAP2LOC_OSRM_BASE";
    private const int MaxPassesPerDirection = 5;
    private const int MaxPoints = 20_000;

    /// <summary>
    /// The public instance first, then the plain-HTTP form of the same host, then the German mirror
    /// pair. Networks that break TLS on these hosts (fake-IP DNS, tunnel, middlebox) still route plain
    /// HTTP through, so the HTTP entries are a real fallback rather than a duplicate.
    /// </summary>
    private static readonly string[] DefaultMirrors =
    {
        "https://router.project-osrm.org",
        "http://router.project-osrm.org",
        "https://routing.openstreetmap.de/routed-foot",
        "http://routing.openstreetmap.de/routed-foot",
    };

    /// <summary>Probe directions, so each candidate walks a different part of the neighbourhood.</summary>
    private static readonly (string Label, double Degrees)[] ProbeDirections =
    {
        ("东北", 45),
        ("东南", 135),
        ("西南", 225),
        ("西北", 315),
    };

    private static readonly Lazy<HttpClient> SharedClient = new(CreateClient);

    /// <summary>OSRM answers in microseconds when it is up; a slow answer means a relay, not the service.</summary>
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(6);

    /// <summary>Per-mirror budget for all probe directions together.</summary>
    private static readonly TimeSpan MirrorBudget = TimeSpan.FromSeconds(5);

    /// <summary>Overall budget across the mirror list.</summary>
    private static readonly TimeSpan TotalBudget = TimeSpan.FromSeconds(12);

    /// <summary>Enough choices for the console without walking every probe direction.</summary>
    private const int MaxCandidates = 3;

    private static HttpClient Client => SharedClient.Value;

    private static HttpClient CreateClient()
    {
        var handler = new HttpClientHandler();
        if (Environment.GetEnvironmentVariable("IAP2LOC_OSRM_PROXY") is { Length: > 0 } proxy &&
            Uri.TryCreate(proxy, UriKind.Absolute, out var proxyUri))
        {
            handler.Proxy = new WebProxy(proxyUri);
            handler.UseProxy = true;
        }

        var client = new HttpClient(handler) { Timeout = RequestTimeout };
        client.DefaultRequestHeaders.UserAgent.ParseAdd(OverpassLoop.UserAgent);
        return client;
    }

    /// <summary>
    /// Returns up to one candidate per probe direction, ordered by how close its length is to the target.
    /// An empty list means no mirror could help; <paramref name="error"/> then names the hosts that were
    /// tried and why each failed.
    /// </summary>
    public static IReadOnlyList<LoopCandidate> BuildOptions(
        GeoPoint origin,
        double targetMeters,
        out string? error)
    {
        error = null;
        var target = Math.Clamp(targetMeters, 150, LoopRoute.MaxLengthMeters);
        var watch = Stopwatch.StartNew();
        var failures = new List<string>();

        foreach (var mirror in RoutingEndpoint.Resolve(BaseEnv, DefaultMirrors))
        {
            if (watch.Elapsed > TotalBudget && failures.Count > 0)
            {
                failures.Add("已到等待上限，停止重试");
                break;
            }

            var candidates = BuildFromMirror(mirror, origin, target, out var reason);
            if (candidates.Count > 0)
            {
                RoutingEndpoint.Remember(BaseEnv, mirror);
                return candidates;
            }

            failures.Add($"{RoutingEndpoint.Label(mirror)}：{reason ?? "没有返回可用的闭环"}");
        }

        error = OverpassLoop.Summarize("OSRM 不可达", failures);
        return Array.Empty<LoopCandidate>();
    }

    private static IReadOnlyList<LoopCandidate> BuildFromMirror(
        string baseUrl,
        GeoPoint origin,
        double target,
        out string? error)
    {
        error = null;
        var watch = Stopwatch.StartNew();
        var candidates = new List<LoopCandidate>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        string? lastError = null;
        var transportFailures = 0;

        foreach (var direction in ProbeDirections)
        {
            if (watch.Elapsed > MirrorBudget || candidates.Count >= MaxCandidates)
            {
                break;
            }

            // A mirror that cannot be reached at all costs a second per direction; one failure before
            // any candidate exists means it is not going to help, so let the caller try the next one.
            if (transportFailures >= 1 && candidates.Count == 0)
            {
                break;
            }

            var bearing = direction.Degrees * Math.PI / 180;
            var radius = Math.Clamp(target / 2.2, 30, 8000);
            LoopCandidate? best = null;
            var bestDeviation = double.MaxValue;

            for (var pass = 0; pass < MaxPassesPerDirection && watch.Elapsed < MirrorBudget; pass++)
            {
                var probe = Geo.Offset(origin, radius, bearing);
                if (!TryTrip(baseUrl, origin, probe, out var route, out var length, out var message))
                {
                    lastError = message;
                    transportFailures++;
                    break;
                }

                transportFailures = 0;

                var deviation = Math.Abs(length - target) / target;
                if (deviation < bestDeviation)
                {
                    bestDeviation = deviation;
                    best = new LoopCandidate(direction.Label, route!, length);
                }

                if (deviation <= 0.03)
                {
                    break;
                }

                // The round trip grows roughly linearly with the probe radius.
                radius = Math.Clamp(radius * target / Math.Max(1, length), 25, 9000);
            }

            if (best is null || bestDeviation > 0.20)
            {
                continue;
            }

            // Two probe directions often snap to the same loop; keep one copy.
            if (seen.Add(Signature(best.Route)))
            {
                candidates.Add(best);
            }
        }

        if (candidates.Count == 0)
        {
            error = lastError ?? "实时路网没有返回可用的闭环";
            return Array.Empty<LoopCandidate>();
        }

        return candidates
            .OrderBy(candidate => Math.Abs(candidate.LengthMeters - target))
            .ToArray();
    }

    /// <summary>Convenience wrapper for callers that only want the closest candidate.</summary>
    public static IReadOnlyList<RouteVertex>? Build(GeoPoint origin, double targetMeters, out string? error)
    {
        var options = BuildOptions(origin, targetMeters, out error);
        return options.Count == 0 ? null : options[0].Route;
    }

    private static string Signature(IReadOnlyList<RouteVertex> route)
    {
        var builder = new StringBuilder();
        builder.Append(route.Count).Append(':');
        foreach (var index in new[] { 0, route.Count / 2, route.Count - 1 })
        {
            var point = route[index].Point;
            builder.Append(Math.Round(point.Latitude, 4)).Append(',')
                   .Append(Math.Round(point.Longitude, 4)).Append(';');
        }

        return builder.ToString();
    }

    private static bool TryTrip(
        string baseUrl,
        GeoPoint origin,
        GeoPoint probe,
        out IReadOnlyList<RouteVertex>? route,
        out double length,
        out string? error)
    {
        route = null;
        length = 0;
        error = null;

        var url = $"{baseUrl}/trip/v1/foot/{Lon(origin)},{Lat(origin)};{Lon(probe)},{Lat(probe)}" +
                  "?roundtrip=true&source=first&destination=last&geometries=geojson&overview=full";

        try
        {
            var payload = Client.GetStringAsync(url).GetAwaiter().GetResult();

            // A relay may wrap the JSON in a text envelope; start at the first object brace.
            var brace = payload.IndexOf('{');
            if (brace > 0)
            {
                payload = payload[brace..];
            }

            using var document = JsonDocument.Parse(payload);

            var code = document.RootElement.TryGetProperty("code", out var codeElement)
                ? codeElement.GetString()
                : null;
            if (!string.Equals(code, "Ok", StringComparison.Ordinal))
            {
                error = $"OSRM 返回 {code ?? "未知状态"}";
                return false;
            }

            var trip = document.RootElement.GetProperty("trips")[0];
            length = trip.GetProperty("distance").GetDouble();
            var coordinates = trip.GetProperty("geometry").GetProperty("coordinates");

            var points = new List<RouteVertex>(Math.Min(coordinates.GetArrayLength() + 1, MaxPoints));
            foreach (var coordinate in coordinates.EnumerateArray())
            {
                if (coordinate.GetArrayLength() < 2)
                {
                    continue;
                }

                var longitude = coordinate[0].GetDouble();
                var latitude = coordinate[1].GetDouble();
                if (!double.IsFinite(latitude) || !double.IsFinite(longitude) ||
                    Math.Abs(latitude) > 90 || Math.Abs(longitude) > 180)
                {
                    continue;
                }

                points.Add(new RouteVertex(new GeoPoint(
                    Math.Round(latitude, 7),
                    Math.Round(longitude, 7))));

                if (points.Count >= MaxPoints)
                {
                    break;
                }
            }

            if (points.Count < 2 || length <= 1)
            {
                error = "OSRM 返回的闭环太短";
                return false;
            }

            // Guard against a feed whose coordinates make no sense: a route with no length is useless.
            if (LoopRoute.Length(points) <= 1)
            {
                error = "OSRM 返回的坐标无法连成路径";
                return false;
            }

            // Close the ring explicitly, so a looping walk never jumps along a chord.
            var first = points[0].Point;
            var last = points[^1].Point;
            if (Math.Abs(first.Latitude - last.Latitude) > 1e-7 ||
                Math.Abs(first.Longitude - last.Longitude) > 1e-7)
            {
                points.Add(points[0]);
            }

            route = points;
            return true;
        }
        catch (Exception exception)
        {
            // The mirror list already retries, so report the transport error as it is: the caller
            // names the host and moves on to the next mirror.
            error = exception switch
            {
                TaskCanceledException => $"超时（{RequestTimeout.TotalSeconds:F0}s）",
                System.Security.Authentication.AuthenticationException => "TLS 握手被中断",
                HttpRequestException http when http.StatusCode is { } status => $"HTTP {(int)status}",
                _ => exception.Message,
            };

            return false;
        }
    }

    private static string Lat(GeoPoint point) =>
        point.Latitude.ToString("F6", System.Globalization.CultureInfo.InvariantCulture);

    private static string Lon(GeoPoint point) =>
        point.Longitude.ToString("F6", System.Globalization.CultureInfo.InvariantCulture);
}
