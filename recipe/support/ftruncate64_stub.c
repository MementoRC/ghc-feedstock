/* base is compiled with _FILE_OFFSET_BITS=64, so mingw's unistd.h redirects ftruncate to
 * ftruncate64, which zig's mingw CRT does not define (RTS linker: "unknown symbol ftruncate64").
 * _chsize_s returns an errno_t (0 on success). */
#include <io.h>
int ftruncate64(int fd, long long length) { return _chsize_s(fd, length) == 0 ? 0 : -1; }
