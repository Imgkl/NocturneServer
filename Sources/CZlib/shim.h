#pragma once
#include <zlib.h>

// The header only has `deflateInit2` as a macro, which Swift can't see. 31 asks for gzip.
static inline int gzip_start(z_streamp stream, int level) {
    return deflateInit2(stream, level, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY);
}
