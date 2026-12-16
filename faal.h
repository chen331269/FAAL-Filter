/* faal.h - FAAL side-chain, C99 single-header (MIT, (c) 2026 chen331269).
 *
 * Side-chain semantics (same as hosts/motionstudio/faal_sidechain.rhai):
 *  - judge stream: every 5 ms it copies the current sample into a 3-slot ring; the
 *    full ring is replayed newest-first (3 rows at 1.667 ms per row, at most
 *    one row per call) through the FAAL detector (stop score, sign crossing,
 *    vector reversal, hyst, freeze window). It only exports per-axis gains.
 *  - data stream: the real input sample passes through multiplied by the held
 *    gain (zero-order hold); the payback ledger and the pitch One Euro run on
 *    the real time axis.
 *  - faal_process() = one real input sample. Defaults = the shipped BASE layer.
 */
#ifndef FAAL_SIDECHAIN_H
#define FAAL_SIDECHAIN_H
#include <math.h>
#include <string.h>
#include <stdlib.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FaalParams {
    double peak_min;
    double rise;          /* s: FAAL_HYST_RISE_TIME */
    double fall;          /* s: FAAL_HYST_FALL_TIME */
    double fall_fast;     /* ms; 0 = fall*0.446 */
    double peak_decay;    /* s: FAAL_PEAK_DECAY_TIME */
    double sign_thr;      /* FAAL_SIGN_CHANGE_THR (0 disables the sign detector) */
    double freeze;        /* s: FAAL_FREEZE_DURATION_SEC */
    double suppress_thr;
    double freeze_mul;
    double smooth_time;   /* s: FAAL_SMOOTH_TIME_SEC (reversal reference low-pass) */
    double rev_on;        /* FAAL_ENABLE_VECTOR_REVERSAL */
    double rev_angle_rad; /* FAAL_DIR_CHANGE_ANGLE_RAD */
    double rev_mag;       /* FAAL_DIR_CHANGE_MAG_RATIO */
    double rev_freeze_dps;
    double report;        /* s: report_ms > 0 pins the judge dt */
    double max_steps;
    double led_max_deg;
    double pay_tau;       /* s */
    double pay_max_dps;
    double pay_gate_dps;
    double freeze_rec;    /* s */
    double freeze_in;     /* s */
    double pay_lin;       /* s */
    double oe_on;
    double y_min_cutoff_hz;
    double y_beta;
    double y_dcutoff_hz;
} FaalParams;

typedef struct Faal {
    /* detector state */
    double S[8];          /* per axis: peak, freeze clock, hyst, lastSign */
    double D[2];          /* reversal reference */
    double prevMag, turnHold, brakeHold, acc, nStep, frzIn, warm;
    double led[2], lout[3];
    double G[4];          /* gain_yaw, gain_pitch, freeze_rem_yaw, freeze_rem_pitch */
    /* derived params */
    double K[9];
    double smoothTime, revOn, revCos, revMag, revFreezeRef, revSin;
    double report, period, maxSteps, ledMax, payOn, invTau, payMax, payGate;
    double frzRec, payLin, payWin, payInv, oeOn, oeK[4], oeSt[4], payLeft[2];
    /* judge-stream wrapper */
    double ta, tr, pdt, rdt;
    double ring[3][3]; int ringLen;
    double pend[32][3]; int pendLen;
} Faal;

static double faal_clamp(double v, double lo, double hi) { if (v < lo) return lo; if (v > hi) return hi; return v; }
static double faal_cos_approx(double x) {
    const double pi = 3.14159265358979;
    double a = fabs(x); if (a > pi) a = pi;
    double s = 1.0; if (a > 1.5707963267949) { a = pi - a; s = -1.0; }
    double a2 = a * a;
    return s * (1.0 - a2 * (0.5 - a2 * (0.0416666667 - a2 * 0.0013888889)));
}

static void faal_defaults(FaalParams *p) {
    /* = BASE layer */
    memset(p, 0, sizeof(*p));
    p->peak_min = 2.2;
    p->rise = 0.0029; p->fall = 0.028; p->fall_fast = 0.0; p->peak_decay = 0.065;
    p->sign_thr = 1.0; p->freeze = 0.024; p->suppress_thr = 0.55; p->freeze_mul = 0.1;
    p->smooth_time = 0.0075;
    p->rev_on = 1.0; p->rev_angle_rad = 0.725; p->rev_mag = 0.0; p->rev_freeze_dps = 120.0;
    p->report = 0.0; p->max_steps = 1.0;
    p->led_max_deg = 0.8; p->pay_tau = 0.250; p->pay_max_dps = 1.0; p->pay_gate_dps = 2.0;
    p->freeze_rec = 0.0833333; p->freeze_in = 0.0; p->pay_lin = 0.075;
    p->oe_on = 1.0; p->y_min_cutoff_hz = 10.0; p->y_beta = 0.02; p->y_dcutoff_hz = 1.0;
}

static void faal_init(Faal *f, const FaalParams *p) {
    memset(f, 0, sizeof(*f));
    double fall = faal_clamp(p->fall, 0.0001, 1.0);
    double fastFall = fall * 0.446;
    if (p->fall_fast > 0.0) fastFall = faal_clamp(p->fall_fast / 1000.0, 0.0001, fall);
    f->K[0] = p->peak_min;
    f->K[1] = faal_clamp(p->rise, 0.0001, 1.0);
    f->K[2] = fastFall;
    f->K[3] = fall;
    f->K[4] = faal_clamp(p->peak_decay, 0.0001, 1.0);
    f->K[5] = p->sign_thr;
    f->K[6] = faal_clamp(p->freeze, 0.0, 1.0);
    f->K[7] = p->suppress_thr;
    f->K[8] = faal_clamp(p->freeze_mul, 0.0, 1.0);
    f->smoothTime = faal_clamp(p->smooth_time, 0.001, 1.0);
    f->revOn = p->rev_on;
    f->revCos = faal_clamp(faal_cos_approx(p->rev_angle_rad), -1.0, 1.0);
    f->revMag = faal_clamp(p->rev_mag, 0.0, 1.0);
    f->revFreezeRef = faal_clamp(p->rev_freeze_dps, 0.0, 500.0);
    f->revSin = p->sign_thr > 0.0 ? 1.0 : 0.0;
    f->report = faal_clamp(p->report, 0.0, 0.05);
    f->maxSteps = faal_clamp(p->max_steps, 1.0, 8.0);
    f->ledMax = p->led_max_deg < 0.0 ? 0.0 : p->led_max_deg;
    f->payOn = f->ledMax > 0.0 ? 1.0 : 0.0;
    f->invTau = 1.0 / faal_clamp(p->pay_tau, 0.001, 1.0);
    f->payMax = p->pay_max_dps < 0.0 ? 0.0 : p->pay_max_dps;
    f->payGate = p->pay_gate_dps < 0.0 ? 0.0 : p->pay_gate_dps;
    f->frzRec = p->freeze_rec > 0.0 ? p->freeze_rec : 0.0;
    f->frzIn = p->freeze_in;
    f->payLin = p->pay_lin;
    f->payWin = 2.0 * p->pay_lin;
    f->payInv = p->pay_lin > 0.0 ? 1.0 / (2.0 * p->pay_lin) : 0.0;
    f->oeOn = p->oe_on;
    { double om = faal_clamp(p->y_min_cutoff_hz, 0.01, 200.0);
      double ob = faal_clamp(p->y_beta, 0.0, 5.0);
      double fd = faal_clamp(p->y_dcutoff_hz, 0.01, 200.0);
      f->oeK[0] = 0.15915494309189535; f->oeK[1] = 1.0 / (6.283185307179586 * fd);
      f->oeK[2] = om; f->oeK[3] = ob; }
    f->G[0] = 1.0; f->G[1] = 1.0; f->G[2] = 0.0; f->G[3] = 0.0;
    f->pdt = 0.001; f->rdt = 0.001;
    f->warm = 1.0;
}

static void faal_reset(Faal *f) {
    f->S[0]=f->S[1]=f->S[2]=f->S[3]=f->S[4]=f->S[5]=f->S[6]=f->S[7]=0.0;
    f->D[0]=f->D[1]=0.0; f->prevMag=f->turnHold=f->brakeHold=f->acc=f->nStep=0.0;
    f->G[0]=1.0; f->G[1]=1.0; f->G[2]=0.0; f->G[3]=0.0;
}

/* One real sample. v = {yaw, pitch, unused} for components<=2
 * ({roll, pitch, yaw} when components==3). v is updated in place. dt in s. */
static void faal_process(Faal *f, double v[3], int components, double dt_in) {
    const double ROW = 0.00166667;
    double sx = v[0], sy = v[1], sz = v[2];
    f->rdt = dt_in;
    if (f->rdt != f->rdt) f->rdt = 0.0;
    if (f->rdt < 0.0) f->rdt = 0.0;
    if (f->rdt > 0.05) f->rdt = 0.05;
    if (f->rdt > 0.0) f->pdt = f->rdt; else f->rdt = f->pdt;
    f->ta += f->rdt; f->tr += f->rdt;
    if (f->ta >= 0.005) {
        f->ta -= 0.005; if (f->ta > 0.010) f->ta = 0.010;
        if (f->ringLen == 3) { memmove(f->ring[0], f->ring[1], 2 * 3 * sizeof(double)); f->ringLen = 2; }
        f->ring[f->ringLen][0] = sx; f->ring[f->ringLen][1] = sy; f->ring[f->ringLen][2] = sz; f->ringLen++;
        if (f->ringLen == 3) {
            double *p0 = f->pend[f->pendLen];
            if (f->pendLen + 3 > 32) { memmove(f->pend[0], f->pend[f->pendLen - 9], 9 * 3 * sizeof(double)); f->pendLen = 9; }
            p0 = f->pend[f->pendLen]; memcpy(p0, f->ring[2], 3 * sizeof(double)); f->pendLen++;
            memcpy(f->pend[f->pendLen], f->ring[1], 3 * sizeof(double)); f->pendLen++;
            memcpy(f->pend[f->pendLen], f->ring[0], 3 * sizeof(double)); f->pendLen++;
            while (f->pendLen > 9) { memmove(f->pend[0], f->pend[1], (f->pendLen - 1) * 3 * sizeof(double)); f->pendLen--; }
        }
    }
    if (f->tr > 0.004) f->tr = 0.004;
    for (int nrows = 0; nrows < 1; nrows++) {
        if (f->tr < ROW || f->pendLen == 0) break;
        f->tr -= ROW;
        double jx = f->pend[0][0], jy = f->pend[0][1], jz = f->pend[0][2];
        memmove(f->pend[0], f->pend[1], (f->pendLen - 1) * 3 * sizeof(double)); f->pendLen--;
        if (f->warm > 0.5) { f->warm = 0.0; continue; }
        double dt = ROW;
        if (f->report > 0.0) dt = f->report;
        else if (dt > 0.0) {
            if (f->period <= 0.0) f->period = dt;
            else if (dt > f->period * 3.0 || dt < f->period * 0.34) f->period = dt;
            else f->period = f->period + 0.2 * (dt - f->period);
            dt = f->period;
        } else dt = f->period > 0.0 ? f->period : 0.001;
        double acc = f->acc + dt;
        if (acc < 0.001) { f->acc = acc; continue; }
        if (!isfinite(jx + jy + jz)) { faal_reset(f); continue; }
        double yaw = jx, pitch = jy;
        if (components > 2) yaw = jz;
        double dx = f->D[0], dy = f->D[1];
        double revCos = f->revCos, revCos1 = revCos + 1.0;
        double mag = sqrt(yaw * yaw + pitch * pitch);
        double turnLvl = 0.0, refLen = sqrt(dx * dx + dy * dy);
        if (mag > 0.000001 && refLen > 0.000001) {
            double c = (dx * yaw + dy * pitch) / (refLen * mag);
            if (c < -1.0) c = -1.0; else if (c > 1.0) c = 1.0;
            double t = (revCos - c) / revCos1;
            if (t < 0.0) t = 0.0; else if (t > 1.0) t = 1.0;
            turnLvl = t;
        }
        double decay = exp(-dt / 0.12);
        double turnHold = f->turnHold * decay; if (turnLvl > turnHold) turnHold = turnLvl; f->turnHold = turnHold;
        double brake = 0.0, prevMag = f->prevMag;
        if (prevMag > mag && dt > 0.0) brake = (prevMag - mag) / (dt * 1000.0) / 2.0;
        f->prevMag = mag;
        double brakeHold = f->brakeHold * decay; if (brake > brakeHold) brakeHold = brake;
        if (brakeHold > 1.0) brakeHold = 1.0; f->brakeHold = brakeHold;
        const double *K = f->K;
        double k0 = K[0], k1 = K[1], k2 = K[2], k3 = K[3], k4 = K[4];
        double k6 = K[5], k7 = K[6], k9 = K[7], k10 = K[8];
        double k13 = turnHold * brakeHold; if (k13 < 0.0) k13 = 0.0; else if (k13 > 1.0) k13 = 1.0;
        double hr = 0.5 * k13 * k13, oneMinusK10 = 1.0 - k10;
        double pfx = f->S[0], frzx = f->S[1], hystx = f->S[2], lsx = f->S[3];
        double pfy = f->S[4], frzy = f->S[5], hysty = f->S[6], lsy = f->S[7];
        double frzRec = f->frzRec, smT = f->smoothTime;
        double revOn = f->revOn, revSin = f->revSin, revMag = f->revMag, revFreezeRef = f->revFreezeRef;
        double maxSteps = f->maxSteps, nStep = f->nStep;
        double gxx = 1.0, gyy = 1.0; int steps = 0;
        while (acc >= 0.001 && steps < maxSteps) {
            int big = acc > (maxSteps - steps + 1.0) * 0.001;
            double step = big ? acc : 0.001;
            acc = big ? 0.0 : acc - 0.001;
            steps++;
            double rise = 1.0 - exp(-step / k1), fast = 1.0 - exp(-step / k2), slow = 1.0 - exp(-step / k3);
            double pdec = exp(-step / k4), oneMinusRise = 1.0 - rise, stepMs = step * 1000.0;
            double frzWire = frzRec > 0.0 ? frzRec + f->frzIn : k7;
            double force = 0.0, arm = 1.0, alpha = 1.0 - exp(-step / smT);
            if (revOn > 0.5) {
                double plen = sqrt(dx * dx + dy * dy);
                if (plen > 0.000001 && mag > 0.000001) {
                    double c = (dx * yaw + dy * pitch) / (plen * mag);
                    if (c < -1.0) c = -1.0; if (c > 1.0) c = 1.0;
                    if (c < revCos) {
                        if (revSin > 0.5) {
                            double s2 = 1.0 - c * c;
                            if (s2 > 0.0 && sqrt(s2) > revMag) { force = 1.0; if (nStep <= 50.0) arm = 0.0; }
                        } else if (mag > revMag * plen) {
                            force = 1.0; if (nStep <= 50.0) arm = 0.0; if (plen <= revFreezeRef) arm = 0.0;
                            dx = yaw; dy = pitch;
                        }
                    }
                }
            }
            dx = dx + alpha * (yaw - dx); dy = dy + alpha * (pitch - dy);
            nStep += 1.0;
            double avx = fabs(yaw), fallx = fast + (slow - fast) * hystx;
            if (fallx < 0.0) fallx = 0.0; else if (fallx > 1.0) fallx = 1.0;
            if (avx > pfx) pfx = avx; else pfx = pfx * pdec;
            double rawx = pfx > k0 ? hr : 0.0; int evx = 0;
            if (k6 > 0.0 && pfx > k0 && avx > 0.000001) {
                if ((lsx > 0.000001 || lsx < -0.000001) && ((yaw < 0.0) != (lsx < 0.0))) {
                    double d = fabs(yaw - lsx); if (d / stepMs > k6) { rawx = 1.0; hystx = 1.0; evx = 1; }
                }
                lsx = yaw;
            }
            if (force > 0.5) { rawx = 1.0; hystx = 1.0; if (arm > 0.5) evx = 1; }
            if (rawx > hystx) hystx = hystx * oneMinusRise + rawx * rise; else hystx = hystx * (1.0 - fallx) + rawx * fallx;
            if (hystx < 0.0) hystx = 0.0; else if (hystx > 1.0) hystx = 1.0;
            gxx = 1.0 - hystx;
            if (k7 > 0.0) {
                if (hystx > k9 && (evx || frzx > 0.0)) frzx = frzWire;
                if (frzx > 0.0) {
                    if (frzRec > 0.0) {
                        double e = frzWire - frzx;
                        if (e < f->frzIn) { double a = e / f->frzIn; gxx = gxx * (1.0 - oneMinusK10 * (a * a)); }
                        else { double b = 1.0 - (e - f->frzIn) / frzRec; gxx = gxx * (1.0 - oneMinusK10 * b); }
                    } else gxx = gxx * k10;
                    frzx -= step; if (frzx < 0.0) frzx = 0.0;
                }
            }
            double avy = fabs(pitch), fally = fast + (slow - fast) * hysty;
            if (fally < 0.0) fally = 0.0; else if (fally > 1.0) fally = 1.0;
            if (avy > pfy) pfy = avy; else pfy = pfy * pdec;
            double rawy = pfy > k0 ? hr : 0.0; int evy = 0;
            if (k6 > 0.0 && pfy > k0 && avy > 0.000001) {
                if ((lsy > 0.000001 || lsy < -0.000001) && ((pitch < 0.0) != (lsy < 0.0))) {
                    double d = fabs(pitch - lsy); if (d / stepMs > k6) { rawy = 1.0; hysty = 1.0; evy = 1; }
                }
                lsy = pitch;
            }
            if (force > 0.5) { rawy = 1.0; hysty = 1.0; if (arm > 0.5) evy = 1; }
            if (rawy > hysty) hysty = hysty * oneMinusRise + rawy * rise; else hysty = hysty * (1.0 - fally) + rawy * fally;
            if (hysty < 0.0) hysty = 0.0; else if (hysty > 1.0) hysty = 1.0;
            gyy = 1.0 - hysty;
            if (k7 > 0.0) {
                if (hysty > k9 && (evy || frzy > 0.0)) frzy = frzWire;
                if (frzy > 0.0) {
                    if (frzRec > 0.0) {
                        double e = frzWire - frzy;
                        if (e < f->frzIn) { double a = e / f->frzIn; gyy = gyy * (1.0 - oneMinusK10 * (a * a)); }
                        else { double b = 1.0 - (e - f->frzIn) / frzRec; gyy = gyy * (1.0 - oneMinusK10 * b); }
                    } else gyy = gyy * k10;
                    frzy -= step; if (frzy < 0.0) frzy = 0.0;
                }
            }
            if (!isfinite(gxx + gyy)) {
                f->S[0]=f->S[1]=f->S[2]=f->S[3]=f->S[4]=f->S[5]=f->S[6]=f->S[7]=0.0;
                f->D[0]=f->D[1]=0.0; f->prevMag=f->turnHold=f->brakeHold=f->acc=f->nStep=0.0;
                f->G[0]=1.0; f->G[1]=1.0; f->G[2]=0.0; f->G[3]=0.0;
                gxx = 1.0; gyy = 1.0; frzx = 0.0; frzy = 0.0; continue;
            }
        }
        f->S[0]=pfx; f->S[1]=frzx; f->S[2]=hystx; f->S[3]=lsx;
        f->S[4]=pfy; f->S[5]=frzy; f->S[6]=hysty; f->S[7]=lsy;
        f->D[0]=dx; f->D[1]=dy; f->G[0]=gxx; f->G[1]=gyy; f->G[2]=frzx; f->G[3]=frzy;
        f->acc = acc; f->nStep = nStep;
    }
    if (f->warm > 0.5) return;
    double rpx = v[0], rpy = v[1], rpz = v[2];
    if (!isfinite(rpx + rpy + rpz)) { f->led[0]=f->led[1]=0.0; f->payLeft[0]=f->payLeft[1]=0.0; f->oeSt[0]=f->oeSt[1]=f->oeSt[2]=f->oeSt[3]=0.0; return; }
    double ryaw = rpx, rp = rpy;
    if (components > 2) ryaw = rpz;
    double rgY = f->G[0], rgP = f->G[1], fzx = f->G[2], fzy = f->G[3];
    double ryawO = ryaw * rgY, rpitO = rp * rgP, rstep = f->rdt;
    double ravx = fabs(ryaw), ravy = fabs(rp);
    double payOn = f->payOn, ledMax = f->ledMax, invTau = f->invTau, payMax = f->payMax, payGate = f->payGate;
    double payLin = f->payLin, payWin = f->payWin, payInv = f->payInv;
    double lx = f->led[0], ly = f->led[1], *pl = f->payLeft;
    if (payOn > 0.5) {
        double leak = 1.0 - rstep * invTau; if (leak < 0.0) leak = 0.0;
        lx += (ryaw - ryawO) * rstep;
        if (lx > ledMax) lx = ledMax; else if (lx < -ledMax) lx = -ledMax;
        if (fzx > 0.0) { }
        else if (lx != 0.0 && ((lx > 0.0) == (ryaw > 0.0)) && ravx >= payGate) {
            double r;
            if (payLin > 0.0) {
                if (pl[0] <= 0.0) pl[0] = payWin;
                double pp = 1.0 - pl[0] * payInv, s = pp * pp * (3.0 - 2.0 * pp), mm = payMax * s;
                double sust = fabs(lx) / pl[0]; if (sust < mm) mm = sust;
                r = lx < 0.0 ? -mm : mm;
            } else r = lx * invTau;
            double rx = r > payMax ? payMax : (r < -payMax ? -payMax : r);
            ryawO += rx; lx -= rx * rstep; if (lx * rx < 0.0) lx = 0.0;
            if (payLin > 0.0) pl[0] = pl[0] > rstep ? pl[0] - rstep : 0.0;
        } else { lx *= leak; pl[0] = 0.0; }
        ly += (rp - rpitO) * rstep;
        if (ly > ledMax) ly = ledMax; else if (ly < -ledMax) ly = -ledMax;
        if (fzy > 0.0) { }
        else if (ly != 0.0 && ((ly > 0.0) == (rp > 0.0)) && ravy >= payGate) {
            double r;
            if (payLin > 0.0) {
                if (pl[1] <= 0.0) pl[1] = payWin;
                double pp = 1.0 - pl[1] * payInv, s = pp * pp * (3.0 - 2.0 * pp), mm = payMax * s;
                double sust = fabs(ly) / pl[1]; if (sust < mm) mm = sust;
                r = ly < 0.0 ? -mm : mm;
            } else r = ly * invTau;
            double ry = r > payMax ? payMax : (r < -payMax ? -payMax : r);
            rpitO += ry; ly -= ry * rstep; if (ly * ry < 0.0) ly = 0.0;
            if (payLin > 0.0) pl[1] = pl[1] > rstep ? pl[1] - rstep : 0.0;
        } else { ly *= leak; pl[1] = 0.0; }
    }
    if (f->oeOn > 0.5) {
        double *st = f->oeSt;
        if (st[3] < 0.5) { st[0] = rpitO; st[1] = rpitO; st[2] = 0.0; st[3] = 1.0; }
        else {
            double d = 0.001;
            if (rstep == rstep && rstep > 0.000001 && rstep < 1.0) d = rstep;
            double dxo = (rpitO - st[0]) / d;
            double ad = 1.0 / (1.0 + f->oeK[1] / d);
            double dxh = st[2] + ad * (dxo - st[2]);
            double fc = f->oeK[2] + f->oeK[3] * fabs(dxh);
            double tau = f->oeK[0] / fc;
            double a = 1.0 / (1.0 + tau / d);
            double y = st[1] + a * (rpitO - st[1]);
            st[0] = rpitO; st[1] = y; st[2] = dxh; st[3] = 1.0;
            rpitO = y;
        }
    }
    f->led[0] = lx; f->led[1] = ly;
    if (components > 2) { f->lout[0] = rpx; f->lout[1] = rpitO; f->lout[2] = ryawO; }
    else { f->lout[0] = ryawO; f->lout[1] = rpitO; f->lout[2] = rpz; }
    v[0] = f->lout[0]; v[1] = f->lout[1]; v[2] = f->lout[2];
}

#ifdef __cplusplus
}
#endif
#endif