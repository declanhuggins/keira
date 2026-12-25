// SPDX-License-Identifier: MIT
#include "ScenePatterns.h"
#include <math.h>
#include <string.h>

enum Pattern {
    BLEND_GRADIENT,
    GRADIENT_FERRO_FLUID,
    GRADIENT_IRIDESCENT,
    FISH1,
    JELLYFISH1,
    BEAM_2_FADE,
    BUBBLE1,
    BUBBLE1NORMAL,
    BUBBLE2,
    BUBBLE3,
    DEBRIS1,
    DROP_NORMAL,
    FIRE1,
    FIRE2,
    FOG1,
    FOG3,
    FLARE_1,
    LIGHT_SHAFTS_0,
    LIGHT_SHAFTS_1,
    LIGHT_SHAFTS_4,
    LIGHT_SHAFTS_5,
    LIGHT_SHAFTS_6,
    LIGHTNING1,
    LIGHTNING3,
    GLYPH_0,
    GLYPH_1,
    GLYPH_2,
    GLYPH_4,
    WAVE,
    LEAVES1,
    LEAVES2,
    LEAVES3,
    LEAVES4,
    LEAVES5,
    LEAVES6,
    LEAVES7,
    LEAVES8,
    RAIN1,
    ROSEPETALS,
    SNOW,
    NORMAL_PINCH,
    NORMAL_PINCH_ROTATE,
    NORMAL_RING_SMOOTH,
    NORMAL_SPLASH,
    SPARKS_SHEET,
    SHARP_HALO,
    SHARP_HALO_NORMAL,
    SMOKE2,
    SMOKE2LIGHT,
    SMOKE4,
    STAR,
    RAIN_DROPS_SHEET,
    RAIN_DROPS_SHEET_NORMAL,
    VORONOI,
    VORONOI_LOCAL,
    PERLIN_256,
    UNIFORM_256
};

// Only the layout and playback contract come from the named resource.
// Pixels are synthesized in normalized cell coordinates below.
static const ScenePattern patterns[] = {
    [BLEND_GRADIENT] = {"gradient/blend_gradient", 256, 256, 1, 1, 1, 0},
    [GRADIENT_FERRO_FLUID] = {"gradient/gradient_ferro_fluid", 64, 2, 4, 1, 1, 0},
    [GRADIENT_IRIDESCENT] = {"gradient/gradient_iridescent", 64, 2, 4, 1, 1, 0},
    [FISH1] = {"particle/animals/fish1", 1024, 1024, 4, 4, 4, 0},
    [JELLYFISH1] = {"particle/animals/jellyfish1", 1024, 1024, 4, 6, 6, 0},
    [BEAM_2_FADE] = {"particle/beam/beam_2_fade", 32, 128, 2, 1, 1, 0},
    [BUBBLE1] = {"particle/bubbles/bubble1", 512, 512, 4, 6, 5, 0},
    [BUBBLE1NORMAL] = {"particle/bubbles/bubble1normal", 512, 512, 4, 1, 1, 1},
    [BUBBLE2] = {"particle/bubbles/bubble2", 512, 512, 4, 5, 6, 0},
    [BUBBLE3] = {"particle/bubbles/bubble3", 1024, 1024, 4, 8, 8, 0},
    [DEBRIS1] = {"particle/debris/debris1", 1024, 128, 1, 8, 1, 0},
    [DROP_NORMAL] = {"particle/drop_normal", 32, 128, 4, 1, 1, 0},
    [FIRE1] = {"particle/fire/fire1", 1024, 1024, 1, 8, 8, 0},
    [FIRE2] = {"particle/fire/fire2", 1024, 512, 1, 8, 4, 0},
    [FOG1] = {"particle/fog/fog1", 1024, 1024, 1, 8, 8, 0},
    [FOG3] = {"particle/fog/fog3", 1024, 1024, 2, 8, 8, 0},
    [FLARE_1] = {"particle/light/flare_1", 256, 256, 2, 1, 1, 0},
    [LIGHT_SHAFTS_0] = {"particle/light/light_shafts_0", 256, 512, 2, 1, 1, 0},
    [LIGHT_SHAFTS_1] = {"particle/light/light_shafts_1", 256, 512, 2, 1, 1, 0},
    [LIGHT_SHAFTS_4] = {"particle/light/light_shafts_4", 256, 256, 2, 1, 1, 0},
    [LIGHT_SHAFTS_5] = {"particle/light/light_shafts_5", 256, 256, 2, 1, 1, 0},
    [LIGHT_SHAFTS_6] = {"particle/light/light_shafts_6", 128, 512, 2, 1, 1, 0},
    [LIGHTNING1] = {"particle/lightning/lightning1", 1024, 512, 1, 8, 8, 0},
    [LIGHTNING3] = {"particle/lightning/lightning3", 1024, 1024, 1, 5, 10, 0},
    [GLYPH_0] = {"particle/magic/glyph_0", 1024, 1024, 2, 1, 1, 0},
    [GLYPH_1] = {"particle/magic/glyph_1", 1024, 1024, 2, 1, 1, 0},
    [GLYPH_2] = {"particle/magic/glyph_2", 1024, 1024, 2, 1, 1, 0},
    [GLYPH_4] = {"particle/magic/glyph_4", 1024, 1024, 2, 1, 1, 0},
    [WAVE] = {"particle/misc/wave", 512, 256, 2, 8, 3, 0},
    [LEAVES1] = {"particle/nature/leaves1", 512, 512, 4, 6, 5, 0},
    [LEAVES2] = {"particle/nature/leaves2", 512, 512, 4, 6, 5, 0},
    [LEAVES3] = {"particle/nature/leaves3", 512, 512, 4, 6, 5, 0},
    [LEAVES4] = {"particle/nature/leaves4", 512, 512, 4, 6, 5, 0},
    [LEAVES5] = {"particle/nature/leaves5", 512, 256, 4, 6, 5, 0},
    [LEAVES6] = {"particle/nature/leaves6", 512, 256, 4, 6, 5, 0},
    [LEAVES7] = {"particle/nature/leaves7", 512, 512, 4, 6, 5, 0},
    [LEAVES8] = {"particle/nature/leaves8", 512, 512, 4, 6, 5, 0},
    [RAIN1] = {"particle/nature/rain1", 1024, 1024, 1, 2, 2, 0},
    [ROSEPETALS] = {"particle/nature/rosepetals", 512, 128, 4, 5, 1, 0},
    [SNOW] = {"particle/nature/snow", 256, 256, 2, 2, 2, 0},
    [NORMAL_PINCH] = {"particle/normal_pinch", 64, 64, 4, 1, 1, 0},
    [NORMAL_PINCH_ROTATE] = {"particle/normal_pinch_rotate", 64, 64, 4, 1, 1, 0},
    [NORMAL_RING_SMOOTH] = {"particle/normal_ring_smooth", 64, 64, 4, 1, 1, 0},
    [NORMAL_SPLASH] = {"particle/normal_splash", 128, 128, 4, 1, 1, 0},
    [SPARKS_SHEET] = {"particle/shape/sparks_sheet", 256, 256, 2, 2, 2, 0},
    [SHARP_HALO] = {"particle/sharp_halo", 64, 64, 4, 1, 1, 0},
    [SHARP_HALO_NORMAL] = {"particle/sharp_halo_normal", 64, 64, 4, 1, 1, 0},
    [SMOKE2] = {"particle/smoke/smoke2", 1024, 1024, 2, 8, 8, 0},
    [SMOKE2LIGHT] = {"particle/smoke/smoke2light", 512, 512, 2, 8, 8, 0},
    [SMOKE4] = {"particle/smoke/smoke4", 1024, 512, 2, 8, 4, 0},
    [STAR] = {"particle/star", 64, 64, 4, 1, 1, 0},
    [RAIN_DROPS_SHEET] = {"particle/water/rain_drops_sheet", 256, 256, 2, 4, 4, 0},
    [RAIN_DROPS_SHEET_NORMAL] = {"particle/water/rain_drops_sheet_normal", 256, 256, 4, 4, 4, 0},
    [VORONOI] = {"pattern/voronoi", 256, 256, 4, 1, 1, 1},
    [VORONOI_LOCAL] = {"pattern/voronoi_local", 256, 256, 4, 1, 1, 1},
    [PERLIN_256] = {"util/perlin_256", 256, 256, 4, 1, 1, 1},
    [UNIFORM_256] = {"util/uniform_256", 256, 256, 4, 1, 1, 1},
};

static const int count = sizeof(patterns) / sizeof(*patterns);

const ScenePattern *scenePatternLookup(const char *name) {
    if (!name)
        return NULL;
    for (int i = 0; i < count; ++i) {
        if (!strcmp(name, patterns[i].name))
            return patterns + i;
    }
    return NULL;
}

static const double tau = 2 * M_PI;
static double sq(double x) { return x * x; }
static double bell(double x) { return exp(-x * x); }
static double sat(double x) { return fmin(1, fmax(0, x)); }
static double smooth(double x) {
    x = sat(x);
    return x * x * (3 - 2 * x);
}
static double mix(double a, double b, double t) { return a + t * (b - a); }
static uint8_t byte(double x) { return (uint8_t)(255 * sat(x / 255) + 0.5); }
static double hash(uint32_t x) {
    x ^= x >> 16;
    x *= 0x7feb352d;
    x ^= x >> 15;
    x *= 0x846ca68b;
    x ^= x >> 16;
    return (double)x / 4294967296.;
}

static double lattice(int x, int y, int n, int seed) {
    return hash(((x & (n - 1)) + n * (y & (n - 1))) + seed * 137);
}

static double noise(double x, double y, int n, int seed) {
    x *= n;
    y *= n;
    int i = floor(x), j = floor(y);
    double u = smooth(x - i), v = smooth(y - j);
    return mix(mix(lattice(i, j, n, seed), lattice(i + 1, j, n, seed), u),
               mix(lattice(i, j + 1, n, seed), lattice(i + 1, j + 1, n, seed), u), v);
}

// Advect concentric folds through a continuous, looping vector field.
// The Jacobian varies across the plume, gathering light into fine filaments.
static double plume(int kind, double x, double y, double t) {
    bool fire = kind == FIRE1 || kind == FIRE2, puff = kind == SMOKE2 || kind == SMOKE2LIGHT;
    double s = sin(tau * t), c = cos(tau * t);
    double life = sq(sin(M_PI * t)), edge = smooth(5 * (1 - x * x - y * y));
    if (!edge)
        return 0;
    double u = x, v = y;
    if (fire) {
        v += 1.15 * (t - .5);
        u += .14 * sin(6 * y + 10 * t);
    }
    if (kind == SMOKE2LIGHT)
        kind = SMOKE2;
    if (kind == FOG1) {
        // Keep a translucent centre when the emitter is large enough to
        // fill the viewport. Move the billows along a broad orbit.
        s *= .53;
        c *= .53;
        u = x * 1.02 - .06 - .12 * sin(4 * y);
        v = y * .86 + .05;
    }
    double grain = 0;
    for (int n = 64; n >= 4; n /= 2) {
        double dx = noise(u * .5 + .74 * s / n, v * .5 + .72 * c / n, n, kind + 1) - .5;
        double dy = noise(u * .5 - .81 * c / n, v * .5 + .66 * s / n, n, kind + 4) - .5;
        u += dx * 2.35 / n;
        v += dy * 2.35 / n;
        grain += dx * dy;
    }
    double r = hypot(u, v), folds = sq(cos(8 * u + 4 * v)) + .35 * sq(sin(17 * v - 5 * u));
    if (puff)
        return edge * 249 * smooth((1.03 - .54 * r - hypot(x, y) * .59) * 3) *
               (.93 + .08 * folds + .17 * grain);
    double wisps =
        (.18 + folds) * (.13 + 2.2 * bell((r - .49) * 9) + 1.3 * bell((r - .28) * 19)) * (1 + grain);
    if (fire) {
        if (kind == FIRE2)
            life = sq(sin(M_PI * sat(t * 1.13 + .063)));
        double envelope = bell(u / (kind == FIRE1 ? .39 : .62)) * bell(v / .79);
        return edge * life * envelope * pow(wisps, 1.33) * (kind == FIRE1 ? 33 : 85);
    }
    double density = bell(x / .63) * bell(y / .72);
    if (kind == SMOKE4)
        return edge * density * 132 * bell((r - .54) * 23);
    if (kind == FOG3)
        return edge * density * life * wisps * 32;
    double annulus = .28 + .72 * smooth((hypot(x, y) - .23) * 4);
    return edge * annulus * fmax(0, wisps - .08) * 43;
}

static double shafts(int kind, double x, double y) {
    double h = (y + 1) * .5, fade = smooth(h * 6.8) * sq(1 - h);
    if (kind == LIGHT_SHAFTS_6) {
        // A narrower bright column falls off sooner than the diffuse one.
        double onset = smooth((h - .016) / .157), z = fmax(0, h - .2);
        return onset * (98 * bell((x + .31) / .235) * bell(z / .335) +
                        186 * bell((x - .31) / .313) * bell(z / .235)) * smooth((.88 - h) * 6);
    }
    if (kind == LIGHT_SHAFTS_0) {
        double u = (x - .075) / (1 + .4 * h);
        return fade * (280 * exp(-sq(sq(u / .32))) + 58 * bell(u / .61)) *
               (.81 + .12 * cos(35 * u) + .07 * cos(113 * u));
    }
    double z = kind == LIGHT_SHAFTS_5 ? y : h - .04;
    double a = atan2(x, z), r = hypot(x, z), rays = 0;
    if (kind == LIGHT_SHAFTS_5) {
        for (int i = 0; i < 6; i++) {
            double d = a - ((i + .33) * tau / 6);
            rays += bell(sin(d) * 15) + .28 * bell(sin(d + .17) * 9);
        }
        return rays * 89 * smooth((r - .12) * 5) * smooth((1 - r) * 1.8) * (.65 + .35 * cos(51 * a));
    }
    if (z <= 0)
        return 0;
    int thin = kind == LIGHT_SHAFTS_1;
    for (int i = 0; i < 22; i++) {
        double d = a - (hash(7 + i) * 2 - 1) * 1.16;
        rays += bell(d / (thin ? .024 : .079)) * bell(r / (.34 + .55 * hash(i + 65)));
    }
    return rays * smooth(h * 8) * smooth((1 - r) * 2) * (thin ? 132 : 126) * (.76 + .24 * cos(87 * a));
}

static double burst(int kind, int frame, double x, double y) {
    double r = hypot(x, y), a = atan2(y, x);
    if (kind == STAR)
        return 255 * smooth((.6 + .18 * cos(8 * a) + .08 * sin(5 * a) - r) * 2.4);
    if (kind == FLARE_1) {
        double spike = bell(23 * sin(5 * a) * r) + bell(40 * sin(11 * a) * r) + bell(y * 120);
        return 255 * bell(r * 12) + 54 * spike * bell(r * 2.6) + 22 * bell(r * 5);
    }
    if (kind == SPARKS_SHEET) {
        double scale = 1 + frame * .59;
        return (380 * bell(3 * r * scale) + 255 * bell(35 * x * scale) * bell(y * scale * 1.5) +
                255 * bell(35 * y * scale) * bell(x * scale * 1.5)) *
               (frame == 3 ? .05 : 1);
    }
    if (kind == BEAM_2_FADE)
        return (242 * bell(x * 12) + 22 * bell(2 * x)) * bell(y * 2);
    return 255 * smooth((.94 - r) * 60);
}

// A bent lamina seen obliquely. Projected width, light and vein
// placement all follow the same tilt, including the edge-on pose.
static void leaf(int kind, int frame, double x, double y, uint8_t *p) {
    static const int palette[][3] = {{213, 81, 55},  {196, 93, 72}, {188, 123, 19},
                                     {201, 136, 20}, {193, 85, 53}, {137, 71, 52},
                                     {82, 122, 47},  {93, 126, 62}, {237, 169, 191}};
    int i = kind == ROSEPETALS ? 8 : kind - LEAVES1;
    double t = tau * frame / 30 + i * .8, tilt = cos(t + 1.1);
    double rot = i == 8 ? frame * 1.4 - .35 : (i >= 4 ? 1.2 : .4) + .51 * sin(t);
    double u = x * cos(rot) - y * sin(rot), v = x * sin(rot) + y * cos(rot);
    double width = .12 + .74 * fabs(tilt);
    if (i == 8)
        width = frame % 2 ? .267 : .69;
    if (i < 4)
        width *= i == 1 ? .44 : .78;
    if (i == 4 || i == 7)
        width *= .79;
    if (i == 5)
        width *= 1.13;
    double bend = i == 8 ? .28 : .18;
    double b = (u - bend * (v * v - .32) * (i == 8 ? 1 : sin(t))) / width;
    double a = atan2(b, v), r = hypot(b, v * 1.14), edge;
    if (i == 8)
        edge = 1 - .13 * v - .13 * bell((b + .12) * 5) * sat(-v) + .036 * sin(6 * a);
    else if (i < 4)
        edge = .83 + .19 * cos(5 * a) + .07 * sin(14 * a) + .046 * sin(31 * a) - .14 * v;
    else if (i >= 6)
        edge = .83 + .14 * cos(11 * a) + .05 * sin(6 * a);
    else
        edge = .89 + .07 * cos(2 * a) - .055 * fabs(sin(2 * a)) + .02 * cos(32 * a);
    double vein = bell(b * 60) + .48 * bell(sin(22 * (v + .53 * fabs(b))) * 8);
    double light = .97 + .09 * b + .09 * cos(3 * v + b) + .06 * tilt + .035 * sin(29 * b + v * 11);
    if (i == 8)
        light += .05 * cos(5 * b + v) + .05 * v;
    for (int j = 0; j < 3; j++)
        p[j] = byte(palette[i][j] * light + (i == 8 ? 2 : 21) * vein);
    p[3] = byte(255 * smooth((edge - r) * width * 35 + .5) * smooth((1 - x * x - y * y) * 18));
}

static double shard(int i, double x, double y) {
    const double radii[] = {.36, .235, .21, .29, .245, .106, .153, .139};
    double a = i * 2.1 + .6, u = x * cos(a) - y * sin(a), v = x * sin(a) + y * cos(a);
    double w = radii[i] * .94, r = fmax(fabs(u) * .67, fabs(v) * 1.64);
    r = fmax(r, .42 * fabs(u + v) + .75 * fabs(v - .2 * u));
    return 255 * smooth(64 * (w - r - .06 * fabs(u) * sin(i + 22 * v)));
}

// Distortion maps store coverage in red, dy in green and dx in alpha.
static void normal(int k, double x, double y, uint8_t *p) {
    double r = hypot(x, y), m = 255, d = 0;
    if (k == BUBBLE1NORMAL) {
        x = remainder(6 * x + .5, 1) * 2;
        y = remainder(4 * y + .5, 1) * 2;
        r = hypot(x, y);
        d = 40 * bell((r - .64) * 6);
    } else if (k == DROP_NORMAL) {
        d = -124 * tanh(24 * x) * smooth((1 - fabs(x)) * 1.7);
        m = 255 * bell(3.6 * x) * smooth(.7 - y * .55);
        x = 1;
        y = 0;
        r = 1;
    } else if (k == NORMAL_SPLASH) {
        d = 49 * cos(25 * r) * exp(-3 * r);
    } else if (k == NORMAL_RING_SMOOTH) {
        d = 98 * bell((r - .77) * 7) - 61 * bell((r - .36) * 4);
        m = 201 * bell((r - .61) * 4) + 28 * bell(r * 3);
    } else if (k == SHARP_HALO_NORMAL) {
        d = 120 * smooth(r);
        m = 255 * smooth((1 - r) * 32);
    } else {
        d = 119 * tanh(5 * r) * smooth((1 - r) * 2.4);
        m = 255 * smooth((1 - r) * (k == NORMAL_PINCH ? 2.6 : 1.65));
        if (k == NORMAL_PINCH_ROTATE) {
            double u = x;
            x = y;
            y = -u;
        }
    }
    d /= fmax(.001, r);
    p[0] = byte(m);
    p[1] = byte(127.5 + y * d);
    p[2] = 0;
    p[3] = byte(127.5 + x * d);
}

static void field(int kind, double x, double y, uint8_t *p) {
    if (kind == BLEND_GRADIENT) {
        p[0] = byte(255 * sat(pow(hypot(x, y) * .79, 1.15)));
        return;
    }
    double u = .5 + .5 * x, v = .5 + .5 * y;
    if (kind == VORONOI || kind == VORONOI_LOCAL) {
        double a = 10, b = 10;
        for (int j = -1; j <= 1; j++)
            for (int i = -1; i <= 1; i++) {
                int col = floor(8 * u) + i, row = floor(8 * v) + j;
                double d =
                    hypot(8 * u - col - lattice(col, row, 8, 19), 8 * v - row - lattice(col, row, 8, 29));
                b = fmin(b, fmax(a, d));
                a = fmin(a, d);
            }
        p[0] = p[1] = p[2] = byte(kind == VORONOI ? 156 * a : 210 * bell(13 * (b - a)));
        p[3] = 255;
    } else if (kind == GRADIENT_IRIDESCENT) {
        p[0] = byte(149 + 75 * cos(tau * u) + 36 * sin(10 * u + .3));
        p[1] = byte(161 + 33 * sin(tau * u));
        p[2] = byte(143 + 112 * smooth((u - .1) * 3.9));
        p[3] = 255;
    } else if (kind == GRADIENT_FERRO_FLUID) {
        double shine = 235 * smooth((u - .632) * 72) * bell(fmax(0, u - .656) * 15);
        p[0] = byte(shine + 9 * bell((u - .64) * 10));
        p[1] = byte(shine);
        p[2] = byte(shine + 30 * bell((u - .66) * 9));
        p[3] = 255;
    } else {
        // Compensate for the finite mean of the coarse octaves.
        const double means[] = {97, 149, 142, 101};
        const double gain[] = {110, 198, 159, 177};
        for (int j = 0; j < 4; j++) {
            if (kind == UNIFORM_256)
                p[j] = byte(510 * (hash((int)(u * 256) + 256 * (int)(v * 256) + 65536 * j) - .5));
            else {
                double z = 0;
                for (int n = 2; n <= 64; n *= 2)
                    z += (noise(u, v, n, 113 + j * n) - .5) / sqrt(n);
                p[j] = byte(means[j] + gain[j] * z);
            }
        }
    }
}

static void bubble(int k, double x, double y, double t, uint8_t *p) {
    double phase = t * tau;
    x *= 1.06 + .04 * sin(phase);
    y *= 1.17 - .09 * cos(phase);
    double r = hypot(x, y) + .012 * sin(6 * atan2(y, x) + phase);
    double glint = bell((x - .07) * 3) * bell((y + .64) * 3);
    double rim = bell((r - .95) * 11);
    double a = (k == BUBBLE1 ? 6 : 106) + 130 * rim + 178 * glint + 65 * pow(fmin(r, 1), 4);
    for (int j = 0; j < 3; j++)
        p[j] = byte(k == BUBBLE1 ? 245 : 154 + 54 * glint + 30 * rim + (j == 0 ? 12 : 0));
    p[3] = byte(a * smooth((1 - r) * 31));
}

// Branching electrical arcs. Hold the topology through each flash,
// with a shorter envelope for the secondary forks.
static double lightning(int kind, int i, double x, double y) {
    int period = kind == LIGHTNING1 ? 16 : 10, seed = 1 + i / period;
    double phase = (double)(i % period) / period, result = 0;
    for (int j = 0; j < 4; j++) {
        double u = x * .5 + .5, v = y;
        if (j) {
            double root = hash(57 * seed + j) * 1.4 - .7;
            u = root * .5 + .5 + fabs(y) * .11;
            v = (x - root) * 2;
            if ((j % 2 ? y : -y) < 0 || fabs(y) > .76)
                continue;
        }
        double line = 0;
        for (int n = 2; n <= 64; n *= 2)
            line += (noise(u, 0, n, seed + 31 * j + n) - .5) * 1.27 / sqrt(n);
        double d = (v - line) * 66;
        result += (264 * bell(d) + 60 * bell(d * .26)) * (j ? .57 : 1);
    }
    return (kind == LIGHTNING1 ? .55 : 1) * result * sat((1 - fabs(x)) * 10) *
           (bell((phase - .33) * 8) + .65 * bell((phase - .61) * 15));
}

static double weather(int k, int i, double x, double y) {
    if (k == RAIN1) {
        // Scatter narrow streaks within their lanes. A regular grid of
        // bright, parallel drops shimmers when an emitter scrolls quickly.
        double u = (x + .012 * y) * 55;
        int col = floor(u) + 64 + 128 * i;
        double cy = hash(col) * 1.9 - .95;
        double offset = .25 + .5 * hash(col + 481);
        double streak = bell(6.35 * (u - floor(u) - offset));
        return (14 + 49 * hash(col + 83)) * streak *
               bell((y - cy) / (.052 + .14 * hash(col + 32))) * smooth((1 - y * y) * 4);
    }
    double r = hypot(x, y), angle = atan2(y, x) + i;
    double a = remainder(angle, tau / 6);
    double u = r * cos(a), v = r * fabs(sin(a));
    double b = fabs(remainder(u - v * .88, .089)) + .06 * v;
    double edge = (i == 0 ? .74 : .91) - u - 1.34 * v + .08 * cos(43 * u + i);
    double crystal = fmin(v, b) + .006 * sin(x * 180) * cos(y * 174);
    return 255 * smooth((.026 - crystal) * 90) * smooth(21 * edge);
}

static void droplets(int k, int i, double x, double y, uint8_t *p) {
    double u = x * cos(i) - y * sin(i), v = x * sin(i) + y * cos(i);
    double w = .49 + .125 * cos(3 * i), h = .35 + .09 * sin(5 * i);
    double r = hypot(u / w, v / h) + .045 * sin(5 * atan2(y, x) + i);
    double coverage = smooth((1 - r) * 17);
    if (k == RAIN_DROPS_SHEET) {
        p[0] = 255;
        p[1] = byte(255 * coverage);
        return;
    }
    p[0] = byte(255 * coverage);
    p[2] = 0;
    p[1] = byte(mix(201, 127 + 221 * y, coverage));
    p[3] = byte(mix(201, 127 + 221 * x, coverage));
}

static double sigil(int k, double x, double y) {
    double r = hypot(x, y), a = atan2(y, x);
    if (k == GLYPH_4)
        return bell((r - .77) * 13) * (42 + 21 * cos(5 * a + 23 * r) + 19 * sin(17 * a - 45 * r));
    double ink = 0;
    for (int j = 0; j < 3; j++) {
        double d = fabs(r - (.7 + .105 * j));
        ink += 191 * bell(d * 119) + 52 * bell(d * 37);
    }
    double u = remainder(a, tau / 36);
    double v = r - .85;
    if (fabs(v) < .044)
        ink += 221 * bell((fabs(u) - .03 - .33 * v) * 134) + 155 * bell(v * 130);
    if (k != GLYPH_2) {
        double b = remainder(a, tau / 6);
        double d = hypot(r * cos(b) - .55, r * sin(b));
        ink += 220 * bell((d - .087) * 112) + 143 * bell((r - .61) * 110);
        int n = k == GLYPH_0 ? 6 : 3;
        for (int j = 0; j < n; j++)
            ink += 181 * bell((fabs(r * cos(a + j * M_PI / n)) - .31) * 144) * smooth((.62 - r) * 18);
    }
    return ink;
}

static void aquatic(int k, double x, double y, double t, uint8_t *p) {
    double a = t * tau;
    if (k == BUBBLE3) {
        double b = 0, haze = 0;
        for (int j = 1; j <= 6; j++) {
            double u = x - .36 * sin(7 * j + a), v = remainder(y + 2 * t + hash(j) * 2, 2);
            double r = hypot(u, 1.6 * v);
            haze += bell(r / .106) * smooth((1 - y * y) * 4);
            b += bell((r - .058) * 116) * smooth((1 - y * y) * 4) * (.58 + .39 * sin(j + a));
        }
        p[0] = byte(171 * b);
        p[1] = byte(231 * b + 70 * haze);
        p[2] = byte(239 * b + 76 * haze);
        p[3] = 255;
    } else if (k == FISH1) {
        double v = y - .12 - .145 * x * sin(a - 4 * x);
        double body = 1 - hypot((x + .18) / .69, v / .245);
        double tail = fmin(x - .28, .83 - x + .36 * fabs(v)) - 1.9 * fabs(v);
        double fin = .4 - fabs(v) - fabs(x + .1 + v * .31);
        double light = 1 + v + .13 * cos(30 * x) * sin(63 * v);
        if (hypot(x + .59, v + .05) < .029)
            light *= .13;
        p[0] = byte(55 * light);
        p[1] = byte(65 * light);
        p[2] = byte(49 * light);
        p[3] = byte(255 * smooth(fmax(body, fmax(fin, tail)) * 66));
    } else {
        double u = x + .39 * y, v = y - .65 - .03 * cos(a);
        double cap = hypot(u / (.23 + .044 * cos(a)), v / .155);
        double light = bell(cap) * 113 + 123 * bell((cap - 1) * 9) * sat(v * 14);
        for (int j = 0; j < 8; j++) {
            double strand = u - .023 * (j - 4) - .07 * sin(7 * v + a + j * .4) - .031 * cos(18 * v + j + a);
            light += 88 * bell(strand * 112) * sat(-v * 7) * sat(1 + v * .65);
        }
        p[0] = p[1] = p[2] = byte(light);
        p[3] = 255;
    }
}

static void pixel(int k, int i, double t, double x, double y, uint8_t *p, int channels) {
    double a = 0;
    if (k == BLEND_GRADIENT || k == GRADIENT_IRIDESCENT || k == GRADIENT_FERRO_FLUID || k >= VORONOI) {
        field(k, x, y, p);
        return;
    }
    if ((k >= LEAVES1 && k <= LEAVES8) || k == ROSEPETALS) {
        leaf(k, i, x, y, p);
        return;
    }
    if (k == DROP_NORMAL || k == BUBBLE1NORMAL || k == SHARP_HALO_NORMAL ||
        (k >= NORMAL_PINCH && k <= NORMAL_SPLASH)) {
        normal(k, x, y, p);
        return;
    }
    if (k == BUBBLE1 || k == BUBBLE2) {
        bubble(k, x, y, t, p);
        return;
    }
    if (k == FISH1 || k == JELLYFISH1 || k == BUBBLE3) {
        aquatic(k, x, y, t, p);
        return;
    }
    if (k == RAIN_DROPS_SHEET || k == RAIN_DROPS_SHEET_NORMAL) {
        droplets(k, i, x, y, p);
        return;
    }
    if (k == LIGHTNING1 || k == LIGHTNING3)
        a = lightning(k, i, x, y);
    else if (k == RAIN1 || k == SNOW)
        a = weather(k, i, x, y);
    else if (k >= GLYPH_0 && k <= GLYPH_4)
        a = sigil(k, x, y);
    else if (k == WAVE) {
        double r = hypot(2 * x, y + .74 - 1.48 * t) + .24 * (noise(x, y, 16, 8) - .5);
        a = 222 * bell((r - .49) * 17) * sq(sin(M_PI * t));
    } else if (k >= LIGHT_SHAFTS_0 && k <= LIGHT_SHAFTS_6)
        a = shafts(k, x, y);
    else if (k == DEBRIS1)
        a = shard(i, x, y);
    else if ((k >= FIRE1 && k <= FOG3) || (k >= SMOKE2 && k <= SMOKE4))
        a = plume(k, x, y, t);
    else
        a = burst(k, i, x, y);
    memset(p, 255, channels);
    p[k == SMOKE4 || k == WAVE ? 0 : channels - 1] = byte(a);
}

bool scenePatternDraw(const ScenePattern *spec, uint8_t *pixels, size_t length) {
    int k = 0;
    while (k < count && patterns + k != spec)
        ++k;
    if (k == count || !pixels || length != (size_t)spec->width * spec->height * spec->channels)
        return false;
    int cols = spec->columns, rows = spec->rows, w = spec->width / cols, h = spec->height / rows;
    for (int i = 0; i < cols * rows; i++) {
        int ox = ((i % cols) * spec->width + cols / 2) / cols,
            oy = ((i / cols) * spec->height + rows / 2) / rows;
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++) {
                uint8_t *p = pixels + ((oy + y) * spec->width + ox + x) * spec->channels;
                pixel(k, i, (double)i / (cols * rows), (2. * x + 1) / w - 1, (2. * y + 1) / h - 1, p,
                      spec->channels);
            }
        // Keep integrated brightness stable as the turbulence evolves.
        if (k == FOG1) {
            double target = 10.7 + 4.45 * sq(sin(M_PI * i / (cols * rows)));
            double sum = 0;
            uint8_t *base = pixels + oy * spec->width + ox;
            for (int y = 0; y < h; y++)
                for (int x = 0; x < w; x++)
                    sum += base[y * spec->width + x];
            double gain = target * w * h / fmax(1, sum);
            for (int y = 0; y < h; y++)
                for (int x = 0; x < w; x++) {
                    uint8_t *v = base + y * spec->width + x;
                    *v = byte(*v * gain);
                }
        }
    }
    return true;
}
