/* Decode one checksum-pinned MetalVulkan 12.0 distribution. No network, shell,
 * archive path handling or extraction. The parent verifies both SHA-256s. */
#include <fcntl.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zstd.h>

enum { compressed_size = 18363217, tar_size = 80742400 };

int main(int argc, char **argv)
{
    if (argc != 3) return 2;
    int input = open(argv[1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
    struct stat st;
    if (input < 0 || fstat(input, &st) || !S_ISREG(st.st_mode) ||
        st.st_size != compressed_size) return 3;
    void *src = mmap(NULL, compressed_size, PROT_READ, MAP_PRIVATE, input, 0);
    close(input);
    if (src == MAP_FAILED) return 4;
    unsigned char *buffer = malloc(tar_size);
    if (!buffer || ZSTD_decompress(buffer, tar_size, src, compressed_size) != tar_size)
        return 5;
    munmap(src, compressed_size);
    int output = open(argv[2], O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (output < 0) return 6;
    for (size_t offset = 0; offset < tar_size; ) {
        ssize_t n = write(output, buffer + offset, tar_size - offset);
        if (n <= 0) return 7;
        offset += (size_t)n;
    }
    free(buffer);
    return close(output) ? 8 : 0;
}
