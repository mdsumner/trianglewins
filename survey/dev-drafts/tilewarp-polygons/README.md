# Reprojecting vector tile polygons: script and results

Code for the dev draft
[Reprojecting vector tile polygons without breaking them](https://mdsumner.github.io/trianglewins/dev-drafts/tilewarp-polygons/).

| file | what |
|---|---|
| `tilewarp.R` | the bridge case (Sutherland-Hodgman clip, wkpool shared edges after splitting T-junctions, earcut after the warp against cdtr before it), 3000 near-miss trials (rounding, GEOS snap rounding, quality mesh), and tile edges against great circles with s2 |
| `results/bridge.csv` | bridge case measures |
| `results/near-miss.csv` | counts of broken trials per route and grid |
| `results/edge-semantics.csv` | great circle against parallel for a horizontal tile edge at 70N, z4 to z12 |
| `results/session.txt` | R session and sf library versions |

Run from the repository root (about two minutes):

```
Rscript survey/dev-drafts/tilewarp-polygons/tilewarp.R \
  docs/dev-drafts/tilewarp-polygons survey/dev-drafts/tilewarp-polygons/results
```

Needs wkpool and cdtr (GitHub main), decido, sf, s2, and geos with libgeos
(from GitHub; not on conda-forge). The results here came from conda-forge
R 4.5 with PROJ 9.9.0 and GEOS 3.14.1 for sf.
