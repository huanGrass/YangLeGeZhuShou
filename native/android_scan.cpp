#include "tiles.h"
#include <jni.h>
#include <cstring>

// Read a projection plane only for the lifetime of the acquired Image.
// Ignore unrelated screens. Return diagnostics for recognizable game frames.
extern "C" JNIEXPORT jstring JNICALL
Java_dev_huangrass_tile_1snapshot_LiveService_scan(
    JNIEnv* env, jobject, jobject plane, jint w, jint h, jint stride, jbyteArray bank) {
    auto pixels = static_cast<const uint8_t*>(env->GetDirectBufferAddress(plane));
    const auto bytes = env->GetArrayLength(bank);
    if (!pixels || w < 1 || w > 1280 || h < 1 || h > 4096 ||
        stride < w * 4 || env->GetDirectBufferCapacity(plane) < int64_t(h - 1) * stride + w * 4 ||
        bytes > 32 * 768) return nullptr;
    try {
        std::vector<uint8_t> packed;
        if (stride != w * 4) {
            packed.resize(w * h * 4);
            for (int y = 0; y < h; ++y)
                std::memcpy(packed.data() + y * w * 4, pixels + y * stride, w * 4);
            pixels = packed.data();
        }
        std::vector<uint8_t> refs(bytes);
        if (bytes) env->GetByteArrayRegion(bank, 0, bytes, reinterpret_cast<jbyte*>(refs.data()));
        if (env->ExceptionCheck()) return nullptr;
        const auto b = tiles::read(pixels, w, h, refs.data(), bytes);
        // No board or pixel data leaves the filter for a blank projection.
        if (b.error=="blank")return env->NewStringUTF("blank");
        if (!b.error.empty() && !tiles::hasGameEvidence(pixels,b))return env->NewStringUTF("");
        return env->NewStringUTF(tiles::serialize(b).c_str());
    } catch (...) { return nullptr; }
}
