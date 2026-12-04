using Iap2Loc.Engine;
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

// ---- reconnect backoff ------------------------------------------------------------------------
Check("the first retry waits three seconds",
    ReconnectPolicy.Next(ReconnectPolicy.InitialDelayMs) == 6000,
    $"{ReconnectPolicy.Next(3000)} ms");
Check("every further failure doubles the wait",
    ReconnectPolicy.Next(6000) == 12_000 && ReconnectPolicy.Next(12_000) == 24_000);
Check("the wait is capped at thirty seconds",
    ReconnectPolicy.Next(30_000) == ReconnectPolicy.MaxDelayMs &&
    ReconnectPolicy.Next(600_000) == ReconnectPolicy.MaxDelayMs);
Check("a nonsense delay still yields the initial wait",
    ReconnectPolicy.Next(0) == ReconnectPolicy.InitialDelayMs);

Check("a session that lived resets the backoff",
    ReconnectPolicy.AfterFailure(24_000, ReconnectPolicy.StableSessionMs) == ReconnectPolicy.InitialDelayMs);
Check("a session that died immediately keeps backing off",
    ReconnectPolicy.AfterFailure(3000, 500) == 6000, $"{ReconnectPolicy.AfterFailure(3000, 500)} ms");
Check("a session one millisecond short of stable still backs off",
    ReconnectPolicy.AfterFailure(12_000, ReconnectPolicy.StableSessionMs - 1) == 24_000);
Check("a hung-up connection does not pin the retry at three seconds",
    ReconnectPolicy.AfterFailure(ReconnectPolicy.AfterFailure(3000, 10), 10) == 12_000);

Console.WriteLine();
Console.WriteLine(failures == 0 ? "all protocol checks passed" : $"{failures} check(s) failed");
return failures == 0 ? 0 : 1;
