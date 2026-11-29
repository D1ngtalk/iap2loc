namespace Iap2Loc.Protocol;

/// <summary>
/// Builds a closed walking loop from a single coordinate: the first and last vertex are exactly the
/// point the caller gave, and the perimeter matches the requested length. It exists so the console
/// can start a walk from a typed latitude/longitude instead of a hand-drawn polyline or a GPX file.
/// </summary>
internal static class LoopRoute
{
    public const double MinLengthMeters = 100;
    public const double MaxLengthMeters = 20_000;
    public const int MinVertices = 16;
    public const int MaxVertices = 512;
    public const int DefaultVertices = 72;

    /// <summary>Length of a route in metres, closed ring included.</summary>
    public static double Length(IReadOnlyList<RouteVertex> route)
    {
        var total = 0.0;
        for (var index = 1; index < route.Count; index++)
        {
            total += Geo.Distance(route[index - 1].Point, route[index].Point);
        }

        return total;
    }

    public static IReadOnlyList<RouteVertex> Build(
        double latitude,
        double longitude,
        double lengthMeters,
        int vertices = DefaultVertices)
    {
        var target = Math.Clamp(
            double.IsFinite(lengthMeters) ? lengthMeters : 1200,
            MinLengthMeters,
            MaxLengthMeters);
        var count = Math.Clamp(vertices, MinVertices, MaxVertices);
        var origin = new GeoPoint(Geo.NormalizeLatitude(latitude), Geo.NormalizeLongitude(longitude));

        // A circle of this perimeter is the first guess; a few passes land within a metre.
        var radius = target / (2 * Math.PI);
        var ring = Array.Empty<GeoPoint>();

        for (var pass = 0; pass < 6; pass++)
        {
            ring = Ring(origin, radius, count);
            var perimeter = Perimeter(ring);
            if (!(perimeter > 0.5) || !double.IsFinite(perimeter))
            {
                break;
            }

            radius *= target / perimeter; // the perimeter is linear in the radius at these scales
        }

        var route = new List<RouteVertex>(ring.Length + 1)
        {
            new(origin),
        };

        for (var index = 1; index < ring.Length; index++)
        {
            route.Add(new RouteVertex(ring[index]));
        }

        route.Add(new RouteVertex(origin)); // closes the ring, so a looping walk has no chord jump
        return route;
    }

    /// <summary>
    /// Lays the ring out around a centre placed north of the point, which puts vertex 0 exactly on
    /// the point the caller asked for and keeps the whole walk in one neighbourhood.
    /// </summary>
    private static GeoPoint[] Ring(GeoPoint origin, double radius, int count)
    {
        var centre = Geo.Offset(origin, radius, 0);
        var ring = new GeoPoint[count];

        for (var index = 1; index < count; index++)
        {
            var angle = Math.PI + 2 * Math.PI * index / count;
            ring[index] = Geo.Offset(centre, radius * Wobble(angle), angle);
        }

        ring[0] = origin;
        return ring;
    }

    /// <summary>Gentle irregularity, so the track does not look like a compass drawing.</summary>
    private static double Wobble(double angle) =>
        1 + 0.10 * Math.Sin(3 * angle + 0.7) + 0.05 * Math.Sin(5 * angle + 2.1);

    private static double Perimeter(GeoPoint[] ring)
    {
        var total = 0.0;
        for (var index = 1; index < ring.Length; index++)
        {
            total += Geo.Distance(ring[index - 1], ring[index]);
        }

        if (ring.Length > 1)
        {
            total += Geo.Distance(ring[^1], ring[0]);
        }

        return total;
    }
}
