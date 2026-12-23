/* tools/rawdiff.c: streaming frame-by-frame comparison of two raw RGB24
 * streams. One frame is held in memory at a time; the files are never
 * loaded whole.
 *
 *   rawdiff [-A|-B|-D] <width> <height> <fileA> <fileB>
 *
 * Class A (default, -A): every byte of every frame equal.
 * Class B (-B): judged on the worst frame -- mean absolute difference
 *   (of 255) <= 0.25 and at most 0.1% of bytes off by more than 3.
 * Class D (-D): judged on the worst frame -- at least 95% of bytes
 *   within 3 of the reference and mean absolute difference <= 1.0.
 * Exit 0 = pass, 1 = mismatch / threshold failure / frame-count or
 *   short-frame mismatch, 2 = usage or I/O error.
 * Prints one summary line per run, plus the worst frame(s).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int read_exact(FILE *f, uint8_t *buf, size_t n) {
    size_t got = 0;
    while (got < n) {
        size_t r = fread(buf + got, 1, n - got, f);
        if (r == 0) return (got == 0) ? 0 : -1; /* 0: clean EOF, -1: short */
        got += r;
    }
    return 1;
}

int main(int argc, char **argv) {
    int cls = 'A';
    int i = 1;
    if (i < argc && (strcmp(argv[i], "-A") == 0 || strcmp(argv[i], "-B") == 0 ||
                     strcmp(argv[i], "-D") == 0)) {
        cls = argv[i][1];
        i++;
    }
    if (argc - i != 4) {
        fprintf(stderr, "usage: %s [-A|-B|-D] <width> <height> <fileA> <fileB>\n", argv[0]);
        return 2;
    }
    char *end = NULL;
    long w = strtol(argv[i], &end, 10);
    if (*end != '\0' || w <= 0) { fprintf(stderr, "rawdiff: bad width\n"); return 2; }
    long h = strtol(argv[i + 1], &end, 10);
    if (*end != '\0' || h <= 0) { fprintf(stderr, "rawdiff: bad height\n"); return 2; }
    i += 2;
    const char *pa = argv[i], *pb = argv[i + 1];
    FILE *fa = fopen(pa, "rb"), *fb = fopen(pb, "rb");
    if (!fa || !fb) {
        fprintf(stderr, "rawdiff: cannot open %s%s%s\n", pa, fa && fb ? " and " : "", pb);
        if (fa) fclose(fa);
        if (fb) fclose(fb);
        return 2;
    }
    size_t nbytes = (size_t)w * (size_t)h * 3;
    uint8_t *a = malloc(nbytes), *b = malloc(nbytes);
    if (!a || !b) { fprintf(stderr, "rawdiff: out of memory\n"); return 2; }

    long frames = 0;
    long worst_frame = -1;          /* worst by mean (B) or diff bytes (A) */
    double worst_mean = 0.0;
    long worst_diffbytes = 0;
    long worst_gt3 = 0;
    long worst_bad_frame = -1;      /* worst by >3 fraction (B only) */
    double worst_gt3_frac = 0.0;
    long worst_within_frame = -1;   /* worst by within-3 fraction (D only) */
    double worst_within_frac = 1.0;
    int fail = 0, short_frame = 0, count_mismatch = 0;

    for (;;) {
        int ra = read_exact(fa, a, nbytes);
        int rb = read_exact(fb, b, nbytes);
        if (ra == 0 && rb == 0) break;
        if (ra == -1 || rb == -1) { short_frame = 1; break; }
        if (ra != rb) { count_mismatch = 1; break; }
        long long sum = 0, diffbytes = 0, gt3 = 0;
        for (size_t k = 0; k < nbytes; k++) {
            int d = (int)a[k] - (int)b[k];
            if (d < 0) d = -d;
            sum += d;
            if (d != 0) diffbytes++;
            if (d > 3) gt3++;
        }
        double mean = (double)sum / (double)nbytes;
        double frac = (double)gt3 / (double)nbytes;
        if (cls == 'A') {
            if (diffbytes > worst_diffbytes) { worst_diffbytes = diffbytes; worst_frame = frames; worst_mean = mean; }
            if (diffbytes != 0) fail = 1;
        } else if (cls == 'D') {
            double within_frac = (double)(nbytes - gt3) / (double)nbytes;
            if (mean > worst_mean) { worst_mean = mean; worst_frame = frames; worst_diffbytes = diffbytes; }
            if (within_frac < worst_within_frac) { worst_within_frac = within_frac; worst_within_frame = frames; }
            if (mean > 1.0 || within_frac < 0.95) fail = 1;
        } else {
            if (mean > worst_mean) { worst_mean = mean; worst_frame = frames; worst_diffbytes = diffbytes; }
            if (frac > worst_gt3_frac) { worst_gt3_frac = frac; worst_bad_frame = frames; worst_gt3 = gt3; }
            if (mean > 0.25 || frac > 0.001) fail = 1;
        }
        frames++;
    }
    fclose(fa); fclose(fb); free(a); free(b);
    if (short_frame) {
        fprintf(stderr, "FAIL: rawdiff %s vs %s: short frame after %ld frames\n", pa, pb, frames);
        return 1;
    }
    if (count_mismatch) {
        fprintf(stderr, "FAIL: rawdiff %s vs %s: frame count mismatch after %ld frames\n", pa, pb, frames);
        return 1;
    }
    if (cls == 'A') {
        if (fail) {
            printf("FAIL: class A %s vs %s: %ld frames, worst frame %ld diffbytes=%ld mean=%.4f\n",
                   pa, pb, frames, worst_frame, worst_diffbytes, worst_mean);
            return 1;
        }
        printf("PASS: class A %s vs %s: %ld frames identical\n", pa, pb, frames);
        return 0;
    }
    if (cls == 'D') {
        if (fail) {
            printf("FAIL: class D %s vs %s: %ld frames, worst mean frame %ld mean=%.4f diffbytes=%ld; worst within-3 frame %ld within3=%.6f (limits mean<=1.0 within3>=0.95)\n",
                   pa, pb, frames, worst_frame, worst_mean, worst_diffbytes, worst_within_frame, worst_within_frac);
            return 1;
        }
        printf("PASS: class D %s vs %s: %ld frames, worst mean=%.4f (frame %ld), worst within-3 frac=%.6f (frame %ld)\n",
               pa, pb, frames, worst_mean, worst_frame, worst_within_frac, worst_within_frame);
        return 0;
    }
    if (fail) {
        printf("FAIL: class B %s vs %s: %ld frames, worst mean frame %ld mean=%.4f diffbytes=%ld; worst >3 frame %ld gt3=%ld frac=%.6f (limits mean<=0.25 frac<=0.001)\n",
               pa, pb, frames, worst_frame, worst_mean, worst_diffbytes, worst_bad_frame, worst_gt3, worst_gt3_frac);
        return 1;
    }
    printf("PASS: class B %s vs %s: %ld frames, worst mean=%.4f (frame %ld), worst >3 frac=%.6f (frame %ld)\n",
           pa, pb, frames, worst_mean, worst_frame, worst_gt3_frac, worst_bad_frame);
    return 0;
}
