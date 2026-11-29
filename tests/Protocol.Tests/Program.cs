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

Console.WriteLine();
Console.WriteLine(failures == 0 ? "all protocol checks passed" : $"{failures} check(s) failed");
return failures == 0 ? 0 : 1;
