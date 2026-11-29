using System.Net;
using System.Text;
using System.Text.Json;

namespace Iap2Loc.Protocol;

/// <summary>
/// Builds walking loops on the real street network straight from OpenStreetMap data: one Overpass
/// query fetches the highways around the point, the ways become a graph, and each candidate is a
/// random walk out plus the shortest way back. Independent of OSRM, which is useful on networks where
/// the OSRM hosts are blocked.
///
/// IAP2LOC_OVERPASS_BASE overrides the interpreter URL (a mirror, a relay, or the local stub used by
/// the tests).
/// </summary>
internal static class OverpassLoop
{
    private const string DefaultBase = "https://overpass-api.de/api/interpreter";
    private const int MaxWays = 600;
    private const int MaxCandidates = 4;

    private static readonly Lazy<HttpClient> SharedClient = new(CreateClient);

    private static string BaseUrl =>
        Environment.GetEnvironmentVariable("IAP2LOC_OVERPASS_BASE") is { Length: > 0 } custom
            ? custom.TrimEnd('/')
            : DefaultBase;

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

        return new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };
    }

    public static IReadOnlyList<LoopCandidate> BuildOptions(
        GeoPoint origin,
        double targetMeters,
        out string? error)
    {
        error = null;
        var target = Math.Clamp(targetMeters, 200, LoopRoute.MaxLengthMeters);
        var radius = Math.Clamp(target * 0.75, 300, 5000);

        var ways = Fetch(origin, radius, out error);
        if (ways is null || ways.Count == 0)
        {
            error ??= "附近没有取到路网";
            return Array.Empty<LoopCandidate>();
        }

        var graph = Graph.Build(ways);
        var start = graph.Nearest(origin);
        if (start < 0)
        {
            error = "附近没有可以行走的道路";
            return Array.Empty<LoopCandidate>();
        }

        var candidates = new List<LoopCandidate>();
        var seen = new HashSet<string>(StringComparer.Ordinal);

        for (var attempt = 0; attempt < 40 && candidates.Count < MaxCandidates; attempt++)
        {
            var route = graph.RandomLoop(start, target, new Random(attempt * 7919 + 17));
            if (route is null)
            {
                continue;
            }

            var length = LoopRoute.Length(route);
            if (length <= 1 || Math.Abs(length - target) / target > 0.25)
            {
                continue;
            }

            if (!seen.Add(Signature(route)))
            {
                continue;
            }

            candidates.Add(new LoopCandidate($"路网 {candidates.Count + 1}", route, length));
        }

        if (candidates.Count == 0)
        {
            error ??= "路网里没有找到接近目标长度的闭环";
            return Array.Empty<LoopCandidate>();
        }

        return candidates
            .OrderBy(candidate => Math.Abs(candidate.LengthMeters - target))
            .ToArray();
    }

    private static string Signature(IReadOnlyList<RouteVertex> route)
    {
        var builder = new StringBuilder();
        builder.Append(route.Count).Append(':');
        foreach (var index in new[] { 0, route.Count / 3, route.Count * 2 / 3, route.Count - 1 })
        {
            var point = route[index].Point;
            builder.Append(Math.Round(point.Latitude, 4)).Append(',')
                   .Append(Math.Round(point.Longitude, 4)).Append(';');
        }

        return builder.ToString();
    }

    private static List<IReadOnlyList<GeoPoint>>? Fetch(GeoPoint origin, double radius, out string? error)
    {
        error = null;
        var query =
            "[out:json][timeout:25];" +
            $"way(around:{radius:F0},{Lat(origin)},{Lon(origin)})" +
            "[highway~\"^(footway|path|pedestrian|living_street|residential|service|unclassified|tertiary)$\"]" +
            $";out geom {MaxWays};";

        var url = $"{BaseUrl}?data={Uri.EscapeDataString(query)}";

        try
        {
            var payload = Client.GetStringAsync(url).GetAwaiter().GetResult();
            var brace = payload.IndexOf('{');
            if (brace > 0)
            {
                payload = payload[brace..];
            }

            using var document = JsonDocument.Parse(payload);
            if (!document.RootElement.TryGetProperty("elements", out var elements) ||
                elements.ValueKind != JsonValueKind.Array)
            {
                error = "Overpass 返回里没有 elements";
                return null;
            }

            var ways = new List<IReadOnlyList<GeoPoint>>();
            foreach (var element in elements.EnumerateArray())
            {
                if (!element.TryGetProperty("geometry", out var geometry) ||
                    geometry.ValueKind != JsonValueKind.Array)
                {
                    continue;
                }

                var points = new List<GeoPoint>(geometry.GetArrayLength());
                foreach (var node in geometry.EnumerateArray())
                {
                    if (!node.TryGetProperty("lat", out var latitudeElement) ||
                        !node.TryGetProperty("lon", out var longitudeElement))
                    {
                        continue;
                    }

                    var latitude = latitudeElement.GetDouble();
                    var longitude = longitudeElement.GetDouble();
                    if (Math.Abs(latitude) > 90 || Math.Abs(longitude) > 180)
                    {
                        continue;
                    }

                    points.Add(new GeoPoint(latitude, longitude));
                }

                if (points.Count >= 2)
                {
                    ways.Add(points);
                }
            }

            return ways;
        }
        catch (Exception exception)
        {
            error = $"Overpass 不可达：{exception.Message}";
            return null;
        }
    }

    /// <summary>Street graph: nodes are rounded coordinates, edges carry their real length.</summary>
    private sealed class Graph
    {
        private readonly List<GeoPoint> _points = new();
        private readonly List<List<(int To, double Length)>> _edges = new();
        private readonly Dictionary<(long, long), int> _index = new();

        public static Graph Build(IReadOnlyList<IReadOnlyList<GeoPoint>> ways)
        {
            var graph = new Graph();
            foreach (var way in ways)
            {
                var previous = -1;
                foreach (var point in way)
                {
                    var node = graph.Node(point);
                    if (previous >= 0 && previous != node)
                    {
                        var length = Geo.Distance(graph._points[previous], graph._points[node]);
                        if (length > 0.2)
                        {
                            graph._edges[previous].Add((node, length));
                            graph._edges[node].Add((previous, length));
                        }
                    }

                    previous = node;
                }
            }

            return graph;
        }

        public int Nearest(GeoPoint origin)
        {
            var best = -1;
            var bestDistance = double.MaxValue;
            for (var index = 0; index < _points.Count; index++)
            {
                var distance = Geo.Distance(origin, _points[index]);
                if (distance < bestDistance)
                {
                    bestDistance = distance;
                    best = index;
                }
            }

            return best;
        }

        /// <summary>Random walk outwards, then the shortest way back; both follow the ways above.</summary>
        public IReadOnlyList<RouteVertex>? RandomLoop(int start, double targetMeters, Random random)
        {
            if (_edges[start].Count == 0)
            {
                return null;
            }

            var forward = new List<int> { start };
            var length = 0.0;
            var current = start;
            var previous = -1;
            var goal = targetMeters / 2;

            for (var step = 0; step < 4000 && length < goal; step++)
            {
                var neighbours = _edges[current];
                if (neighbours.Count == 0)
                {
                    break;
                }

                var candidates = new List<(int To, double Length)>(neighbours.Count);
                foreach (var edge in neighbours)
                {
                    if (edge.To != previous)
                    {
                        candidates.Add(edge);
                    }
                }

                if (candidates.Count == 0)
                {
                    candidates.AddRange(neighbours);
                }

                var pick = candidates[random.Next(candidates.Count)];
                length += pick.Length;
                previous = current;
                current = pick.To;
                forward.Add(current);
            }

            if (length < goal * 0.5)
            {
                return null;
            }

            var back = ShortestPath(current, start);
            if (back is null || back.Count < 2)
            {
                return null;
            }

            var order = new List<int>(forward);
            for (var index = 1; index < back.Count; index++) // back[0] == current, already appended
            {
                order.Add(back[index]);
            }

            var route = new List<RouteVertex>(order.Count);
            foreach (var node in order)
            {
                var point = _points[node];
                route.Add(new RouteVertex(new GeoPoint(
                    Math.Round(point.Latitude, 7),
                    Math.Round(point.Longitude, 7))));
            }

            return route;
        }

        private List<int>? ShortestPath(int from, int to)
        {
            if (from == to)
            {
                return new List<int> { from };
            }

            var previous = new Dictionary<int, int>();
            var queue = new Queue<int>();
            var visited = new HashSet<int> { from };
            queue.Enqueue(from);

            while (queue.Count > 0)
            {
                var node = queue.Dequeue();
                foreach (var edge in _edges[node])
                {
                    if (!visited.Add(edge.To))
                    {
                        continue;
                    }

                    previous[edge.To] = node;
                    if (edge.To == to)
                    {
                        var path = new List<int> { to };
                        var cursor = to;
                        while (previous.TryGetValue(cursor, out var parent))
                        {
                            path.Add(parent);
                            cursor = parent;
                        }

                        path.Reverse();
                        return path;
                    }

                    queue.Enqueue(edge.To);
                }
            }

            return null;
        }

        private int Node(GeoPoint point)
        {
            var key = ((long)Math.Round(point.Latitude * 10_000_000), (long)Math.Round(point.Longitude * 10_000_000));
            if (_index.TryGetValue(key, out var existing))
            {
                return existing;
            }

            var index = _points.Count;
            _points.Add(point);
            _edges.Add(new List<(int To, double Length)>());
            _index[key] = index;
            return index;
        }
    }

    private static string Lat(GeoPoint point) =>
        point.Latitude.ToString("F6", System.Globalization.CultureInfo.InvariantCulture);

    private static string Lon(GeoPoint point) =>
        point.Longitude.ToString("F6", System.Globalization.CultureInfo.InvariantCulture);
}
