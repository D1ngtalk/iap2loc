using Iap2Loc.Protocol;

// Headless checks for the protocol layer. The repository has no test framework on purpose: CI only
// needs `dotnet run`, so this stays dependency free and runs on every push.

var failures = 0;

void Check(string name, bool condition, string detail = "")
{
    var suffix = detail.Length > 0 ? "  " + detail : string.Empty;
    Console.WriteLine($"{(condition ? "PASS" : "FAIL")}  {name}{suffix}");
    if (!condition)
    {
        failures++;
    }
}

// ---- path clock: frozen until the phone subscribes, resumes in place -------------------------
var target = new LocationTarget(22.323783, 114.258266);
target.Apply(new TargetUpdate
{
    Mode = TargetMode.Path,
    PathSpeedMps = 10,
    Route = new List<RouteVertex>
    {
        new(new GeoPoint(22.323783, 114.258266)),
        new(new GeoPoint(22.324783, 114.258266)),
    },
});

double Travelled() => target.Snapshot().PathTravelledMeters;

var idleStart = Travelled();
Thread.Sleep(300);
var idleDrift = Travelled() - idleStart;
Check("a fresh path does not advance before anyone subscribes", Math.Abs(idleDrift) < 0.01, $"{idleDrift:F3} m");

target.ResumePath();
var resumedAt = Travelled();
Thread.Sleep(300);
var walked = Travelled() - resumedAt;
Check("after ResumePath the walk follows the configured speed", walked > 2, $"{walked:F2} m in 0.3 s at 10 m/s");

target.PausePath();
var frozenAt = Travelled();
Thread.Sleep(300);
var frozen = Travelled() - frozenAt;
Check("PausePath freezes the walk where it stands", Math.Abs(frozen) < 0.01, $"{frozen:F3} m");

target.ResumePath();
Thread.Sleep(300);
var afterResume = Travelled() - frozenAt;
Check("ResumePath continues from the frozen point", afterResume > walked * 0.8 && afterResume < walked * 1.6,
    $"{afterResume:F2} m total after resuming");

// The console draws its marker from the snapshot, so the snapshot has to report where the walk is
// now. Reporting the point the path was anchored to made a live stream look frozen.
var alongPath = new LocationTarget(0, 0);
alongPath.Apply(new TargetUpdate
{
    Mode = TargetMode.Path,
    PathSpeedMps = 200,
    Route = new List<RouteVertex>
    {
        new(new GeoPoint(0, 0)),
        new(new GeoPoint(0, 0.02)),
    },
});
alongPath.ResumePath();
var beforeMove = alongPath.Snapshot();
Thread.Sleep(400);
var afterMove = alongPath.Snapshot();
var movedMeters = Geo.Distance(
    new GeoPoint(beforeMove.ResolvedLatitude, beforeMove.ResolvedLongitude),
    new GeoPoint(afterMove.ResolvedLatitude, afterMove.ResolvedLongitude));
Check("the snapshot reports the walk, not the anchor point", movedMeters > 5,
    $"{movedMeters:F1} m between two snapshots 0.4 s apart");
Check("the anchor point itself is untouched by the walk",
    Math.Abs(afterMove.Latitude) < 1e-9 && Math.Abs(afterMove.Longitude) < 1e-9);
Check("the resolved point sits on the path, away from the anchor",
    afterMove.ResolvedLongitude > 1e-4 && Math.Abs(afterMove.ResolvedLatitude) < 1e-6,
    $"{afterMove.ResolvedLatitude:F6}, {afterMove.ResolvedLongitude:F6}");

// ---- jump frames: speed comes from the measured gap -----------------------------------------
Check("jump speed is distance over elapsed time", Math.Abs(TrackMotion.JumpSpeed(300, 10) - 30) < 1e-9);
Check("jump speed is capped at 55 m/s",
    Math.Abs(TrackMotion.JumpSpeed(100_000, 1) - TrackMotion.MaxJumpSpeedMetersPerSecond) < 1e-9,
    $"{TrackMotion.JumpSpeed(100_000, 1):F1} m/s");
Check("jump speed has a 1.5 m/s floor",
    Math.Abs(TrackMotion.JumpSpeed(1, 60) - TrackMotion.MinJumpSpeedMetersPerSecond) < 1e-9,
    $"{TrackMotion.JumpSpeed(1, 60):F1} m/s");
Check("a zero gap does not divide by zero", double.IsFinite(TrackMotion.JumpSpeed(10, 0)));

// ---- cold start after a teleport -------------------------------------------------------------
Check("a 400 m hop is still streamed as a normal fix", !TrackMotion.NeedsColdStart(400));
Check("a 600 m teleport cools the stream first", TrackMotion.NeedsColdStart(600));
Check("a 1200 km teleport cools the stream first", TrackMotion.NeedsColdStart(1_200_000));
Check("a NaN displacement does not trigger a cold start", !TrackMotion.NeedsColdStart(double.NaN));

// ---- synthetic loop: closed, starts on the point, length matches -----------------------------
foreach (var wanted in new[] { 300.0, 1243.7, 5000.0 })
{
    var loop = LoopRoute.Build(22.323783, 114.258266, wanted);
    var length = LoopRoute.Length(loop);
    var error = Math.Abs(length - wanted) / wanted;
    var first = loop[0].Point;
    var last = loop[^1].Point;

    Check($"ring of {wanted:F0} m is within 1%", error <= 0.01, $"{length:F1} m, {error * 100:F2}%");
    Check($"ring of {wanted:F0} m starts on the requested point",
        Math.Abs(first.Latitude - 22.323783) < 1e-9 && Math.Abs(first.Longitude - 114.258266) < 1e-9);
    Check($"ring of {wanted:F0} m is closed",
        Math.Abs(first.Latitude - last.Latitude) < 1e-9 && Math.Abs(first.Longitude - last.Longitude) < 1e-9);
}

var clampedLoop = LoopRoute.Build(0, 0, 5);
Check("a 5 m request is clamped to the minimum length, not rejected",
    LoopRoute.Length(clampedLoop) >= LoopRoute.MinLengthMeters * 0.95,
    $"{LoopRoute.Length(clampedLoop):F0} m");

// ---- routing mirrors: parsing, ordering, and the note the console shows ------------------------
var mirrors = new[] { "https://a.example/api", "https://b.example/api", "https://c.example/api" };

Check("an unset mirror variable keeps the built-in list",
    RoutingEndpoint.Parse(null, mirrors).SequenceEqual(mirrors));
Check("a blank mirror variable keeps the built-in list",
    RoutingEndpoint.Parse("   ", mirrors).SequenceEqual(mirrors));
Check("mirrors split on commas, semicolons and whitespace",
    RoutingEndpoint.Parse(" https://x.example/api , https://y.example/api;https://z.example/api ",
        mirrors).SequenceEqual(new[] { "https://x.example/api", "https://y.example/api", "https://z.example/api" }));
Check("a repeated mirror is kept once",
    RoutingEndpoint.Parse("https://x.example/api,https://x.example/api/", mirrors)
        .SequenceEqual(new[] { "https://x.example/api" }));
Check("a trailing slash does not change the mirror",
    RoutingEndpoint.Parse("https://x.example/api/", mirrors).SequenceEqual(new[] { "https://x.example/api" }));
Check("entries that are not absolute http(s) URLs are dropped",
    RoutingEndpoint.Parse("ftp://x.example/api, not a url, http://ok.example/api", mirrors)
        .SequenceEqual(new[] { "http://ok.example/api" }));
Check("a list with no usable entry falls back to the built-in list",
    RoutingEndpoint.Parse("nonsense", mirrors).SequenceEqual(mirrors));

Check("the mirror that worked last is tried first",
    RoutingEndpoint.Order(mirrors, "https://c.example/api")
        .SequenceEqual(new[] { "https://c.example/api", "https://a.example/api", "https://b.example/api" }));
Check("an unknown remembered mirror leaves the order alone",
    RoutingEndpoint.Order(mirrors, "https://gone.example/api").SequenceEqual(mirrors));
Check("a single mirror is not reordered", RoutingEndpoint.Order(new[] { "https://a.example/api" }, "https://a.example/api").Count == 1);

Check("the console note names the host, not the whole query URL",
    RoutingEndpoint.Label("https://overpass-api.de/api/interpreter") == "overpass-api.de");

Check("no failures leaves the plain prefix", OverpassLoop.Summarize("OSRM 不可达", Array.Empty<string>()) == "OSRM 不可达");
var shortNote = OverpassLoop.Summarize("Overpass 不可达", new[] { "a：超时", "b：406" });
Check("two failures are listed verbatim", shortNote.Contains("a：超时") && shortNote.Contains("b：406"), shortNote);
var longNote = OverpassLoop.Summarize("Overpass 不可达",
    new[] { "a：超时", "b：406", "c：TLS", "d：超时" });
Check("the note counts the mirrors it did not spell out", longNote.Contains("另有 2 个镜像失败"), longNote);
Check("an overlong note is truncated", longNote.Length <= 181, $"{longNote.Length} chars");

// ---- osm loop: the walk starts in the biggest component, not in the closest stub ----------------
// Overpass hands back a capped, id-ordered slice of ways, so the closest node is often a stub whose
// whole component is a few metres long. A 600 m loop has to start in the main network instead.
static List<IReadOnlyList<GeoPoint>> Grid(double centerLat, double centerLon, int lines, double stepDegrees)
{
    var ways = new List<IReadOnlyList<GeoPoint>>();
    var half = (lines - 1) / 2.0;
    for (var line = 0; line < lines; line++)
    {
        var offset = (line - half) * stepDegrees;
        var along = new List<GeoPoint>();
        for (var i = 0; i <= lines - 1; i++)
        {
            along.Add(new GeoPoint(centerLat + offset, centerLon + (i - half) * stepDegrees));
        }

        ways.Add(along);

        var across = new List<GeoPoint>();
        for (var i = 0; i <= lines - 1; i++)
        {
            across.Add(new GeoPoint(centerLat + (i - half) * stepDegrees, centerLon + offset));
        }

        ways.Add(across);
    }

    return ways;
}

var network = Grid(31.2314, 121.4737, 5, 0.0009); // ~100 m spacing, ~110 m away from the point
var stub = new List<IReadOnlyList<GeoPoint>>
{
    new List<GeoPoint> { new(31.2304, 121.47373), new(31.2304, 121.47378) }, // 5 m stub, 3 m from the point
};
var mixed = new List<IReadOnlyList<GeoPoint>>(stub);
mixed.AddRange(network);

var osmOptions = OverpassLoop.BuildFrom(mixed, new GeoPoint(31.2304, 121.4737), 600, out var osmError);
Check("a 600 m loop is found even when a stub sits closer to the point", osmOptions.Count > 0,
    $"{osmOptions.Count} candidate(s), error='{osmError}'");
if (osmOptions.Count > 0)
{
    Check("every osm candidate is within 25% of the target",
        osmOptions.All(option => Math.Abs(option.LengthMeters - 600) / 600 <= 0.25),
        string.Join(", ", osmOptions.Select(option => $"{option.LengthMeters:F0} m")));
    Check("osm candidates are ordered by how close they are to the target",
        osmOptions.Select(option => Math.Abs(option.LengthMeters - 600))
            .SequenceEqual(osmOptions.Select(option => Math.Abs(option.LengthMeters - 600)).OrderBy(value => value)));
    var first = osmOptions[0].Route[0].Point;
    var setupStub = new GeoPoint(31.2304, 121.47373);
    Check("the osm loop starts on the network, not on the 3 m stub",
        Geo.Distance(first, setupStub) > 5,
        $"{Geo.Distance(first, setupStub):F0} m from the stub, {Geo.Distance(first, new GeoPoint(31.2304, 121.4737)):F0} m from the point");
}

var stubOnly = OverpassLoop.BuildFrom(stub, new GeoPoint(31.2304, 121.4737), 600, out var stubError);
Check("a graph made only of stubs reports why it cannot build a loop",
    stubOnly.Count == 0 && !string.IsNullOrEmpty(stubError), stubError ?? "(no error)");
Check("the failure note mentions the component size",
    stubError is not null && stubError.Contains("最大连通块"), stubError ?? "");

// A stub walked back and forth also adds up to hundreds of metres; the console must not offer that as
// a 600 m walk, so the route has to span a sane fraction of its own length.
var pacedStub = new List<RouteVertex>
{
    new(new GeoPoint(31.2304, 121.47373)),
    new(new GeoPoint(31.2304, 121.47378)),
    new(new GeoPoint(31.2304, 121.47373)),
};
Check("a route that only paces a 5 m stub does not count as covering ground",
    !OverpassLoop.Covers(pacedStub, 600));
var straightOutAndBack = new List<RouteVertex>();
for (var i = 0; i <= 60; i++)
{
    straightOutAndBack.Add(new RouteVertex(new GeoPoint(31.2304 + i * 0.0001, 121.4737)));
}

for (var i = 59; i >= 0; i--)
{
    straightOutAndBack.Add(new RouteVertex(new GeoPoint(31.2304 + i * 0.0001, 121.4737)));
}

Check("a straight out-and-back still counts as covering ground",
    OverpassLoop.Covers(straightOutAndBack, LoopRoute.Length(straightOutAndBack)),
    $"{LoopRoute.Length(straightOutAndBack):F0} m");

Console.WriteLine();
Console.WriteLine(failures == 0 ? "all protocol checks passed" : $"{failures} check(s) failed");
return failures == 0 ? 0 : 1;
