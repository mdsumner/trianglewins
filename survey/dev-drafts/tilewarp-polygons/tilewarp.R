## Reprojecting vector tile polygons without breaking them: the cases from
## Hiroaki Yutani's tilewarp write-up, worked with wkpool, cdtr, decido, sf
## and s2.
##
##   Rscript survey/dev-drafts/tilewarp-polygons/tilewarp.R \
##     docs/dev-drafts/tilewarp-polygons survey/dev-drafts/tilewarp-polygons/results
##
## Source: one Web Mercator tile over Baffin Island (z4/4/3, extent 4096).
## Target: EPSG:3413, in output tile units scaled so that one output unit is
## about one source unit at 4096 (k = 2 gives tilewarp's 8192 grid).

suppressPackageStartupMessages({
  library(wk); library(wkpool); library(cdtr); library(decido)
  library(sf); library(s2); library(geos)
})
args <- commandArgs(TRUE)
fig_dir <- if (length(args) > 0) args[1] else "."
res_dir <- if (length(args) > 1) args[2] else "results"
dir.create(fig_dir, showWarnings = FALSE, recursive = TRUE)
dir.create(res_dir, showWarnings = FALSE, recursive = TRUE)
set.seed(42)

EXTENT <- 4096; Z <- 4; TX <- 4; TY <- 3
WORLD <- 2 * pi * 6378137

tile_to_merc <- function(p) {
  size <- WORLD / 2^Z
  cbind(-WORLD / 2 + TX * size + p[, 1] / EXTENT * size,
        WORLD / 2 - TY * size - p[, 2] / EXTENT * size)
}
to3413 <- function(m) sf::sf_project("EPSG:3857", "EPSG:3413", m, warn = FALSE)

## output affine: tile centre at the origin, tile width about EXTENT units
mid <- to3413(tile_to_merc(rbind(c(EXTENT / 2, EXTENT / 2), c(0, EXTENT / 2), c(EXTENT, EXTENT / 2))))
SCALE <- EXTENT / sqrt(sum((mid[3, ] - mid[2, ])^2))
warp <- function(p, k = 1) {
  q <- to3413(tile_to_merc(p))
  cbind((q[, 1] - mid[1, 1]) * SCALE * k, -(q[, 2] - mid[1, 2]) * SCALE * k)
}

## tilewarp's (and bigcurve's, and d3's) densify: bisect a segment while its
## warped midpoint strays from the warped chord by more than tol output units.
## Segments are straight in the source tile, so new points are a + t (b - a).
densify_ring <- function(r, tol = 1, depth = 8, k = 1) {
  n <- nrow(r); a <- r; b <- r[c(2:n, 1), , drop = FALSE]
  ts <- vector("list", n)
  act <- data.frame(id = seq_len(n), t0 = 0, t1 = 1, d = 0)
  while (nrow(act)) {
    at <- function(t) a[act$id, , drop = FALSE] + (b[act$id, , drop = FALSE] - a[act$id, , drop = FALSE]) * t
    tm <- (act$t0 + act$t1) / 2
    W <- warp(rbind(at(act$t0), at(act$t1), at(tm)), k)
    m <- nrow(act)
    w0 <- W[1:m, , drop = FALSE]; w1 <- W[m + 1:m, , drop = FALSE]; wm <- W[2 * m + 1:m, , drop = FALSE]
    stray <- sqrt(rowSums((wm - (w0 + w1) / 2)^2))
    sp <- stray > tol & act$d < depth
    for (i in which(sp)) ts[[act$id[i]]] <- c(ts[[act$id[i]]], tm[i])
    s <- act[sp, ]
    act <- rbind(data.frame(id = s$id, t0 = s$t0, t1 = tm[sp], d = s$d + 1),
                 data.frame(id = s$id, t0 = tm[sp], t1 = s$t1, d = s$d + 1))
  }
  do.call(rbind, lapply(seq_len(n), function(i) {
    t <- sort(ts[[i]])
    rbind(a[i, ], if (length(t)) a[rep(i, length(t)), , drop = FALSE] +
            (b[rep(i, length(t)), , drop = FALSE] - a[rep(i, length(t)), , drop = FALSE]) * t)
  }))
}

poly_sfc <- function(rings) sf::st_sfc(sf::st_polygon(lapply(rings, function(r) rbind(r, r[1, ]))))
ring_wkt <- function(r) wk::wkt(sprintf("POLYGON ((%s))",
  paste(apply(rbind(r, r[1, ]), 1, paste, collapse = " "), collapse = ", ")))
orient <- function(P, T) {
  a <- P[T[, 1], , drop = FALSE]; b <- P[T[, 2], , drop = FALSE]; c <- P[T[, 3], , drop = FALSE]
  (b[, 1] - a[, 1]) * (c[, 2] - a[, 2]) - (b[, 2] - a[, 2]) * (c[, 1] - a[, 1])
}

## -------------------------------------------------------------------------
## 1. The bridge
## -------------------------------------------------------------------------
## A comb opening to the left whose spine lies past the tile's right edge.
comb <- function(teeth = 2, xin = 500, xout = 4700, xnotch = 4300, y0 = 300, y1 = 3800) {
  ys <- seq(y0, y1, by = floor((y1 - y0) / (2 * teeth + 1)))[1:(2 * teeth + 2)]
  ys[length(ys)] <- y1
  r <- rbind(c(xin, y0), c(xout, y0), c(xout, y1), c(xin, y1))
  for (i in rev(seq_len(teeth))) {
    a <- ys[2 * i]; b <- ys[2 * i + 1]
    r <- rbind(r, c(xin, b), c(xnotch, b), c(xnotch, a), c(xin, a))
  }
  r
}
## Sutherland-Hodgman against x <= xmax: what leaves the bridges.
sh_clip_right <- function(r, xmax) {
  out <- NULL; n <- nrow(r)
  for (i in seq_len(n)) {
    p <- r[i, ]; q <- r[if (i == n) 1 else i + 1, ]
    if (p[1] <= xmax) out <- rbind(out, p)
    if ((p[1] <= xmax) != (q[1] <= xmax)) {
      t <- (xmax - p[1]) / (q[1] - p[1])
      out <- rbind(out, c(xmax, p[2] + t * (q[2] - p[2])))
    }
  }
  unname(out)
}
C <- comb(2)
clipped <- sh_clip_right(C, EXTENT)

## wkpool at the exact rung: no vertex is duplicated, so no edge is shared.
pool0 <- merge_coincident(establish_topology(ring_wkt(clipped)))
shared_exact <- nrow(find_shared_edges(new_wkpool(pool_vertices(pool0),
  vctrs::field(pool0, ".vx0"), vctrs::field(pool0, ".vx1"))))

## The noded rung: split each edge at every pool vertex lying inside it (the
## general form of tilewarp's insertTouches(), exact for integer coordinates).
split_tjunctions <- function(V, s0, s1) {
  out0 <- integer(); out1 <- integer()
  for (i in seq_along(s0)) {
    a <- V[s0[i], ]; b <- V[s1[i], ]; d <- b - a
    cr <- (V[, 1] - a[1]) * d[2] - (V[, 2] - a[2]) * d[1]
    t <- ((V[, 1] - a[1]) * d[1] + (V[, 2] - a[2]) * d[2]) / sum(d^2)
    on <- which(cr == 0 & t > 0 & t < 1)
    chain <- c(s0[i], on[order(t[on])], s1[i])
    out0 <- c(out0, head(chain, -1)); out1 <- c(out1, tail(chain, -1))
  }
  list(s0 = out0, s1 = out1)
}
V <- as.matrix(pool_vertices(pool0)[, c("x", "y")])
vx <- pool_vertices(pool0)$.vx
s0 <- match(vctrs::field(pool0, ".vx0"), vx); s1 <- match(vctrs::field(pool0, ".vx1"), vx)
nd <- split_tjunctions(V, s0, s1)
pool1 <- new_wkpool(data.frame(.vx = seq_len(nrow(V)), x = V[, 1], y = V[, 2]), nd$s0, nd$s1)
sh <- find_shared_edges(pool1)
## a shared edge here is run once each way: its two passes cancel
bridge_edges <- unique(t(apply(cbind(nd$s0, nd$s1)[duplicated(paste(pmin(nd$s0, nd$s1), pmax(nd$s0, nd$s1))) |
  duplicated(paste(pmin(nd$s0, nd$s1), pmax(nd$s0, nd$s1)), fromLast = TRUE), , drop = FALSE], 1, sort)))
opposite <- all(sapply(seq_len(nrow(bridge_edges)), function(j) {
  hit <- which(pmin(nd$s0, nd$s1) == bridge_edges[j, 1] & pmax(nd$s0, nd$s1) == bridge_edges[j, 2])
  length(hit) == 2 && nd$s0[hit[1]] == nd$s1[hit[2]]
}))

## truth: each arm on its own, densified and warped
arms <- sf::st_cast(sf::st_intersection(poly_sfc(list(C)),
  sf::st_as_sfc(sf::st_bbox(c(xmin = -1e6, ymin = -1e6, xmax = EXTENT, ymax = 1e6)))), "POLYGON")
truth <- sf::st_union(do.call(c, lapply(seq_along(arms), function(i) {
  r <- sf::st_coordinates(arms[i])[, 1:2]; r <- r[-nrow(r), ]
  poly_sfc(list(warp(densify_ring(r))))
})))

## warp, then earcut (decido is an earcut port, as MapLibre's earcut is)
dens <- densify_ring(clipped)
W <- warp(dens)
warped_valid <- sf::st_is_valid(poly_sfc(list(W)))
ec <- matrix(decido::earcut(W), ncol = 3, byrow = TRUE)
ec_out <- vapply(seq_len(nrow(ec)), function(i)
  sum(as.numeric(sf::st_area(sf::st_difference(poly_sfc(list(W[ec[i, ], ])), sf::st_buffer(truth, 1e-6))))), 0)
bad <- which(ec_out > 1)

## triangulate in the source, then warp: cdtr with edge_sources, a frame of
## feature 0 to walk from, winding number per triangle, quality refinement
fr <- rbind(c(0, 0), c(EXTENT + 700, 0), c(EXTENT + 700, EXTENT), c(0, EXTENT))
P <- rbind(clipped, fr); n <- nrow(clipped)
S0 <- c(seq_len(n), n + 1:4); S1 <- c(c(2:n, 1), n + c(2:4, 1))
cd <- cdt_triangulate(P[, 1], P[, 2], S0, S1, erase = "hull", edge_sources = TRUE,
                      min_angle = 20, max_area = 20000)
wind <- cdt_winding(cd, owner = c(rep(1L, n), rep(0L, 4)), outside = c(100, 100))[, 1]
inside <- wind != 0
MW <- warp(cd$P)
flipped <- sum(sign(orient(cd$P, cd$T)) != sign(orient(MW, cd$T)))
mesh <- sf::st_union(do.call(c, lapply(which(inside), function(i) poly_sfc(list(MW[cd$T[i, ], ])))))
mesh_out <- sum(as.numeric(sf::st_area(sf::st_difference(mesh, sf::st_buffer(truth, 1e-6)))))
mesh_miss <- sum(as.numeric(sf::st_area(sf::st_difference(truth, sf::st_buffer(mesh, 1e-6)))))

bridge <- data.frame(
  measure = c("ring vertices after clip", "edges shared at the exact rung",
              "edges shared after splitting T-junctions", "shared edges run once each way",
              "warped ring valid", "earcut triangles", "earcut triangles over the gap",
              "earcut area outside the truth (unit^2)", "cdtr triangles (with frame)",
              "cdtr triangles inside (winding != 0)",
              "cdtr triangles flipped by the warp", "cdtr area outside the truth (unit^2)",
              "cdtr area missing from the truth (unit^2)", "truth area (unit^2)"),
  value = c(nrow(clipped), shared_exact, length(unique(sh$edge_key)), opposite, warped_valid, nrow(ec),
            length(bad), round(sum(ec_out[bad]), 1), nrow(cd$T), sum(inside), flipped,
            round(mesh_out, 1), round(mesh_miss, 1), round(as.numeric(sf::st_area(truth)), 1)))
write.csv(bridge, file.path(res_dir, "bridge.csv"), row.names = FALSE)
print(bridge)

## figure 1
png(file.path(fig_dir, "bridge.png"), width = 1500, height = 520, res = 110)
op <- par(mfrow = c(1, 3), mar = c(0.5, 0.5, 2.2, 0.5))
plot(NA, xlim = c(0, 4800), ylim = c(4000, 0), asp = 1, axes = FALSE, xlab = "", ylab = "")
polygon(clipped, col = "#cfe3f3", border = "#1f5f8b")
lines(rbind(C, C[1, ]), col = "grey60", lty = 3)
abline(v = EXTENT, lty = 2)
for (j in seq_len(nrow(bridge_edges))) {
  e <- V[bridge_edges[j, ], ]
  lines(e[, 1] + 60, e[, 2], col = "#e8743b", lwd = 3)
}
tj <- V[unique(c(nd$s0, nd$s1)), ]
points(V[V[, 1] == EXTENT, ], pch = 21, bg = "white", cex = 1.1)
title("source: clipped ring, edges run twice (orange)", font.main = 1, cex.main = 1)
plot(W, type = "n", asp = 1, axes = FALSE, xlab = "", ylab = "", ylim = rev(range(W[, 2])))
for (i in seq_len(nrow(ec))) polygon(W[ec[i, ], ], col = "#cfe3f3", border = "#1f5f8b", lwd = 0.3)
for (i in bad) polygon(W[ec[i, ], ], col = "#e8743b", border = "#a33333", lwd = 0.6)
lines(rbind(W, W[1, ]), lwd = 0.6)
title(sprintf("warp, then earcut: %d triangles over the gaps", length(bad)), font.main = 1, cex.main = 1)
plot(MW, type = "n", asp = 1, axes = FALSE, xlab = "", ylab = "", ylim = rev(range(MW[, 2])))
for (i in seq_len(nrow(cd$T))) polygon(MW[cd$T[i, ], ], col = if (inside[i]) "#cfe3f3" else NA,
                                      border = if (inside[i]) "#1f5f8b" else "grey80", lwd = 0.3)
title(sprintf("cdtr in the source, then warp: %d flipped, gaps empty", flipped), font.main = 1, cex.main = 1)
par(op); dev.off()

## -------------------------------------------------------------------------
## 2. Near misses: a hole vertex close to a slanted exterior edge
## -------------------------------------------------------------------------
near_case <- function(gap) {
  x0 <- runif(1, 800, 3000); y0 <- runif(1, 800, 3000); ang <- runif(1, 0, pi)
  u <- c(cos(ang), sin(ang)); nv <- c(-sin(ang), cos(ang)); L <- 400
  A <- c(x0, y0) - L * u; B <- c(x0, y0) + L * u; apex <- c(x0, y0) + 600 * nv
  hv <- c(x0, y0) + gap * nv + runif(1, -50, 50) * u
  list(ext = rbind(A, B, apex), hole = rbind(hv, hv + 80 * nv + 40 * u, hv + 80 * nv - 40 * u))
}
round_poly <- function(rings) poly_sfc(lapply(rings, round))
snap_round <- function(g) {
  ## GEOS snap rounding to the integer grid (GEOSGeom_setPrecision, which
  ## runs OverlayNG with a fixed precision model). Rings that already cross
  ## are noded first with make_valid. sf rounds inputs before its overlays
  ## rather than snap rounding, so the geos package is used here.
  x <- geos::as_geos_geometry(g)
  if (!geos::geos_is_valid(x)) x <- geos::geos_make_valid(x)
  geos::geos_set_precision(x, 1)
}
N <- 3000
cols <- c("densified_invalid_before_round", "rounded_invalid", "snap_rounded_invalid",
          "snap_rounded_off_grid", "mesh_inverted_before_round", "mesh_inverted_after_round",
          "mesh_collapsed_after_round")
tally <- matrix(0L, 2, length(cols), dimnames = list(c("4096", "8192"), cols))
for (i in seq_len(N)) {
  cs <- near_case(runif(1, 0.02, 1.5))
  q <- cdt_triangulate(c(cs$ext[, 1], cs$hole[, 1]), c(cs$ext[, 2], cs$hole[, 2]),
                       c(1, 2, 3, 4, 5, 6), c(2, 3, 1, 5, 6, 4), min_angle = 30,
                       erase = "holes", min_edge_length = 0)
  o_src <- sign(orient(q$P, q$T))
  for (k in 1:2) {
    rings <- list(warp(densify_ring(cs$ext, k = k), k), warp(densify_ring(cs$hole, k = k), k))
    g <- poly_sfc(rings)
    tally[k, 1] <- tally[k, 1] + !sf::st_is_valid(g)
    tally[k, 2] <- tally[k, 2] + !sf::st_is_valid(round_poly(rings))
    s <- tryCatch(snap_round(g), error = function(e) NULL)
    tally[k, 3] <- tally[k, 3] + (is.null(s) || !geos::geos_is_valid(s))
    if (!is.null(s)) { xy <- wk::wk_coords(s); tally[k, 4] <- tally[k, 4] + any(c(xy$x, xy$y) != round(c(xy$x, xy$y))) }
    Wf <- warp(q$P, k); Wr <- round(Wf)
    tally[k, 5] <- tally[k, 5] + any(o_src * sign(orient(Wf, q$T)) < 0)
    o_r <- sign(orient(Wr, q$T))
    tally[k, 6] <- tally[k, 6] + any(o_src * o_r < 0)
    tally[k, 7] <- tally[k, 7] + any(o_r == 0)
  }
}
near <- data.frame(grid = rownames(tally), trials = N, tally, check.names = FALSE)
write.csv(near, file.path(res_dir, "near-miss.csv"), row.names = FALSE)
print(near)

png(file.path(fig_dir, "near-miss.png"), width = 1000, height = 420, res = 110)
lab <- c("densified ring, before rounding", "densified ring, rounded",
         "densified ring, snap-rounded (GEOS)", "quality cdtr mesh, warped",
         "quality cdtr mesh, warped and rounded")
v <- 100 * tally[, c(1, 2, 3, 5, 6)] / N
op <- par(mar = c(4, 17, 2, 1))
v <- v[2:1, ]
bp <- barplot(v[, 5:1], beside = TRUE, horiz = TRUE, names.arg = rev(lab), las = 1,
              col = c("#e8743b", "#1f5f8b"), border = NA, xlim = c(0, max(v) * 1.2),
              xlab = "% of trials with crossing rings or inverted triangles", cex.names = 0.85)
text(v[, 5:1] + max(v) * 0.01, bp, sprintf("%.1f%%", v[, 5:1]), adj = 0, cex = 0.75)
legend("bottomright", c("4096-equivalent grid", "8192 grid (tilewarp)"),
       fill = c("#1f5f8b", "#e8743b"), border = NA, bty = "n", cex = 0.8)
title(sprintf("hole vertex 0.02 to 1.5 source units from a slanted edge, %d trials", N),
      font.main = 1, cex.main = 0.95)
par(op); dev.off()

## -------------------------------------------------------------------------
## 3. Edge semantics: a tile edge is straight in Mercator, not a geodesic
## -------------------------------------------------------------------------
## Horizontal tile edges are parallels. s2 joins the same ends with a great
## circle; how far does it stray, in metres and in output units?
sem <- do.call(rbind, lapply(c(4, 6, 8, 10, 12), function(z) {
  span <- 360 / 2^z; lat <- 70
  ln <- s2::s2_make_line(c(-75 - span / 2, -75 + span / 2), c(lat, lat))
  pts <- s2::s2_interpolate_normalized(ln, seq(0, 1, length.out = 201))
  gap <- max(abs(s2::s2_y(pts) - lat)) * pi / 180 * s2::s2_earth_radius_meters()
  unit <- WORLD / 2^z / EXTENT * cos(lat * pi / 180)
  data.frame(z = z, edge_km = round(s2::s2_length(ln) / 1000, 1),
             great_circle_vs_parallel_m = round(gap, 1),
             metres_per_unit_4096 = round(unit, 2), offset_units = round(gap / unit, 2))
}))
write.csv(sem, file.path(res_dir, "edge-semantics.csv"), row.names = FALSE)
print(sem)

writeLines(c(capture.output(sessionInfo()), capture.output(sf::sf_extSoftVersion())),
           file.path(res_dir, "session.txt"))
