// faal_sidechain.rhai - side-chain FAAL: judge stream -> per-axis gain; real 1000 Hz stream x gain (ZOH).
// Defaults = BASE layer. ADS overrides FAAL_SIGN_CHANGE_THR=0; FIRE also FAAL_ENABLE_VECTOR_REVERSAL=0.
// faal_v19bramp13.rhai - 2026-12-09 - v19bramp6 + smoothstep payback,
// linear 83 ms freeze recovery and the optional two-phase freeze envelope
// (freeze_in_ms > 0). The v22 "resume cancels the freeze" arm-speed rule was
// removed: its arm speed was refreshed on every renewal step, so it never
// fired; the plain countdown is what the profile actually runs.
//
// Reference is v18 (faal_B_rev_mag_v18.rhai): peak tracker, squared stop score,
// sign detector, vector-reversal override, hysteresis, freeze window, 1 ms step
// clock, S/K/D. v19blean added the payback ledger, v19bramp the linear freeze
// ramp and the vertical One Euro, v19bramp6 the linear (constant-rate) payback
// window. v19bramp7 keeps the ledger, the freeze ramp, the sign detector, the
// One Euro and the output wiring exactly as v19bramp6 had them and changes only
// one thing: how the payback rate is computed. It is no longer a rectangle
// (constant led/pay_lin the whole way); it is a smoothstep over a doubled
// window, so the payback starts at zero instead of jumping to full rate.
//   book  led += (in - out) * step        clamped to +-led_max_deg
//   pay   p    = elapsed / (2 * pay_lin_ms)                p in [0,1]
//         s(p) = 3p^2 - 2p^3                              s(0)=0, s(1)=1
//         cap  = pay_max_dps * s(p)                       cap <= pay_max_dps
//         r    = sign(led) * min(cap, |led| / window_left)
//         only when sign(led) == sign(in) and |in| >= pay_gate_dps:
//             out += r,  led -= r * step                  never past the debt
//   else  the debt leaks: led *= (1 - step/pay_tau)         (no exp)
// Why the window is 2 x pay_lin_ms and not pay_lin_ms: the integral of s over
// [0,1] is 0.5, so a window twice as long pays 2 * 0.5 = 1.0 times the same
// peak rate worth of angle. The total angle returned for the same debt is
// therefore the same as v19bramp6's constant-rate window, while the
// instantaneous rate is 0 at the start and never exceeds pay_max_dps.
// Why the min() and not the bare envelope: the envelope alone does not depend on
// how much debt is left, so a ledger crumb (any residual booking - measured 1e-16
// deg on an ideal steady command) was paid at up to pay_max_dps for a whole
// window: +10 dps sawtooth on a 25 dps command, out 34 % above the command, and
// 4.5 deg "paid back" for a 1.6 deg debt. |led| / window_left is exactly "spread
// what is left over what is left of the window", so the rate vanishes with the
// debt, the total angle equals the debt, and the threshold-free ledger keeps
// working. The envelope only shapes the onset: below the sustain rate the rate
// follows s(p), above it the sustain rate wins.
// pay_lin_ms stays the NOMINAL length: the param keeps its meaning, the
// doubling is internal (payWin = 2 * payLin, payInv = 1 / payWin).
// Everything else is byte-for-byte v19bramp6.
// (v19bramp6 was a slimming pass: every floating point expression kept its
// operands and order, so its output was identical to v19bramp5.)
//   * oe_step() inlined (no call, no 4-element return array): -14 ops/sample;
//   * freeze duration, 1-rise, step*1000, 1-freeze_mul and the leak factor are
//     computed once per step instead of once per axis;
//   * D, turnHold, brakeHold, prevMag and revCos are read from `this` once per
//     sample; `pitch = sy` is not reassigned in the 3-component branch;
//   * dead reads dropped: dt_floor_ms, dedup, pay_tau (never read) and the K
//     slots drop_sens / drop_curve / force / freeze-arm (never read);
//   * comments compressed. 1321 -> 1248 ops peak, CSV-e17 0 diff.
// v19bramp7 costs +8 ops/sample on the ops-probe sweep (1181 -> 1189 mean,
// 1260 -> 1268 max, live profile params) - the smoothstep runs only on the
// samples that actually pay. Engine hard budget is 4096.
// Rejected: one 2-axis loop over [x, y] state arrays. Rhai charges per executed
// node, so the loop plus variable-indexed state cost +261 ops (1509) and would
// have failed "ops must drop". See REPORT-slim.md.
// State safety (a thrown error bypasses the instance for good): dt <= 0 reuses
// the last period (1 ms if none yet); a non-finite value wipes every state
// field and passes one frame through, so a NaN never reaches `this`; nothing on
// the path can divide by zero or index out of bounds. The payback divides by
// the window left (pl), which is reset to payWin before the division and is
// only decremented afterwards, so it is >= one step there.

fn clampv(v, lo, hi) {
    if v < lo { return lo; }
    if v > hi { return hi; }
    return v;
}

fn absv(v) {
    if v < 0.0 { return -v; }
    return v;
}

// Param lookup accepting both spellings: short names in ms ("rise_ms") and JSM
// names in s ("FAAL_HYST_RISE_TIME"). Init only, never per sample.
fn pms(params, shortKey, jsmKey, fallbackMs) {
    if shortKey != "" && params.contains(shortKey) { return params[shortKey] * 1.0; }
    if jsmKey != "" && params.contains(jsmKey) { return params[jsmKey] * 1000.0; }
    return fallbackMs;
}

fn pf(params, shortKey, jsmKey, fallback) {
    if shortKey != "" && params.contains(shortKey) { return params[shortKey] * 1.0; }
    if jsmKey != "" && params.contains(jsmKey) { return params[jsmKey] * 1.0; }
    return fallback;
}

// cos() for the reversal angle. The host exposes exp/sqrt but its cos is not
// guaranteed, and a missing function aborts every frame, so approximate:
// 6th-order Taylor on [0, pi/2], mirrored for the rest. Error < 1e-3.
fn cos_approx(x) {
    let pi = 3.14159265358979;
    let a = absv(x);
    if a > pi { a = pi; }
    let s = 1.0;
    if a > 1.5707963267949 { a = pi - a; s = -1.0; }
    let a2 = a * a;
    return s * (1.0 - a2 * (0.5 - a2 * (0.0416666667 - a2 * 0.0013888889)));
}

fn process(sample, params) {
    // ---------------------------------------------------------------- init
    if !this.contains("ok") {
        this.ok = true;
        // axis state, 4 each: [peak, freeze, hyst, lastSign]; D = reversal
        // reference, prevMag/holds = stop score, acc = duplicate-report clock
        this.S = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
        this.D = [0.0, 0.0];
        this.prevMag = 0.0; this.turnHold = 0.0; this.brakeHold = 0.0;
        this.acc = 0.0; this.lout = [0.0, 0.0, 0.0];
        this.nStep = 0.0; this.led = [0.0, 0.0];
        this.frzIn = 0.0;

        let fall = clampv(pms(params, "fall_ms", "FAAL_HYST_FALL_TIME", 28.0) / 1000.0, 0.0001, 1.0);
        let ff = pms(params, "fall_fast_ms", "FAAL_HYST_FALL_FAST_TIME", 0.0);
        let fastFall = fall * 0.446;
        if ff > 0.0 { fastFall = clampv(ff / 1000.0, 0.0001, fall); }

        // K: 0 peak_min 1 rise 2 fastFall 3 fall 4 peak_decay
        //    5 sign_thr 6 freeze 7 suppress_thr 8 freeze_mul
        this.K = [
            pf(params, "peak_min", "", 2.2),
            clampv(pms(params, "rise_ms", "FAAL_HYST_RISE_TIME", 2.9) / 1000.0, 0.0001, 1.0),
            fastFall,
            fall,
            clampv(pms(params, "peak_decay_ms", "FAAL_PEAK_DECAY_TIME", 65.0) / 1000.0, 0.0001, 1.0),
            pf(params, "sign_thr", "FAAL_SIGN_CHANGE_THR", 1.0),
            clampv(pms(params, "freeze_ms", "FAAL_FREEZE_DURATION_SEC", 24.0) / 1000.0, 0.0, 1.0),
            pf(params, "suppress_thr", "", 0.55),
            clampv(pf(params, "freeze_mul", "", 0.1), 0.0, 1.0),
        ];

        // The One Euro module (fc_min / beta / speed low-pass) was stripped on
        // 2026-11-15: FAAL suppresses only, smoothing is a separate stage.
        this.smoothTime = clampv(pms(params, "smooth_time_ms", "FAAL_SMOOTH_TIME_SEC", 7.5) / 1000.0, 0.001, 1.0);
        this.revOn = pf(params, "rev_on", "FAAL_ENABLE_VECTOR_REVERSAL", 1.0);
        // an explicit cos wins; otherwise take the angle the profile carries
        let rc = -2.0;
        if params.contains("rev_cos") { rc = params["rev_cos"] * 1.0; }
        this.revCos = if rc > -1.5 {
            clampv(rc, -1.0, 1.0)
        } else {
            clampv(cos_approx(pf(params, "rev_angle_rad", "FAAL_DIR_CHANGE_ANGLE_RAD", 0.725)), -1.0, 1.0)
        };
        this.revMag = clampv(pf(params, "rev_mag", "FAAL_DIR_CHANGE_MAG_RATIO", 0.0), 0.0, 1.0);
        this.revFreezeRef = clampv(pf(params, "rev_freeze_dps", "", 120.0), 0.0, 500.0);
        // the sign detector, if enabled, owns clean 180 deg reversals; this one
        // then only reinforces off-axis turns, exactly as the old version did
        this.revSin = if pf(params, "sign_thr", "FAAL_SIGN_CHANGE_THR", 1.0) > 0.0 { 1.0 } else { 0.0 };
        // Real report interval: report_ms > 0 pins it, otherwise it is estimated
        // from the gaps between genuinely new readings.
        this.report = clampv(pms(params, "report_ms", "", 0.0) / 1000.0, 0.0, 0.05);
        this.period = 0.0;
        // Worst case per sample decides whether the chain fits the host's
        // operation budget; one step keeps it small.
        this.maxSteps = clampv(pf(params, "max_steps", "", 1.0), 1.0, 8.0);

        // v19blean: the payback ledger, 4 parameters. led_max_deg = 0 switches
        // the whole post-stage off (payOn = 0), which is the regression mode
        // against v18: not "payback with a zero cap", the block is skipped.
        let ledMax = pf(params, "led_max_deg", "", 0.8);
        if ledMax < 0.0 { ledMax = 0.0; }
        this.ledMax = ledMax;
        this.payOn = if ledMax > 0.0 { 1.0 } else { 0.0 };
        let tau = clampv(pms(params, "pay_tau_ms", "", 250.0) / 1000.0, 0.001, 1.0);
        this.invTau = 1.0 / tau; // one division per instance, not per sample
        let pmx = pf(params, "pay_max_dps", "", 1.0);
        this.payMax = if pmx < 0.0 { 0.0 } else { pmx };
        let gate = pf(params, "pay_gate_dps", "", 2.0);
        this.payGate = if gate < 0.0 { 0.0 } else { gate };

        // v19bramp: freeze is a linear gain ramp, 0 (or missing) keeps the v18
        // window. v19bramp7: pay_lin_ms is the nominal payback length and the
        // smoothstep window is twice that long (area under s = 0.5, so a 2x
        // window returns the same total angle as the old constant-rate one).
        let fr = pms(params, "freeze_rec_ms", "", 83.3333) / 1000.0;
        this.frzRec = if fr > 0.0 { fr } else { 0.0 };
    // v24: two-sided envelope. The freeze point is the trough: a gentle
    // quadratic rise of the suppression before it, a steep fall after it.
    this.frzIn = pms(params, "freeze_in_ms", "", 0.0) / 1000.0;
        let plms = pms(params, "pay_lin_ms", "", 75.0) / 1000.0;
        this.payLin = plms;
        this.payWin = 2.0 * plms; // T_eff: the window actually spent paying
        this.payInv = if plms > 0.0 { 1.0 / (2.0 * plms) } else { 0.0 };

        // v19bramp5: One Euro on the vertical axis only, after the suppression
        // and the ledger, so those keep seeing v18's numbers untouched.
        this.oeOn = pf(params, "oe_on", "", 1.0);
        let om = clampv(pf(params, "y_min_cutoff_hz", "", 10.0), 0.01, 200.0);
        let ob = clampv(pf(params, "y_beta", "", 0.02), 0.0, 5.0);
        let fd = clampv(pf(params, "y_dcutoff_hz", "", 1.0), 0.01, 200.0);
        this.oeK = [0.15915494309189535, 1.0 / (6.283185307179586 * fd), om, ob];
        this.oeSt = [0.0, 0.0, 0.0, 0.0];
        this.payLeft = [0.0, 0.0];
        this.warm = 1.0;
    }

    // FAAL SIDECHAIN. Detector = delay1rev wrapper (a snapshot every 5 ms, 3-slot ring
    // newest first, 5/3 ms rows, at most ONE row per call) + FAAL detection
    // core with NO payback and NO One Euro. It exports per-axis gains
    // (1-hyst)*freeze_multiplier in this.G. Real stream = live sample, true
    // dt, every call: raw*gain (zero-order hold), then the kernel payback
    // and vertical One Euro on the real time axis.
    if !this.contains("ring") {
        this.ring = []; this.pend = []; this.ta = 0.0; this.tr = 0.0;
        this.G = [1.0, 1.0, 0.0, 0.0];
        this.pdt = 0.001; this.rdt = 0.001;
    }
    this.rdt = sample.dt;
    if this.rdt != this.rdt { this.rdt = 0.0; }
    if this.rdt < 0.0 { this.rdt = 0.0; }
    if this.rdt > 0.05 { this.rdt = 0.05; }
    if this.rdt > 0.0 { this.pdt = this.rdt; } else { this.rdt = this.pdt; }
    this.ta = this.ta + this.rdt;
    this.tr = this.tr + this.rdt;
    if this.ta >= 0.005 {
        this.ta = this.ta - 0.005;
        if this.ta > 0.010 { this.ta = 0.010; }
        this.ring.push([sample.x, sample.y, sample.z]);
        if this.ring.len() > 3 { this.ring.shift(); }
        if this.ring.len() == 3 {
            this.pend.push(this.ring[2]); this.pend.push(this.ring[1]); this.pend.push(this.ring[0]);
            while this.pend.len() > 9 { this.pend.shift(); }
        }
    }
    if this.tr > 0.004 { this.tr = 0.004; }
    for nrows in 0..1 {
        if this.tr < 0.00166667 || this.pend.len() == 0 { break; }
        this.tr = this.tr - 0.00166667;
        let sx = this.pend[0][0]; let sy = this.pend[0][1]; let sz = this.pend[0][2];
        this.pend.shift();
        if this.warm > 0.5 {
            this.warm = 0.0;
            continue;
        }
        let dt = 0.00166667;
    if this.report > 0.0 {
        dt = this.report;
    } else if dt > 0.0 {
        if this.period <= 0.0 { this.period = dt; }
        else if dt > this.period * 3.0 || dt < this.period * 0.34 { this.period = dt; }
        else { this.period = this.period + 0.2 * (dt - this.period); }
        dt = this.period;
    } else {
        // dt <= 0 (repeated report or clock glitch) must not stall the filter
        // or reach a division by zero: reuse the last period, 1 ms if none yet.
        dt = if this.period > 0.0 { this.period } else { 0.001 };
    }
        let acc = this.acc + dt;
        if acc < 0.001 {
            this.acc = acc;
            continue;
        }
    if !is_finite(sx + sy + sz) {
        this.S = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
        this.D = [0.0, 0.0];
        this.prevMag = 0.0; this.turnHold = 0.0; this.brakeHold = 0.0;
        this.acc = 0.0; this.nStep = 0.0;
        this.G = [1.0, 1.0, 0.0, 0.0];
        continue; // neutral gains; keep real-stream state
    }
    let roll = 0.0;
    let yaw = sx;
    let pitch = sy;
    if sample.components > 2 { roll = sx; yaw = sz; }

    // Stop score, once per sample: "turned recently" x "braked recently". The
    // two peaks happen at different moments (you turn, then you brake), so each
    // keeps a ~120 ms hold; the holds decay with exp(-dt/0.12), which keeps the
    // behaviour identical at any host rate. No parameters: 120 ms and 2 dps/ms
    // are baked in.
    let dx = this.D[0];
    let dy = this.D[1];
    let revCos = this.revCos;
    let revCos1 = revCos + 1.0;
    let mag = sqrt(yaw * yaw + pitch * pitch);
    let turnLvl = 0.0;
    let refLen = sqrt(dx * dx + dy * dy);
    if mag > 0.000001 && refLen > 0.000001 {
        let c = (dx * yaw + dy * pitch) / (refLen * mag);
        if c < -1.0 { c = -1.0; } else if c > 1.0 { c = 1.0; }
        let t = (revCos - c) / revCos1;
        if t < 0.0 { t = 0.0; } else if t > 1.0 { t = 1.0; }
        turnLvl = t;
    }
    let decay = exp(-dt / 0.12);
    let turnHold = this.turnHold * decay;
    if turnLvl > turnHold { turnHold = turnLvl; }
    this.turnHold = turnHold;

    let brake = 0.0;
    let prevMag = this.prevMag;
    if prevMag > mag && dt > 0.0 { brake = (prevMag - mag) / (dt * 1000.0) / 2.0; }
    this.prevMag = mag;
    let brakeHold = this.brakeHold * decay;
    if brake > brakeHold { brakeHold = brake; }
    if brakeHold > 1.0 { brakeHold = 1.0; }
    this.brakeHold = brakeHold;

    // The step-loop state lives in locals for the whole sample and is written
    // back once at the end: same values, far fewer map/array operations.
    // v18 wrote the stop score into K[13]; here it is one local less.
    let K = this.K;
    let k0 = K[0]; let k1 = K[1]; let k2 = K[2]; let k3 = K[3]; let k4 = K[4];
    let k6 = K[5]; let k7 = K[6]; let k9 = K[7]; let k10 = K[8];
    let k13 = turnHold * brakeHold;
    if k13 < 0.0 { k13 = 0.0; } else if k13 > 1.0 { k13 = 1.0; }
    let hr = 0.5 * k13 * k13;
    let oneMinusK10 = 1.0 - k10;

    let S = this.S;
    let pfx = S[0]; let frzx = S[1]; let hystx = S[2]; let lsx = S[3];
    let pfy = S[4]; let frzy = S[5]; let hysty = S[6]; let lsy = S[7];
    let frzRec = this.frzRec;
    let smT = this.smoothTime;
    let revOn = this.revOn; let revSin = this.revSin;
    let revMag = this.revMag; let revFreezeRef = this.revFreezeRef;
    let maxSteps = this.maxSteps; let nStep = this.nStep;
    let gxx = 1.0;
    let gyy = 1.0;
    let steps = 0;

    // One 1 ms step covers a 250 Hz pad report; max_steps leaves headroom for a
    // slower pad without risking the per-sample operation budget.
    while acc >= 0.001 && steps < maxSteps {
        // Spend it in one step when the remaining steps could not cover it: the
        // per-sample budget is finite and an overrun bypasses the whole filter,
        // so the cost stays at maxSteps axis-pairs per sample.
        let big = acc > (maxSteps - steps + 1.0) * 0.001;
        let step = if big { acc } else { 0.001 };
        acc = if big { 0.0 } else { acc - 0.001 };
        steps = steps + 1;

        // dt- and K-only, identical for x and y: v18 ran 8 exp per step here
        // (4 per axis), this runs 5 including the clock's alpha below.
        let rise = 1.0 - exp(-step / k1);
        let fast = 1.0 - exp(-step / k2);
        let slow = 1.0 - exp(-step / k3);
        let pdec = exp(-step / k4);
        let oneMinusRise = 1.0 - rise;
        let stepMs = step * 1000.0;
        let frzWire = if frzRec > 0.0 { frzRec + this.frzIn } else { k7 };

        let force = 0.0;
        let arm = 1.0;

        // vector reversal, judged before this sample is absorbed
        let alpha = 1.0 - exp(-step / smT);
        if revOn > 0.5 {
            let plen = sqrt(dx * dx + dy * dy);
            if plen > 0.000001 && mag > 0.000001 {
                let c = (dx * yaw + dy * pitch) / (plen * mag);
                if c < -1.0 { c = -1.0; }
                if c > 1.0 { c = 1.0; }
                if c < revCos {
                    // two modes, chosen once at init from the sign detector:
                    //   sign_thr > 0  -> |sin| gate, the old reinforcement role; a
                    //                    clean 180 deg reversal belongs to the
                    //                    sign detector, so it stays out of its way
                    //   sign_thr == 0 -> magnitude gate, it owns 180 deg too
                    if revSin > 0.5 {
                        // |sin| gate, no absorption, no freeze gate - it re-fires
                        // while the reference catches up.
                        let s2 = 1.0 - c * c;
                        if s2 > 0.0 && sqrt(s2) > revMag {
                            force = 1.0;
                            if nStep <= 50.0 { arm = 0.0; }
                        }
                    } else {
                        // on its own it must cover 180 deg: magnitude ratio, one
                        // trigger per reversal, and a slow reference only dips
                        if mag > revMag * plen {
                            force = 1.0;
                            if nStep <= 50.0 { arm = 0.0; }
                            if plen <= revFreezeRef { arm = 0.0; }
                            dx = yaw;
                            dy = pitch;
                        }
                    }
                }
            }
        }
        dx = dx + alpha * (yaw - dx);
        dy = dy + alpha * (pitch - dy);
        nStep = nStep + 1.0;

        // ---------------------------------------------------------- axis x
        // v18 fn axis(yaw, step, [S0..S3], K), statement for statement. The fall
        // coefficient is taken from the *incoming* hyst, exactly like v18: the
        // sign/force overrides below must not feed back into it.
        let avx = if yaw < 0.0 { -yaw } else { yaw };
        let fallx = fast + (slow - fast) * hystx;
        if fallx < 0.0 { fallx = 0.0; } else if fallx > 1.0 { fallx = 1.0; }
        if avx > pfx { pfx = avx; }
        else { pfx = pfx * pdec; }

        let rawx = if pfx > k0 { hr } else { 0.0 };

        let evx = false;
        if k6 > 0.0 && pfx > k0 && avx > 0.000001 {
            if (lsx > 0.000001 || lsx < -0.000001) && ((yaw < 0.0) != (lsx < 0.0)) {
                let d = yaw - lsx;
                if d < 0.0 { d = -d; }
                if d / stepMs > k6 { rawx = 1.0; hystx = 1.0; evx = true; }
            }
            lsx = yaw;
        }
        if force > 0.5 {
            rawx = 1.0;
            hystx = 1.0;
            // a force may still only suppress, without arming the freeze window
            if arm > 0.5 { evx = true; }
        }

        if rawx > hystx { hystx = hystx * oneMinusRise + rawx * rise; }
        else { hystx = hystx * (1.0 - fallx) + rawx * fallx; }
        if hystx < 0.0 { hystx = 0.0; } else if hystx > 1.0 { hystx = 1.0; }

        gxx = 1.0 - hystx;

        if k7 > 0.0 {
            if hystx > k9 && (evx || frzx > 0.0) { frzx = frzWire; }
            if frzx > 0.0 {
                // ramp: gain starts at k10 and reaches 1 linearly as frzx -> 0
                if frzRec > 0.0 {
                    // v24: quadratic rise into the trough, linear fall out of it,
                    // so the freeze point is the middle of a smooth valley.
                    { let e = frzWire - frzx;
                      if e < this.frzIn {
                          let a = e / this.frzIn;
                          gxx = gxx * (1.0 - oneMinusK10 * (a * a));
                      } else {
                          let b = 1.0 - (e - this.frzIn) / frzRec;
                          gxx = gxx * (1.0 - oneMinusK10 * b);
                      } }
                }
                else { gxx = gxx * k10; }
                frzx = frzx - step;
                if frzx < 0.0 { frzx = 0.0; }
            }
        }

        // ---------------------------------------------------------- axis y
        let avy = if pitch < 0.0 { -pitch } else { pitch };
        let fally = fast + (slow - fast) * hysty;
        if fally < 0.0 { fally = 0.0; } else if fally > 1.0 { fally = 1.0; }
        if avy > pfy { pfy = avy; }
        else { pfy = pfy * pdec; }

        let rawy = if pfy > k0 { hr } else { 0.0 };

        let evy = false;
        if k6 > 0.0 && pfy > k0 && avy > 0.000001 {
            if (lsy > 0.000001 || lsy < -0.000001) && ((pitch < 0.0) != (lsy < 0.0)) {
                let d = pitch - lsy;
                if d < 0.0 { d = -d; }
                if d / stepMs > k6 { rawy = 1.0; hysty = 1.0; evy = true; }
            }
            lsy = pitch;
        }
        if force > 0.5 {
            rawy = 1.0;
            hysty = 1.0;
            if arm > 0.5 { evy = true; }
        }

        if rawy > hysty { hysty = hysty * oneMinusRise + rawy * rise; }
        else { hysty = hysty * (1.0 - fally) + rawy * fally; }
        if hysty < 0.0 { hysty = 0.0; } else if hysty > 1.0 { hysty = 1.0; }

        gyy = 1.0 - hysty;

        if k7 > 0.0 {
            if hysty > k9 && (evy || frzy > 0.0) { frzy = frzWire; }
            if frzy > 0.0 {
                if frzRec > 0.0 {
                    { let e = frzWire - frzy;
                      if e < this.frzIn {
                          let a = e / this.frzIn;
                          gyy = gyy * (1.0 - oneMinusK10 * (a * a));
                      } else {
                          let b = 1.0 - (e - this.frzIn) / frzRec;
                          gyy = gyy * (1.0 - oneMinusK10 * b);
                      } }
                }
                else { gyy = gyy * k10; }
                frzy = frzy - step;
                if frzy < 0.0 { frzy = 0.0; }
            }
        }

        // A non-finite value must never cost the instance its life: a thrown
        // error - or a non-finite number written into `this` - bypasses it for
        // good. Wipe every field so the next frame starts like a fresh instance
        // and pass this one straight through. Nothing is stored before this.
        // detector only: a non-finite gain resets detection, never the real ledger
        if !is_finite(gxx + gyy) {
            this.S = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0];
            this.D = [0.0, 0.0];
            this.prevMag = 0.0; this.turnHold = 0.0; this.brakeHold = 0.0;
            this.acc = 0.0; this.nStep = 0.0;
            this.G = [1.0, 1.0, 0.0, 0.0];
            gxx = 1.0; gyy = 1.0; frzx = 0.0; frzy = 0.0;
            continue;
        }
    }
        // write back the detector state and export its suppression gains
        this.S = [pfx, frzx, hystx, lsx, pfy, frzy, hysty, lsy];
        this.D = [dx, dy];
        this.G = [gxx, gyy, frzx, frzy];
        this.acc = acc;
        this.nStep = nStep;
    }

    // REAL STREAM: every live sample, true dt; gain, ledger, One Euro.
    if this.warm > 0.5 { return [sample.x, sample.y, sample.z]; }
    let rpx = sample.x; let rpy = sample.y; let rpz = sample.z;
    if !is_finite(rpx + rpy + rpz) {
        // never let NaN/Inf into `this`: drop the real-stream state only
        this.led = [0.0, 0.0]; this.payLeft = [0.0, 0.0]; this.oeSt = [0.0, 0.0, 0.0, 0.0];
        return this.lout;
    }
    let rroll = 0.0;
    let ryaw = rpx;
    let rp = rpy;
    if sample.components > 2 { rroll = rpx; ryaw = rpz; }
    let G = this.G;
    let rgY = G[0]; let rgP = G[1]; let fzx = G[2]; let fzy = G[3];
    let ryawO = ryaw * rgY;
    let rpitO = rp * rgP;
    let rstep = this.rdt;
    let ravx = if ryaw < 0.0 { -ryaw } else { ryaw };
    let ravy = if rp < 0.0 { -rp } else { rp };
    let payOn = this.payOn; let ledMax = this.ledMax; let invTau = this.invTau;
    let payMax = this.payMax; let payGate = this.payGate;
    let payLin = this.payLin; let payWin = this.payWin; let payInv = this.payInv;
    let led = this.led; let lx = led[0]; let ly = led[1];
    let pl = this.payLeft;
        // v19blean: book what v18 threw away, release it later. No exp() on this
        // path: |led|/pay_tau for the release, the same tau as a linear leak
        // factor when the axis may not pay yet.
        if payOn > 0.5 {
            let leak = 1.0 - rstep * invTau;
            if leak < 0.0 { leak = 0.0; }

            lx = lx + (ryaw - ryawO) * rstep;
            if lx > ledMax { lx = ledMax; } else if lx < -ledMax { lx = -ledMax; }
            if fzx > 0.0 {
                // frozen: book only - no pay, no leak, or the freeze means nothing
            } else if lx != 0.0 && ((lx > 0.0) == (ryaw > 0.0)) && ravx >= payGate {
                // same direction as the live command and above the gate: pay
                let r = if payLin > 0.0 {
                    if pl[0] <= 0.0 { pl[0] = payWin; }
                    // p = elapsed share of the doubled window; s = 3p^2 - 2p^3
                    // is 0 at the window start, so the onset no longer jumps to
                    // full rate, and it reaches pay_max at the end of the window.
                    let p = 1.0 - pl[0] * payInv;
                    let s = p * p * (3.0 - 2.0 * p);
                    // Envelope only: the debt still has to pay for it. A rate
                    // that ignores |led| is unbounded by the debt, and one
                    // numerical crumb in the ledger (any residual booking, e.g.
                    // 1e-16 deg) would then be paid at the full envelope for a
                    // whole window - measured: +10 dps sawtooth on a steady
                    // command. Capping at |led| / remaining window keeps the
                    // total angle equal to the debt and makes the rate vanish
                    // with the debt.
                    let mag = payMax * s;
                    let sust = (if lx < 0.0 { -lx } else { lx }) / pl[0];
                    if sust < mag { mag = sust; }
                    if lx < 0.0 { -mag } else { mag }
                } else { lx * invTau };
                let rx = if r > payMax { payMax } else { if r < -payMax { -payMax } else { r } };
                ryawO = ryawO + rx;
                lx = lx - rx * rstep;
                if lx * rx < 0.0 { lx = 0.0; }
                // never pay past the debt
                if payLin > 0.0 { pl[0] = if pl[0] > rstep { pl[0] - rstep } else { 0.0 }; }
            } else {
                lx = lx * leak;
                pl[0] = 0.0;
            }

            ly = ly + (rp - rpitO) * rstep;
            if ly > ledMax { ly = ledMax; } else if ly < -ledMax { ly = -ledMax; }
            if fzy > 0.0 {
                // frozen: book only
            } else if ly != 0.0 && ((ly > 0.0) == (rp > 0.0)) && ravy >= payGate {
                let r = if payLin > 0.0 {
                    if pl[1] <= 0.0 { pl[1] = payWin; }
                    let p = 1.0 - pl[1] * payInv;
                    let s = p * p * (3.0 - 2.0 * p);
                    let mag = payMax * s;
                    let sust = (if ly < 0.0 { -ly } else { ly }) / pl[1];
                    if sust < mag { mag = sust; }
                    if ly < 0.0 { -mag } else { mag }
                } else { ly * invTau };
                let ry = if r > payMax { payMax } else { if r < -payMax { -payMax } else { r } };
                rpitO = rpitO + ry;
                ly = ly - ry * rstep;
                if ly * ry < 0.0 { ly = 0.0; }
                if payLin > 0.0 { pl[1] = if pl[1] > rstep { pl[1] - rstep } else { 0.0 }; }
            } else {
                ly = ly * leak;
                pl[1] = 0.0;
            }
        }

    // vertical One Euro, after gain + ledger, with the real dt
    let oeOn = this.oeOn; let oeK = this.oeK; let oeSt = this.oeSt;
    // v19bramp5: vertical One Euro, after the step loop (oe_step inlined; the
    // `this.nStep` read is the value written at the end of the previous sample).
    if oeOn > 0.5 {
        if oeSt[3] < 0.5 {
            oeSt[0] = rpitO; oeSt[1] = rpitO; oeSt[2] = 0.0; oeSt[3] = 1.0;
        } else {
            let d = 0.001;
            if rstep == rstep && rstep > 0.000001 && rstep < 1.0 { d = rstep; }
            let dxo = (rpitO - oeSt[0]) / d;
            let ad = 1.0 / (1.0 + oeK[1] / d);
            let dxh = oeSt[2] + ad * (dxo - oeSt[2]);
            let adx = if dxh < 0.0 { -dxh } else { dxh };
            let fc = oeK[2] + oeK[3] * adx;
            let tau = oeK[0] / fc;
            let a = 1.0 / (1.0 + tau / d);
            let y = oeSt[1] + a * (rpitO - oeSt[1]);
            oeSt[0] = rpitO; oeSt[1] = y; oeSt[2] = dxh; oeSt[3] = 1.0;
            rpitO = y;
        }
    }

    this.led = [lx, ly];
    this.payLeft = pl;
    this.oeSt = oeSt;
    if sample.components > 2 { this.lout = [rroll, rpitO, ryawO]; }
    else { this.lout = [ryawO, rpitO, rpz]; }
    return this.lout;
}


// ── 许可 ─────────────────────────────────────────────
// Copyright (c) 2026 chen331269
//
// MIT License
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
// FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
// IN THE SOFTWARE.
// ─────────────────────────────────────────────────────
