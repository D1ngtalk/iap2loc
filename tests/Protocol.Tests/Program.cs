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

// ---- multi-subscriber refcounting: one device unsubscribing must not freeze another ----------
target.ResumePath(); // second active subscriber
target.PausePath();  // one subscriber drops, one remains
Check("shared target stays active while another subscriber remains", !target.PathPaused);
var sharedBefore = Travelled();
Thread.Sleep(250);
var sharedWalked = Travelled() - sharedBefore;
Check("shared target keeps advancing while one subscriber remains", sharedWalked > 1.5, $"{sharedWalked:F2} m");

target.PausePath();  // last subscriber drops
Check("shared target freezes once the last subscriber stops", target.PathPaused);
target.PausePath();  // redundant pause must not underflow
target.ResumePath();
Check("redundant PausePath does not prevent the next ResumePath", !target.PathPaused);
target.PausePath();

// ---- timed GPX route: rebasing while paused must not advance the timeline --------------------
var timed = new LocationTarget(22.323783, 114.258266);
timed.Apply(new TargetUpdate
{
    Mode = TargetMode.Path,
    PathLoop = true,
    Route = new List<RouteVertex>
    {
        new(new GeoPoint(22.323783, 114.258266), 1000.0),
        new(new GeoPoint(22.324783, 114.258266), 1010.0),
    },
});
Thread.Sleep(300);
timed.Apply(new TargetUpdate { PathLoop = false }); // calls RebasePath() while paused
var timedPausedDrift = timed.Snapshot().PathTravelledMeters;
Check("rebasing a timed GPX path while paused does not advance it", Math.Abs(timedPausedDrift) < 0.01,
    $"{timedPausedDrift:F3} m");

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
Check("cold-start remaining wait covers the pause without busy-looping",
    TrackMotion.ColdStartRemainingMs(5000, 2600) == 2400 &&
    TrackMotion.ColdStartRemainingMs(5000, 5000) == 0 &&
    TrackMotion.ColdStartRemainingMs(0, 5000) == 0);

Console.WriteLine();
Console.WriteLine(failures == 0 ? "all protocol checks passed" : $"{failures} check(s) failed");
return failures == 0 ? 0 : 1;
