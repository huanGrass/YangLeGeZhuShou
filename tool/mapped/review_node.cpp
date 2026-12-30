// Windows x64 benchmark adapter. Use the Node-API ABI exported by node.exe
// so this can be built alongside tiles.dll without the Node SDK or node-gyp.
#define NOMINMAX
#include <windows.h>
#undef near
#undef far
#include "../../native/mapped/engine.hpp"
#include "../../native/mapped/visible_beam.hpp"
#include "../../native/mapped/surface.hpp"

namespace {
using Env = void*;
using Value = void*;
using Info = void*;
using Callback = Value (*)(Env, Info);

template <class Fn> Fn symbol(const char* name) {
    return reinterpret_cast<Fn>(GetProcAddress(GetModuleHandleW(nullptr), name));
}

const auto args = symbol<int (*)(Env, Info, size_t*, Value*, Value*, void**)>("napi_get_cb_info");
const auto buffer = symbol<int (*)(Env, Value, void**, size_t*)>("napi_get_arraybuffer_info");
const auto integer = symbol<int (*)(Env, int32_t, Value*)>("napi_create_int32");
const auto property = symbol<int (*)(Env, Value, const char*, Value)>("napi_set_named_property");
const auto function = symbol<int (*)(Env, const char*, size_t, Callback, void*, Value*)>(
    "napi_create_function");

Value decide(Env env, Info info) {
    // Workers execute on separate threads. Each keeps its own parsed layout
    // and scratch space exactly as a QuickJS advisor does.
    thread_local tiles::mapped::Engine engine;
    size_t count = 4;
    Value inputs[4]{}, result = nullptr;
    if (args(env, info, &count, inputs, nullptr, nullptr) || count < 2 || count > 4) return nullptr;
    void* data[2]{};
    size_t words[2]{};
    for (size_t i = 0; i < std::size(data); i++) {
        if (buffer(env, inputs[i], data + i, words + i) || !data[i] ||
            words[i] % sizeof(int32_t) || uintptr_t(data[i]) % alignof(int32_t))
            return nullptr;
        words[i] /= sizeof(int32_t);
    }
    tiles::mapped::ReviewScores report;
    size_t size = 0;
    void* output = nullptr;
    if (count >= 3 && (buffer(env, inputs[2], &output, &size) || size != sizeof(report.values)))
        output = nullptr;
    void* prefix = nullptr;
    if (count == 4 && output && (buffer(env, inputs[3], &prefix, &size) || size != sizeof(report.prefix)))
        prefix = nullptr;
    const auto pick = engine.recommend(static_cast<const int32_t*>(data[0]), words[0],
                                       static_cast<const int32_t*>(data[1]), words[1], output ? &report : nullptr);
    if (output) std::memcpy(output, report.values.data(), sizeof(report.values));
    if (prefix) std::memcpy(prefix, report.prefix.data(), sizeof(report.prefix));
    return integer(env, pick, &result) ? nullptr : result;
}
Value surface(Env env, Info info) {
    size_t count = 1, bytes = 0;
    Value input = nullptr, result = nullptr;
    void* data = nullptr;
    if (args(env, info, &count, &input, nullptr, nullptr) || count != 1 ||
        buffer(env, input, &data, &bytes)) return nullptr;
    return integer(env, tiles::mapped::Surface::run(data, bytes), &result) ? nullptr : result;
}
Value visible(Env env, Info info) {
    thread_local tiles::mapped::VisibleBeam search;
    size_t count = 1, bytes = 0;
    Value input = nullptr, result = nullptr;
    void* data = nullptr;
    if (args(env, info, &count, &input, nullptr, nullptr) || count != 1 ||
        buffer(env, input, &data, &bytes)) return nullptr;
    return integer(env, search.run(data, bytes), &result) ? nullptr : result;
}
} // namespace

extern "C" __declspec(dllexport) Value napi_register_module_v1(Env env, Value) {
    Value result = nullptr, beam = nullptr, model = nullptr;
    if (!args || !buffer || !integer || !function || !property ||
        function(env, "templatePick", 12, decide, nullptr, &result) ||
        function(env, "visibleBeam", 11, visible, nullptr, &beam) ||
        property(env, result, "visibleBeam", beam) ||
        function(env, "surfaceScores", 13, surface, nullptr, &model) ||
        property(env, result, "surfaceScores", model))
        return nullptr;
    return result;
}
