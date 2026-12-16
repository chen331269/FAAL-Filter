/* faal_example.c — minimal C99 usage of faal.h (side-chain FAAL).
 * Build (MSVC):  cl /O2 examples\faal_example.c
 * Build (gcc):   cc -O2 -I. examples/faal_example.c -lm
 */
#include <stdio.h>
#include "faal.h"

int main(void) {
    Faal f;
    FaalParams p;
    faal_defaults(&p);          /* = BASE layer (same as the Rhai script defaults) */
    /* ADS layer = only this: */  /* p.sign_thr = 0.0;            */
    /* FIRE layer = plus this: */  /* p.rev_on  = 0.0;              */
    faal_init(&f, &p);

    /* Feed real gyro samples: v = { yaw, pitch, unused } in deg/s, dt in seconds.
     * faal_process() = ONE real sample; it updates v in place. */
    for (int i = 0; i < 2000; i++) {
        double v[3] = { 40.0, -5.0, 0.0 };   /* whatever the sensor reported */
        faal_process(&f, v, 2, 0.001);        /* 1 kHz */
        if (i % 500 == 0) printf("i=%d out=%.4f %.4f\n", i, v[0], v[1]);
    }
    return 0;
}
