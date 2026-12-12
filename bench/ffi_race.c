#define _POSIX_C_SOURCE 199309L
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

typedef struct {
  double x, y, vx, vy, m;
} Particle;

_Static_assert(sizeof(Particle) == 40, "Particle must be 40 bytes");

static double now_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void init_aos(Particle *ps, int n) {
  for (int i = 0; i < n; i++) {
    double f = (double)i / (double)n;
    double x = -1.8 + 3.6 * f;
    double y = -1.5 + 3.0 * ((double)((long long)i * 97LL % n) / (double)n);
    ps[i].x  = x;
    ps[i].y  = y;
    ps[i].vx = 0.4 * y;
    ps[i].vy = -0.4 * x;
    ps[i].m  = 1.0 + 0.5 * f;
  }
}

__attribute__((noinline))
static void step_aos(Particle *ps, int n, double dt) {
  for (int i = 0; i < n; i++) {
    double x  = ps[i].x;
    double y  = ps[i].y;
    double vx = ps[i].vx;
    double vy = ps[i].vy;
    double r2 = x * x + y * y + 0.25;
    double inv = 1.0 / r2;
    vx = vx + ((-1.5 * x - 0.8 * y) * inv - 0.02 * vx) * dt;
    vy = vy + ((-1.5 * y + 0.8 * x) * inv - 0.02 * vy) * dt;
    x = x + vx * dt;
    y = y + vy * dt;
    if (x > 2.0) { x = 2.0; vx = -0.9 * vx; }
    else if (x < -2.0) { x = -2.0; vx = -0.9 * vx; }
    if (y > 2.0) { y = 2.0; vy = -0.9 * vy; }
    else if (y < -2.0) { y = -2.0; vy = -0.9 * vy; }
    ps[i].x  = x;
    ps[i].y  = y;
    ps[i].vx = vx;
    ps[i].vy = vy;
  }
}

__attribute__((noinline))
static double checksum_aos(const Particle *ps, int n) {
  double s = 0.0;
  for (int i = 0; i < n; i++) {
    s += ps[i].x + ps[i].y + 0.5 * ps[i].m * (ps[i].vx * ps[i].vx + ps[i].vy * ps[i].vy);
  }
  return s;
}

static void init_soa(double *xs, double *ys, double *vxs, double *vys, double *ms, int n) {
  for (int i = 0; i < n; i++) {
    double f = (double)i / (double)n;
    double x = -1.8 + 3.6 * f;
    double y = -1.5 + 3.0 * ((double)((long long)i * 97LL % n) / (double)n);
    xs[i]  = x;
    ys[i]  = y;
    vxs[i] = 0.4 * y;
    vys[i] = -0.4 * x;
    ms[i]  = 1.0 + 0.5 * f;
  }
}

__attribute__((noinline))
static void step_vx(double *restrict vxs, const double *restrict xs, const double *restrict ys, double dt, int n) {
  for (int i = 0; i < n; i++) {
    vxs[i] = vxs[i] + (-1.5 * xs[i] - 0.8 * ys[i] - 0.02 * vxs[i]) * dt;
  }
}

__attribute__((noinline))
static void step_vy(double *restrict vys, const double *restrict xs, const double *restrict ys, double dt, int n) {
  for (int i = 0; i < n; i++) {
    vys[i] = vys[i] + (-1.5 * ys[i] + 0.8 * xs[i] - 0.02 * vys[i]) * dt;
  }
}

__attribute__((noinline))
static void step_pos(double *restrict pos, const double *restrict vel, double dt, int n) {
  for (int i = 0; i < n; i++) {
    pos[i] = pos[i] + vel[i] * dt;
  }
}

__attribute__((noinline))
static double checksum_soa(const double *xs, const double *ys, const double *vxs, const double *vys, const double *ms, int n) {
  double s = 0.0;
  for (int i = 0; i < n; i++) {
    s += xs[i] + ys[i] + 0.5 * ms[i] * (vxs[i] * vxs[i] + vys[i] * vys[i]);
  }
  return s;
}

int main(void) {
  const int N = 200000;
  const int STEPS = 50;
  const double DT = 0.005;
  const double total_psteps = (double)N * (double)STEPS;

  Particle *ps = malloc((size_t)N * sizeof(Particle));
  init_aos(ps, N);
  for (int w = 0; w < STEPS; w++) step_aos(ps, N, DT);
  volatile double sink = checksum_aos(ps, N);
  (void)sink;

  double best_aos = 1e9, chk_aos = 0.0;
  for (int rep = 0; rep < 3; rep++) {
    init_aos(ps, N);
    double t0 = now_s();
    for (int s = 0; s < STEPS; s++) step_aos(ps, N, DT);
    double dt = now_s() - t0;
    if (dt < best_aos) best_aos = dt;
    chk_aos = checksum_aos(ps, N);
  }

  double *xs  = malloc((size_t)N * sizeof(double));
  double *ys  = malloc((size_t)N * sizeof(double));
  double *vxs = malloc((size_t)N * sizeof(double));
  double *vys = malloc((size_t)N * sizeof(double));
  double *ms  = malloc((size_t)N * sizeof(double));

  init_soa(xs, ys, vxs, vys, ms, N);
  for (int w = 0; w < STEPS; w++) {
    step_vx(vxs, xs, ys, DT, N);
    step_vy(vys, xs, ys, DT, N);
    step_pos(xs, vxs, DT, N);
    step_pos(ys, vys, DT, N);
  }
  sink = checksum_soa(xs, ys, vxs, vys, ms, N);

  double best_soa = 1e9, chk_soa = 0.0;
  for (int rep = 0; rep < 3; rep++) {
    init_soa(xs, ys, vxs, vys, ms, N);
    double t0 = now_s();
    for (int s = 0; s < STEPS; s++) {
      step_vx(vxs, xs, ys, DT, N);
      step_vy(vys, xs, ys, DT, N);
      step_pos(xs, vxs, DT, N);
      step_pos(ys, vys, DT, N);
    }
    double dt = now_s() - t0;
    if (dt < best_soa) best_soa = dt;
    chk_soa = checksum_soa(xs, ys, vxs, vys, ms, N);
  }

  printf("AoS (C struct): %.6f ms (%.3f M psteps/s) chk=%.15g\n",
         best_aos * 1000.0, total_psteps / (best_aos * 1e6), chk_aos);
  printf("SoA (C arrays): %.6f ms (%.3f M psteps/s) chk=%.15g\n",
         best_soa * 1000.0, total_psteps / (best_soa * 1e6), chk_soa);

  free(ps); free(xs); free(ys); free(vxs); free(vys); free(ms);
  return 0;
}
