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

    /// <summary>Speed to report for a displacement covered in <paramref name="seconds"/>.</summary>
    public static double JumpSpeed(double distanceMeters, double seconds) =>
        Math.Clamp(
            distanceMeters / Math.Max(0.05, seconds),
            MinJumpSpeedMetersPerSecond,
            MaxJumpSpeedMetersPerSecond);
}
