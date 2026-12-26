// Windows x64 benchmark adapter. Use the Node-API ABI exported by node.exe
// so this can be built alongside tiles.dll without the Node SDK or node-gyp.
#define NOMINMAX
#include <windows.h>
#undef near
#undef far
#include "../../native/mapped/engine.hpp"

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
const auto function = symbol<int (*)(Env, const char*, size_t, Callback, void*, Value*)>(
    "napi_create_function");

Value decide(Env env, Info info) {
    // Workers execute on separate threads. Each keeps its own parsed layout
    // and scratch space exactly as a QuickJS advisor does.
    thread_local tiles::mapped::Engine engine;
    size_t count = 2;
    Value inputs[2]{}, result = nullptr;
    if (args(env, info, &count, inputs, nullptr, nullptr) || count != 2) return nullptr;
    void* data[2]{};
    size_t words[2]{};
    for (size_t i = 0; i < count; i++) {
        if (buffer(env, inputs[i], data + i, words + i) || !data[i] ||
            words[i] % sizeof(int32_t) || uintptr_t(data[i]) % alignof(int32_t))
            return nullptr;
        words[i] /= sizeof(int32_t);
    }
    const auto pick = engine.recommend(static_cast<const int32_t*>(data[0]), words[0],
                                       static_cast<const int32_t*>(data[1]), words[1]);
    return integer(env, pick, &result) ? nullptr : result;
}
} // namespace

extern "C" __declspec(dllexport) Value napi_register_module_v1(Env env, Value) {
    Value result = nullptr;
    if (!args || !buffer || !integer || !function ||
        function(env, "templatePick", 12, decide, nullptr, &result))
        return nullptr;
    return result;
}
