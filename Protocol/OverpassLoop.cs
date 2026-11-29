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
/// IAP2LOC_OVERPASS_BASE overrides the interpreter URL with a comma separated mirror list (a mirror,
/// a relay, or the local stub used by the tests); the mirrors are tried in order until one answers.
/// </summary>
internal static class OverpassLoop
{
    private const string BaseEnv = "IAP2LOC_OVERPASS_BASE";
    private const int MaxWays = 1500;
    private const int MaxCandidates = 4;

    /// <summary>
    /// The public interpreter comes first, then mirrors on other continents. The main instance
    /// rejects automated clients with 406 and is regularly at capacity, so a second and third URL are
    /// not decoration: without them the feature degrades to the synthetic ring on most days.
    /// </summary>
    private static readonly string[] DefaultMirrors =
    {
        "https://overpass-api.de/api/interpreter",
        "https://overpass.openstreetmap.fr/api/interpreter",
        "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
    };

    private static readonly Lazy<HttpClient> SharedClient = new(CreateClient);

    /// <summary>
    /// Per-mirror budget: a healthy interpreter answers a neighbourhood query in a few seconds. The
    /// main instance is regularly at capacity and then simply hangs, so this stays short enough that
    /// the next mirror is reached quickly.
    /// </summary>
    private static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(8);

    /// <summary>Stop walking the mirror list once the console has waited long enough.</summary>
    private static readonly TimeSpan TotalBudget = TimeSpan.FromSeconds(30);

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

        var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(20) };

        // Every public Overpass instance keys its policy off these headers: without a meaningful
        // User-Agent the main instance answers 406, private.coffee 429, and the French mirror 403.
        client.DefaultRequestHeaders.UserAgent.ParseAdd(UserAgent);
        client.DefaultRequestHeaders.Accept.ParseAdd("application/json");
        return client;
    }

    /// <summary>Identifies the client, which the Overpass usage policy asks for.</summary>
    internal const string UserAgent = "iap2loc/1.0 (+https://github.com/D1ngtalk/iap2loc)";

    /// <summary>
    /// Returns up to <see cref="MaxCandidates"/> loops on the real street network, ordered by how close
    /// their length is to the target. An empty list means no mirror could help; <paramref name="error"/>
    /// then names the hosts that were tried and why each failed.
    /// </summary>
    public static IReadOnlyList<LoopCandidate> BuildOptions(
        GeoPoint origin,
        double targetMeters,
        out string? error)
    {
        error = null;
        var target = Math.Clamp(targetMeters, 200, LoopRoute.MaxLengthMeters);

        // The way cap is on the number of ways, not on the area, so a tighter box around the point
        // returns the same count of streets over less ground: a denser, better connected graph. A loop
        // of length L needs a network spanning roughly L/3, which is what this radius provides.
        var radius = Math.Clamp(target * 0.40, 350, 3500);

        var failures = new List<string>();
        var watch = System.Diagnostics.Stopwatch.StartNew();
        foreach (var mirror in RoutingEndpoint.Resolve(BaseEnv, DefaultMirrors))
        {
            if (watch.Elapsed > TotalBudget && failures.Count > 0)
            {
                failures.Add("已到等待上限，停止重试");
                break;
            }

            var ways = Fetch(mirror, origin, radius, out var reason);
            if (ways is null || ways.Count == 0)
            {
                failures.Add($"{RoutingEndpoint.Label(mirror)}：{reason ?? "没有取到路网"}");
                continue;
            }

            var candidates = BuildFrom(ways, origin, target, out var buildError);
            if (candidates.Count == 0)
            {
                // The data arrived, so another mirror would return the same streets: stop here.
                error = $"Overpass 数据里没有闭环：{buildError}";
                return Array.Empty<LoopCandidate>();
            }

            RoutingEndpoint.Remember(BaseEnv, mirror);
            return candidates;
        }

        error = Summarize("Overpass 不可达", failures);
        return Array.Empty<LoopCandidate>();
    }

    /// <summary>
    /// Overpass returns a capped, id-ordered slice of the ways around the point, so the graph comes back
    /// in fragments: the node closest to the point is often a stub a few metres away whose whole
    /// component is one 100 m block. Walking that fragment can never produce a kilometre loop, so the
    /// start is the closest node of the largest component instead.
    /// </summary>
    internal static IReadOnlyList<LoopCandidate> BuildFrom(
        IReadOnlyList<IReadOnlyList<GeoPoint>> ways,
        GeoPoint origin,
        double target,
        out string? error)
    {
        error = null;
        var graph = Graph.Build(ways);
        var component = graph.LargestComponent();
        var start = graph.Nearest(origin, component);
        if (start < 0)
        {
            error = "附近没有可以行走的道路";
            return Array.Empty<LoopCandidate>();
        }

        // The way back is a shortest path, so a fixed outward goal yields wildly different totals:
        // walking out 600 m and returning 200 m gives an 800 m loop. Cycling the goal and the seed
        // covers both a straight out-and-back and a winding walk.
        var ratios = new[] { 0.45, 0.62, 0.78, 0.90, 0.98 };
        var found = new List<(LoopCandidate Candidate, double Deviation)>();
        var seen = new HashSet<string>(StringComparer.Ordinal);

        for (var attempt = 0; attempt < 60; attempt++)
        {
            var ratio = ratios[attempt % ratios.Length];
            var seed = attempt / ratios.Length;
            var route = graph.RandomLoop(start, target * ratio, new Random(seed * 7919 + 17));
            if (route is null)
            {
                continue;
            }

            var length = LoopRoute.Length(route);
            var deviation = Math.Abs(length - target) / target;
            if (length <= 1 || deviation > 0.28)
            {
                continue;
            }

            // Walking a 5 m stub back and forth also accumulates hundreds of metres. A real walk
            // covers ground, so the route must span a sane fraction of the distance it claims.
            if (!Covers(route, length))
            {
                continue;
            }

            if (!seen.Add(Signature(route)))
            {
                continue;
            }

            found.Add((new LoopCandidate($"路网 {found.Count + 1}", route, length), deviation));
        }

        if (found.Count == 0)
        {
            error = $"附近路网连不成 {target:F0} m 的闭环（最大连通块 {component.Count} 个路口）";
            return Array.Empty<LoopCandidate>();
        }

        // Prefer loops within 15% of the request; only widen to the 25% tolerance when the street
        // layout leaves nothing closer, so the console does not silently offer a 950 m "1200 m" walk.
        var close = found.Where(entry => entry.Deviation <= 0.15).ToList();
        var chosen = close.Count > 0 ? close : found.Where(entry => entry.Deviation <= 0.25).ToList();
        if (chosen.Count == 0)
        {
            chosen = found;
        }

        return chosen
            .OrderBy(entry => entry.Deviation)
            .Take(MaxCandidates)
            .Select((entry, index) => entry.Candidate with { Label = $"路网 {index + 1}" })
            .ToArray();
    }

    /// <summary>
    /// Whether the route actually travels: the bounding box of the points has to reach at least 15% of
    /// the walked length. A path that only paces up and down a short stub fails this, a real loop or a
    /// straight out-and-back passes.
    /// </summary>
    internal static bool Covers(IReadOnlyList<RouteVertex> route, double lengthMeters)
    {
        if (route.Count < 2 || lengthMeters <= 0)
        {
            return false;
        }

        double minLat = double.MaxValue, maxLat = double.MinValue;
        double minLon = double.MaxValue, maxLon = double.MinValue;
        foreach (var vertex in route)
        {
            minLat = Math.Min(minLat, vertex.Point.Latitude);
            maxLat = Math.Max(maxLat, vertex.Point.Latitude);
            minLon = Math.Min(minLon, vertex.Point.Longitude);
            maxLon = Math.Max(maxLon, vertex.Point.Longitude);
        }

        var diagonal = Geo.Distance(new GeoPoint(minLat, minLon), new GeoPoint(maxLat, maxLon));
        return diagonal >= Math.Max(30, lengthMeters * 0.15);
    }

    /// <summary>One line for the console: the first failures, so the note stays readable.</summary>
    internal static string Summarize(string prefix, IReadOnlyList<string> failures)
    {
        if (failures.Count == 0)
        {
            return prefix;
        }

        var text = string.Join("；", failures.Take(2));
        if (failures.Count > 2)
        {
            text += $"；另有 {failures.Count - 2} 个镜像失败";
        }

        return text.Length > 180 ? text[..180] + "…" : text;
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

    private static List<IReadOnlyList<GeoPoint>>? Fetch(
        string baseUrl,
        GeoPoint origin,
        double radius,
        out string? error)
    {
        error = null;
        var query =
            "[out:json][timeout:20];" +
            $"way(around:{radius:F0},{Lat(origin)},{Lon(origin)})" +
            "[highway~\"^(footway|path|pedestrian|living_street|residential|service|unclassified|tertiary)$\"]" +
            $";out geom {MaxWays};";

        var url = $"{baseUrl}?data={Uri.EscapeDataString(query)}";

        try
        {
            using var timeout = new CancellationTokenSource(RequestTimeout);
            var payload = Client.GetStringAsync(url, timeout.Token).GetAwaiter().GetResult();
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
            error = exception switch
            {
                OperationCanceledException => $"Overpass 超时（{RequestTimeout.TotalSeconds:F0}s）",
                HttpRequestException { StatusCode: HttpStatusCode.NotAcceptable } =>
                    "Overpass 拒绝了这个客户端（406）",
                _ => $"Overpass 失败：{exception.Message}",
            };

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

        public int Nearest(GeoPoint origin, IReadOnlyCollection<int>? allowed = null)
        {
            var best = -1;
            var bestDistance = double.MaxValue;
            if (allowed is null)
            {
                for (var index = 0; index < _points.Count; index++)
                {
                    Consider(index);
                }
            }
            else
            {
                foreach (var index in allowed)
                {
                    Consider(index);
                }
            }

            return best;

            void Consider(int index)
            {
                var distance = Geo.Distance(origin, _points[index]);
                if (distance < bestDistance)
                {
                    bestDistance = distance;
                    best = index;
                }
            }
        }

        /// <summary>
        /// Every node reachable from the biggest group in the graph. The fetched ways arrive in
        /// fragments, and only the largest fragment is dense enough to carry a loop of the asked length.
        /// </summary>
        public IReadOnlyCollection<int> LargestComponent()
        {
            var assigned = new bool[_points.Count];
            List<int> largest = new();

            for (var start = 0; start < _points.Count; start++)
            {
                if (assigned[start])
                {
                    continue;
                }

                var group = new List<int>();
                var queue = new Queue<int>();
                queue.Enqueue(start);
                assigned[start] = true;
                while (queue.Count > 0)
                {
                    var node = queue.Dequeue();
                    group.Add(node);
                    foreach (var edge in _edges[node])
                    {
                        if (!assigned[edge.To])
                        {
                            assigned[edge.To] = true;
                            queue.Enqueue(edge.To);
                        }
                    }
                }

                if (group.Count > largest.Count)
                {
                    largest = group;
                }
            }

            return largest;
        }

        /// <summary>Random walk outwards, then the shortest way back; both follow the ways above.</summary>
        public IReadOnlyList<RouteVertex>? RandomLoop(int start, double goalMeters, Random random)
        {
            if (_edges[start].Count == 0 || goalMeters <= 0)
            {
                return null;
            }

            var forward = new List<int> { start };
            var length = 0.0;
            var current = start;
            var previous = -1;
            var goal = goalMeters;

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
