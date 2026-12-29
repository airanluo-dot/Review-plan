#include <zlib.h>

static inline int reviewplan_inflate(const unsigned char *input, unsigned int inputSize,
                                     unsigned char *output, unsigned int outputSize) {
    z_stream stream = {0};
    stream.next_in = (Bytef *)input;
    stream.avail_in = inputSize;
    stream.next_out = output;
    stream.avail_out = outputSize;
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return 0;
    int status = inflate(&stream, Z_FINISH);
    int ok = status == Z_STREAM_END && stream.total_out == outputSize && stream.total_in == inputSize;
    inflateEnd(&stream);
    return ok;
}
