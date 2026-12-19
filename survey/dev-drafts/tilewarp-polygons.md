# Reprojecting vector tile polygons without breaking them

*Development draft, 19 December 2026.*

Hiroaki Yutani's
[How Not to Break Polygons When Reprojecting MVT](https://monowakari.com/blog/broken-polygons-mvt/)
describes building [tilewarp](https://github.com/yutannihilation/tilewarp),
a MapLibre GL JS plugin that warps Web Mercator vector tiles into any CRS in
the browser, for MapLibre's new custom CRS support. Reprojected polygons
grew triangles that were never in the data. He traced them to two causes:

1. **Bridges.** Clipping the tile buffers Sutherland-Hodgman style leaves
   pieces of one polygon joined by zero-width edges along the clip line.
   Once warped, a bridge becomes a self-intersection, and earcut paints a
   triangle across the gap.
2. **Rounding.** MVT coordinates are integers. Rings that touch, or nearly
   touch, can cross after the warped coordinates are rounded back to the
   grid.

His fixes are to split clipped rings along each clip edge so no bridge is
made, to insert a vertex wherever one ring touches another's edge, and to
round to an 8192 grid rather than 4096.

This page reads those cases from the mesh side, with wkpool, cdtr, decido,
geos and s2, and asks where bigcurve and GeographicLib fit. The script and
results are in
[survey/dev-drafts/tilewarp-polygons/](https://github.com/mdsumner/trianglewins/tree/main/survey/dev-drafts/tilewarp-polygons).
Nothing here has been proposed to tilewarp.

The short version:

- **Both of his fixes store a shared boundary once.** A bridge is one edge
  run twice, once each way. A touch is a vertex lying inside another edge.
  This is vertex and edge identity, the subject of wkpool, at the rung
  where edges are split at the vertices lying on them.
- **Triangulate before warping, not after.** A constrained triangulation
  of the clipped tile in source units, labelled by winding number, can be
  warped vertex by vertex. No triangle reaches further than it did in
  Mercator, so no triangle can cross a gap. On the bridge case, earcut
  after the warp puts 6 triangles over the gaps, and cdtr before it puts
  none.
- **Doubling the grid halves the rounding failures; snap rounding removes
  them.** In 3000 near-miss trials, rounding breaks 9.7% of polygons at
  4096 and 6.2% at 8192. GEOS snap rounding breaks none.
- **About 3% break before any rounding.** Densifying to a 1-unit tolerance
  moves an edge by up to a unit, past a feature closer than that. A larger
  grid doesn't help with this part. A quality mesh does.
- **Geodesics are the wrong edges here.** An MVT edge is straight in
  Mercator. Reading it as a great circle would move it 12 output units on a
  z8 tile at 70N. tilewarp is right to densify against Mercator. s2 helps
  here through snap rounding, not through great circles.

## What tilewarp already does

Reading `@yutannihilation/tilewarp` 0.0.1-rc.2 (`dist/vector.js`,
`dist/mvt/clip.js`, `dist/mvt/clean.js`) shows more than the write-up
says, so this is the baseline:

- **Adaptive densification in output units.** A segment is split at its
  midpoint while the warped midpoint strays more than 1 output unit from
  the warped chord, to a depth of 8. A sample grid over each source tile
  gives the longest chord that needs no test. This is the rule bigcurve
  and d3-geo use, applied to edges that are straight in Mercator.
- **A clip that makes no bridges.** Rings are cut at each clip edge, and
  the pieces are joined along the edge only where the edge runs through
  the polygon.
- **`insertTouches()`.** Before warping, any vertex lying inside an edge
  of the same polygon is inserted into that edge, "so a touch becomes a
  shared vertex that rounding moves alike". The check is exact for integer
  coordinates.
- **An 8192 output grid**, which halves how far rounding moves a vertex.

## A bridge is a shared edge

The test shape is a comb whose spine lies past the right edge of tile
z4/4/3, over Baffin Island. Clipping it Sutherland-Hodgman style at
x = 4096 leaves one ring of 12 vertices. It runs up the clip line from
y = 300 to 3800, then back down it twice, between the teeth.

![Left: the clipped ring in source tile units, with the two stretches of the clip line that the ring runs twice shown in orange. Middle: the ring densified, warped to EPSG:3413 and cut by earcut; six triangles (orange) lie over the gaps between the teeth. Right: the same tile triangulated by cdtr in source units, labelled by winding number and then warped; no triangle flips and the gaps hold no filled triangle.](bridge.png)

At wkpool's exact rung no vertex is repeated, so `find_shared_edges()`
finds nothing. The doubled stretches aren't the same segments: the long
edge from 300 to 3800 passes *through* the vertices at 1000, 1700, 2400
and 3100. Split each edge at the pool vertices lying inside it, which is
tilewarp's `insertTouches()` in general form and exact on integers. Then
wkpool finds two shared edges, each run once in each direction. Their
winding contributions cancel, and dropping them leaves the three teeth.
That's the noded rung of the vertex identity ladder. wkpool doesn't have
it yet. The draft's `split_tjunctions()` is 15 lines of R.

Warped and densified at tilewarp's tolerance, the bridged ring
self-intersects. decido's earcut (a port of the earcut MapLibre uses) gives
126 triangles, and 6 of them lie over the gaps: 1.1 million square units
outside the true teeth. That's the "water painted over land" of the write-up.

Triangulated first, the bridge is harmless. cdtr gets the ring's segments
plus a frame (owner 0) and resolves the overlapping stretches itself.
`edge_sources = TRUE` records which input segment covers each edge, and in
which direction. `cdt_winding()` walks the mesh from the frame and gives
each triangle its winding number, with no point-in-polygon test. The
bridge triangles come out at 0. That's the nonzero labelling of mesh spec
v0.2. cdtr's `depth` isn't the same thing: it counts a doubled boundary
twice.

The mesh is refined in source units (`min_angle = 20`,
`max_area = 20000`) and then each vertex is warped. No triangle flips. The
filled area differs from the truth by about 2,800 square units in
7.8 million, which is chord-tolerance level.

| measure | value |
|---|---|
| edges shared at the exact rung | 0 |
| edges shared after splitting T-junctions | 2, each run once each way |
| warped ring valid | no |
| earcut triangles over the gaps | 6 of 126 |
| cdtr triangles flipped by the warp | 0 |
| cdtr area outside / missing from the truth | 1,300 / 1,462 unit^2 of 7.8 million |

## Near misses and rounding

The near-miss test puts a hole vertex 0.02 to 1.5 source units from a
slanted exterior edge, at a random place and angle in the tile, 3000
times. Each polygon is densified and warped at tilewarp's tolerance, then
rounded to the 4096-equivalent grid and to 8192.

![Share of 3000 trials broken by each route. Densified rings cross before any rounding in about 3% of trials. Rounded, 9.7% cross at 4096 and 6.2% at 8192. Snap rounding with GEOS breaks none. A quality cdtr mesh in source units has no inverted triangle after the warp, and 0.2% / 0.1% of trials have one after rounding.](near-miss.png)

| route | 4096 | 8192 |
|---|---|---|
| densified ring, before rounding | 3.3% crossing | 2.8% |
| densified ring, rounded (as tilewarp) | 9.7% | 6.2% |
| densified ring, noded and snap-rounded (GEOS) | 0% | 0% |
| quality cdtr mesh (min angle 30), warped | 0% inverted | 0% |
| quality cdtr mesh, warped and rounded | 0.2% | 0.1% |

Three things show up.

**Rounding alone can't be fixed by a finer grid.** Any grid has features
closer than half a unit. Snap rounding is the fix with a guarantee. Any
segment passing through a grid cell that holds a vertex (a hot pixel) gets
that vertex too, so rounding adds vertices rather than letting edges cross.
GEOS does it as a fixed-precision overlay (`geos_set_precision()` in R,
`shapely.set_precision()` in Python), CGAL has `Snap_rounding_2`, and s2's
S2Builder does it on the sphere with its snap functions (in R,
`s2_rebuild()` with `s2_options(snap = s2_snap_precision(...))`). The
output may have features merged together, but none crossing. In R, sf's
fixed-precision overlays failed with topology errors on these cases in our
runs, so the draft uses the geos package.

**Some polygons break before rounding.** A densified chord sits up to the
tolerance (1 output unit) off the true warped edge. A hole vertex closer
than that, warped exactly, can land on the wrong side. This is 3% of these
trials at 4096 and still 2.8% at 8192, so the grid isn't the lever. The
quality mesh avoids it. Refinement to a 30 degree minimum angle shrinks
triangles to the local feature size near the close pair, so the warp is
close to affine across each of them. No triangle inverts in any trial.

**In a mesh, rounding damage is local and visible.** After rounding, many
small triangles collapse to zero area (half the trials at 4096 have at
least one). For a fill that's harmless. Inverted triangles are rare and
no bigger than one sub-unit triangle. Every one is detectable by an
orientation test, so a snap rounding pass knows where to work.

## Where s2, GeographicLib and bigcurve fit

An MVT edge is straight in Web Mercator. That's how tiles are cut and
simplified, so the reference for densification is the Mercator chord, and
tilewarp uses it. A horizontal tile edge is a parallel. s2 joins the same
two ends with a great circle. Here's how far the two part at 70N:

| zoom | edge (km) | great circle to parallel (m) | in 4096 units |
|---|---|---|---|
| 4 | 851 | 39,432 | 189 |
| 6 | 214 | 2,467 | 47 |
| 8 | 53.5 | 154 | 11.8 |
| 10 | 13.4 | 9.6 | 2.9 |
| 12 | 3.3 | 0.6 | 0.7 |

An earlier Python check of the same edges with GeographicLib's ellipsoidal
geodesics (through pyproj) agreed to within 1%. So treating tile edges as
geodesics, the way bigcurve's great-circle densify, s2 or
`bigcurve::densify(ellipsoid = TRUE)` would, moves them by many output
units until about z12. These tools aren't the fix for this problem.

They matter in three other places:

- **Snap rounding.** S2Builder is the most complete snap-rounding
  implementation in the family. If tile building ever moves to longitude
  and latitude, it does the job on the sphere.
- **Building tiles in the target CRS from source data**, rather than
  warping Mercator tiles. Then edges have their own meaning, often
  geodesic, and the densify reference has to come from the data. That's
  bigcurve's job.
- **Error budgets in ground units.** The 1-unit tolerance is 13 m on a z8
  tile at 70N and 0.8 m at z12. GeographicLib turns either into a distance
  on the ellipsoid.

## What this suggests

- **For tilewarp,** two steps would keep the current pipeline: snap
  rounding instead of plain `Math.round`, and a densify tolerance tied to
  the closest feature, or a quality mesh. Bigger is
  triangulating in source units and warping the mesh, which needs an
  output that can carry triangles. MapLibre Tiles can carry a
  pre-tessellated mesh (the Java and Rust MLT encoders can write one).
  MapLibre GL JS 6.23 still runs earcut on MLT fills, since its MLT adapter
  loads rings only. A benchmark fixture compares "pre-baked triangle mesh"
  tiles with untessellated ones, so this may be coming.
- **For wkpool,** a noded rung: split segments at pool vertices lying
  inside them, exact for integer and other exactly representable
  coordinates. `find_shared_edges()` within one feature would then report
  bridges, and the same step serves the T-junctions in
  [Drawing each boundary once](../../boundaries/).
- **For cdtr and the mesh spec,** nothing new. `edge_sources` and
  `cdt_winding()` already handle the bridge. The draft is a worked case
  for the v0.2 labelling annex.
- **Not checked yet:** pieces of one feature from neighbouring source
  tiles meet along the source tile seam with cut points computed
  separately in each. In a shared-edge model they'd be one edge. That's
  the next case to try, with real tiles.

## Method

Everything runs from one R script, `tilewarp.R`, in about two minutes.
Source coordinates are tile units of Web Mercator tile z4/4/3. They're
projected to EPSG:3413 with `sf::sf_project()` (PROJ 9.9.0) and scaled
so one output unit is about one source unit at 4096. The densify rule
copies tilewarp's: 1 output unit, depth 8. The truth for the bridge case is
each tooth clipped by GEOS, densified and warped on its own. Packages:
wkpool 0.5.0 and cdtr from GitHub main, decido, sf 1.1 on GEOS 3.14.1, geos
from GitHub on its bundled GEOS, and s2. Versions are in
`results/session.txt`.
