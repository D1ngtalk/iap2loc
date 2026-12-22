namespace Iap2Loc.Protocol;

/// <summary>
/// Speed reported on a frame that jumps from the previous fix. It is derived from the real elapsed
/// gap, so the phone never receives an impossible pair like "2.5 m accuracy" and "900 km/h", which
/// makes iOS widen its accuracy circle to kilometres.
/// </summary>
internal static class TrackMotion
{
    /// <summary>Ceiling for a jump frame: a fast motorway, not an airliner.</summary>
    public const double MaxJumpSpeedMetersPerSecond = 55;

    /// <summary>Floor, so a slow link does not report a 0.2 m/s hop.</summary>
    public const double MinJumpSpeedMetersPerSecond = 1.5;

    /// <summary>
    /// A displacement this large cannot be explained by motion: iOS keeps its last fused track and
    /// reports a kilometre-wide accuracy until its location service is restarted. Beyond this the
    /// stream is cooled instead of being fed an impossible fix.
    /// </summary>
    public const double ColdStartMeters = 500;

    /// <summary>How long the stream stays silent so the phone starts a fresh track.</summary>
    public const int ColdStartPauseMs = 2500;

    /// <summary>Speed to report for a displacement covered in <paramref name="seconds"/>.</summary>
    public static double JumpSpeed(double distanceMeters, double seconds) =>
        Math.Clamp(
            distanceMeters / Math.Max(0.05, seconds),
            MinJumpSpeedMetersPerSecond,
            MaxJumpSpeedMetersPerSecond);

    /// <summary>True when the new target is too far away to be sent as a normal fix.</summary>
    public static bool NeedsColdStart(double distanceMeters) =>
        double.IsFinite(distanceMeters) && distanceMeters >= ColdStartMeters;

    /// <summary>Remaining milliseconds in a cold-start pause, or 0 once the pause has elapsed.</summary>
    public static int ColdStartRemainingMs(long coolingUntilTicks, long nowTicks) =>
        coolingUntilTicks > nowTicks
            ? (int)Math.Min(int.MaxValue, coolingUntilTicks - nowTicks)
            : 0;
}
