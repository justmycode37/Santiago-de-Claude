// The loop of rays.py: for each triangle (three places on the screen, one over the distance at each) the pixels it covers, the nearest wins.
#include <math.h>
void raster(long n, const double *sx, const double *sy, const double *iz, const unsigned char *kind, long lands, int W, int H, int *ids, double *Z, double *Zt, double *Zb) {
    // kind: 0 leave out, 1 land or not a bridge, 2 a bridge
    for (long k = 0; k < n; k++) {
        if (!kind[k]) continue;
        const double *x = sx + 3 * k, *y = sy + 3 * k, *z = iz + 3 * k;
        double lx = fmin(x[0], fmin(x[1], x[2])), hx = fmax(x[0], fmax(x[1], x[2])), ly = fmin(y[0], fmin(y[1], y[2])), hy = fmax(y[0], fmax(y[1], y[2]));
        if (hx < 0 || hy < 0 || lx > W || ly > H) continue;
        int x0 = lx > 0 ? (int)lx : 0, x1 = hx + 1 < W - 1 ? (int)hx + 1 : W - 1, y0 = ly > 0 ? (int)ly : 0, y1 = hy + 1 < H - 1 ? (int)hy + 1 : H - 1;
        double d = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0]);
        if (fabs(d) < 1e-9) continue;
        for (int j = y0; j <= y1; j++) for (int i = x0; i <= x1; i++) {
            double X = i + .5, Y = j + .5, u = ((X - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (Y - y[0])) / d, v = ((x[1] - x[0]) * (Y - y[0]) - (X - x[0]) * (y[1] - y[0])) / d;
            if (u < 0 || v < 0 || u + v > 1) continue;
            double w = z[0] * (1 - u - v) + z[1] * u + z[2] * v; long at = (long)j * W + i;
            if (k >= lands) { double *G = kind[k] == 2 ? Zb : Zt; if (w > G[at]) G[at] = w; }
            if (w > Z[at]) { Z[at] = w; ids[at] = (int)k; }
        }
    }
}
