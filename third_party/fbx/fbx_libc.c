/* C library functions for ufbx. The mathematics ones it calls (UFBX_EXTERNAL_MATH) have one version for the native build and
   the wasm64 build, so an .fbx imports to the same bytes in both: glibc and musl differ in the last bit of sin and atan, and
   the wasm runtime has no tan, acos, atan, rint or nextafter at all. Kernels: fdlibm's polynomials (__sin, __cos, atan).
   Angles in a file are degrees turned to radians; past 2^20 quarter turns the reduction loses digits but stays finite.
   ufbx_pow is only reached for material colours, which the importer does not read. */
#include <math.h>
#include <stdint.h>
#include <string.h>

const void *ludens_fbx_memchr(const void *data, int value, size_t n) {
    const unsigned char *p = (const unsigned char *)data;
    for (; n > 0; n--, p++) {
        if (*p == (unsigned char)value) return p;
    }
    return NULL;
}

static const double PIO2_1 = 1.57079632673412561417e+00;   /* first 33 bits of pi/2 */
static const double PIO2_2 = 6.07710050630396597660e-11;   /* second 33 bits */
static const double PIO2_3 = 2.02226624871116645580e-21;   /* third 33 bits */
static const double PIO2_3T = 8.47842766036889956997e-32;  /* the rest */
static const double TWO_OVER_PI = 6.36619772367581382433e-01;

double ufbx_fabs(double x) { return __builtin_fabs(x); }
double ufbx_sqrt(double x) { return __builtin_sqrt(x); }
double ufbx_copysign(double x, double y) { return __builtin_copysign(x, y); }
int ufbx_isnan(double x) { return x != x; }
double ufbx_fmin(double a, double b) { return b != b || a < b ? a : b; }
double ufbx_fmax(double a, double b) { return b != b || a > b ? a : b; }

double ufbx_rint(double x) {
    const double big = 4503599627370496.0;
    if (!(__builtin_fabs(x) < big)) return x;
    volatile double t = x < 0 ? x - big : x + big;
    return __builtin_copysign(x < 0 ? t + big : t - big, x);
}

double ufbx_floor(double x) {
    double r = ufbx_rint(x);
    return r > x ? r - 1 : r;
}

double ufbx_ceil(double x) {
    double r = ufbx_rint(x);
    return r < x ? __builtin_copysign(r + 1, x) : r;
}

double ufbx_nextafter(double x, double y) {
    if (x != x || y != y) return x + y;
    if (x == y) return y;
    uint64_t u;
    memcpy(&u, &x, 8);
    if (x == 0) {
        u = 1 | (y < 0 ? (uint64_t)1 << 63 : 0);
    } else if ((x < y) == (x > 0)) {
        u++;
    } else {
        u--;
    }
    memcpy(&x, &u, 8);
    return x;
}

double ufbx_pow(double x, double y) { return pow(x, y); }

/* x = n * pi/2 + hi + lo */
static int reduce(double x, double *hi, double *lo) {
    double n = ufbx_rint(x * TWO_OVER_PI);
    double a = x - n * PIO2_1;
    double w = n * PIO2_2;
    double t = a;
    a = t - w;
    w = (t - a) - w;
    double b = n * PIO2_3;
    t = a;
    a = t - b;
    w += (t - a) - b - n * PIO2_3T;
    *hi = a + w;
    *lo = (a - *hi) + w;
    double turns = n - 4 * ufbx_floor(n / 4);
    return turns == turns && __builtin_fabs(turns) < 4 ? (int)turns : 0;
}

static double k_sin(double x, double y) {
    double z = x * x, w = z * z;
    double r = 8.33333333332248946124e-03 + z * (-1.98412698298579493134e-04 + z * 2.75573137070700676789e-06) +
               z * w * (-2.50507602534068634195e-08 + z * 1.58969099521155010221e-10);
    double v = z * x;
    return x - ((z * (0.5 * y - v * r) - y) - v * -1.66666666666666324348e-01);
}

static double k_cos(double x, double y) {
    double z = x * x, w = z * z;
    double r = z * (4.16666666666666019037e-02 + z * (-1.38888888888741095749e-03 + z * 2.48015872894767294178e-05)) +
               w * w * (-2.75573143513906633035e-07 + z * (2.08757232129817482790e-09 + z * -1.13596475577881948265e-11));
    double hz = 0.5 * z;
    w = 1.0 - hz;
    return w + (((1.0 - w) - hz) + (z * r - x * y));
}

double ufbx_sin(double x) {
    double a, b;
    if (x - x != 0) return x - x;
    if (x == 0) return x;
    switch (reduce(x, &a, &b)) {
        case 0: return k_sin(a, b);
        case 1: return k_cos(a, b);
        case 2: return -k_sin(a, b);
        default: return -k_cos(a, b);
    }
}

double ufbx_cos(double x) {
    double a, b;
    if (x - x != 0) return x - x;
    switch (reduce(x, &a, &b)) {
        case 0: return k_cos(a, b);
        case 1: return -k_sin(a, b);
        case 2: return -k_cos(a, b);
        default: return k_sin(a, b);
    }
}

double ufbx_tan(double x) { return ufbx_sin(x) / ufbx_cos(x); }

double ufbx_atan(double x) {
    static const double hi[] = {4.63647609000806093515e-01, 7.85398163397448278999e-01, 9.82793723247329054082e-01, 1.57079632679489655800e+00};
    static const double lo[] = {2.26987774529616870924e-17, 3.06161699786838301793e-17, 1.39033110312309984516e-17, 6.12323399573676603587e-17};
    static const double at[] = {3.33333333333329318027e-01, -1.99999999998764832476e-01, 1.42857142725034663711e-01, -1.11111104054623557880e-01,
                                9.09088713343650656196e-02, -7.69187620504482999495e-02, 6.66107313738753120669e-02, -5.83357013379057348645e-02,
                                4.97687799461593236017e-02, -3.65315727442169155270e-02, 1.62858201153657823623e-02};
    if (x != x) return x;
    double a = __builtin_fabs(x);
    if (a >= 73786976294838206464.0) return __builtin_copysign(hi[3] + lo[3], x);
    if (a < 7.450580596923828125e-9) return x;
    int id = -1;
    double t = a;
    if (a >= 0.4375) {
        if (a < 0.6875) { id = 0; t = (2.0 * a - 1.0) / (2.0 + a); }
        else if (a < 1.1875) { id = 1; t = (a - 1.0) / (a + 1.0); }
        else if (a < 2.4375) { id = 2; t = (a - 1.5) / (1.0 + 1.5 * a); }
        else { id = 3; t = -1.0 / a; }
    }
    double z = t * t, w = z * z;
    double s1 = z * (at[0] + w * (at[2] + w * (at[4] + w * (at[6] + w * (at[8] + w * at[10])))));
    double s2 = w * (at[1] + w * (at[3] + w * (at[5] + w * (at[7] + w * at[9]))));
    double r = id < 0 ? t - t * (s1 + s2) : hi[id] - ((t * (s1 + s2) - lo[id]) - t);
    return __builtin_copysign(r, x);
}

double ufbx_atan2(double y, double x) {
    const double pi = 3.1415926535897931160e+00, pi_lo = 1.2246467991473531772e-16;
    if (x != x || y != y) return x + y;
    double ax = __builtin_fabs(x), ay = __builtin_fabs(y);
    int left = __builtin_signbit(x) != 0;
    double r;
    if (ay == 0) r = left ? pi : 0.0;
    else if (ax == 0) r = pi / 2;
    else if (ax > 1.7976931348623157e308 && ay > 1.7976931348623157e308) r = left ? 3 * (pi / 4) : pi / 4;
    else {
        double q = ay / ax;
        r = q > 18446744073709551616.0 ? pi / 2 : ufbx_atan(q);
        if (left) r = pi - (r - pi_lo);
    }
    return __builtin_copysign(r, y);
}

double ufbx_asin(double x) { return ufbx_atan2(x, __builtin_sqrt((1.0 - x) * (1.0 + x))); }

double ufbx_acos(double x) { return 2.0 * ufbx_atan2(__builtin_sqrt(1.0 - x), __builtin_sqrt(1.0 + x)); }
