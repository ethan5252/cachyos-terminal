#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <sys/stat.h>

/* Copy a sparse file preserving holes (SEEK_DATA/SEEK_HOLE). ubuntu/android toybox dd sometimes lacks conv=sparse. */
int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: %s src dst\n", argv[0]); return 2; }
    int in = open(argv[1], O_RDONLY);
    if (in < 0) { perror("open src"); return 1; }
    struct stat st;
    if (fstat(in, &st)) { perror("fstat"); return 1; }
    int out = open(argv[2], O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (out < 0) { perror("open dst"); return 1; }
    off_t pos = 0, size = st.st_size;
    unsigned char buf[1 << 20];
    while (pos < size) {
        off_t data = lseek(in, pos, SEEK_DATA);
        if (data < 0) {
            if (errno == ENXIO) break; /* rest is hole */
            perror("seek_data"); return 1;
        }
        off_t hole = lseek(in, data, SEEK_HOLE);
        if (hole < 0) { perror("seek_hole"); return 1; }
        if (hole > size) hole = size;
        if (lseek(out, data, SEEK_SET) != data) { perror("seek out"); return 1; }
        off_t cur = data;
        while (cur < hole) {
            ssize_t want = hole - cur > (off_t)sizeof(buf) ? (ssize_t)sizeof(buf) : (ssize_t)(hole - cur);
            ssize_t n = pread(in, buf, want, cur);
            if (n <= 0) { if (n < 0) perror("read"); break; }
            ssize_t off = 0;
            while (off < n) {
                ssize_t w = write(out, buf + off, n - off);
                if (w <= 0) { perror("write"); return 1; }
                off += w;
            }
            cur += n;
        }
        pos = hole;
    }
    if (ftruncate(out, size)) { perror("ftruncate"); return 1; }
    fsync(out);
    close(out); close(in);
    return 0;
}
