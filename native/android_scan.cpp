#include "tiles.h"
#include "scan_pixels.hpp"
#include <jni.h>

// Read a projection plane only for the lifetime of the acquired Image.
// Let the service distinguish projection problems from game recognition errors.
extern "C" JNIEXPORT jstring JNICALL
Java_dev_huangrass_tile_1snapshot_LiveService_scan(
    JNIEnv* env, jobject, jobject plane, jint sourceWidth, jint sourceHeight, jint stride,
    jint w, jint h, jbyteArray bank) {
    const auto source = static_cast<const uint8_t*>(env->GetDirectBufferAddress(plane));
    const auto bytes = env->GetArrayLength(bank);
    if (bytes > 32 * 768) return nullptr;
    try {
        std::vector<uint8_t> packed;
        const auto pixels = tiles::scanPixels(source, env->GetDirectBufferCapacity(plane),
            sourceWidth, sourceHeight, stride, w, h, packed);
        if (!pixels) return nullptr;
        // A privacy blur can leave a plausible tray or even a few false
        // faces. Only use this projection for a sharing diagnostic.
        if (tiles::blurredProjection(pixels,w,h))return env->NewStringUTF("blurred");
        std::vector<uint8_t> refs(bytes);
        if (bytes) env->GetByteArrayRegion(bank, 0, bytes, reinterpret_cast<jbyte*>(refs.data()));
        if (env->ExceptionCheck()) return nullptr;
        const auto b = tiles::read(pixels, w, h, refs.data(), bytes);
        if (b.error=="blank")return env->NewStringUTF("blank");
        const bool offBoard=!b.error.empty() && !tiles::hasGameEvidence(pixels,b);
        if (offBoard && b.theme.empty())return env->NewStringUTF("");
        return env->NewStringUTF(tiles::serialize(b,offBoard).c_str());
    } catch (...) { return nullptr; }
}
