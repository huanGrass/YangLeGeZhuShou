#include "tiles.h"
#include "mapped/engine.hpp"
#include "mapped/visible_beam.hpp"
#include "mapped/surface.hpp"
#include "quickjs/quickjs.h"
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <new>

// The owner serializes all calls. A Dart worker can move between OS threads.
using Host = char* (*)(const char*, const char*);
using Clock = std::chrono::steady_clock;
namespace {
struct Advisor {
    JSRuntime* rt=nullptr;
    JSContext* ctx=nullptr;
    Host host=nullptr;
    Clock::time_point deadline;
    std::unique_ptr<tiles::mapped::Engine> planner;
    std::unique_ptr<tiles::mapped::VisibleBeam> visible;
    bool ready=false;
    ~Advisor(){
        if(rt)JS_UpdateStackTop(rt);
        if(ctx)JS_FreeContext(ctx);
        if(rt)JS_FreeRuntime(rt);
    }
};
char* copy(const char* s){
    if(!s)return nullptr;
    size_t n=std::strlen(s)+1;
    auto result=static_cast<char*>(std::malloc(n));
    if(result)std::memcpy(result,s,n);
    return result;
}
static JSValue hostCall(JSContext* ctx,JSValueConst,int n,JSValueConst* args){
    if(n!=2)return JS_ThrowTypeError(ctx,"invalid host call");
    auto* a=static_cast<Advisor*>(JS_GetContextOpaque(ctx));
    const char* op=JS_ToCString(ctx,args[0]);
    const char* value=JS_ToCString(ctx,args[1]);
    char* data=op && value && a->host ? a->host(op,value) : nullptr;
    JS_FreeCString(ctx,op);
    JS_FreeCString(ctx,value);
    if(!data)return JS_ThrowInternalError(ctx,"local data unavailable");
    JSValue result=JS_ParseJSON(ctx,data,std::strlen(data),"host");
    std::free(data);
    return result;
}
// Optional outputs are root scores and the visible start of the selected
// route, both indexed by template slot.
// Scratch space stays local to this advisor.
static JSValue templatePick(JSContext* ctx,JSValueConst,int n,JSValueConst* args){
    using namespace tiles::mapped;
    if(n<2 || n>4 || !JS_IsArrayBuffer(args[0]) || !JS_IsArrayBuffer(args[1]))
        return JS_NewInt32(ctx,-1);
    auto* a=static_cast<Advisor*>(JS_GetContextOpaque(ctx));
    size_t bytes=0,length=0;
    const auto* layout=JS_GetArrayBuffer(ctx,&bytes,args[0]);
    if(!layout)return JS_HasException(ctx)?JS_EXCEPTION:JS_NewInt32(ctx,-1);
    const auto* view=JS_GetArrayBuffer(ctx,&length,args[1]);
    if(!view)return JS_HasException(ctx)?JS_EXCEPTION:JS_NewInt32(ctx,-1);
    std::array<int32_t,Engine::header+R> state;
    if(!bytes || bytes%sizeof(int32_t) || bytes>Engine::maxWords*sizeof(int32_t) ||
       length!=sizeof(state))return JS_NewInt32(ctx,-1);
    ReviewScores report;
    uint8_t* output=nullptr;
    if(n>=3 && JS_IsArrayBuffer(args[2])){
        size_t size=0;
        output=JS_GetArrayBuffer(ctx,&size,args[2]);
        if(JS_HasException(ctx))return JS_EXCEPTION;
        if(size!=sizeof(report.values))output=nullptr;
    }
    uint8_t* prefix=nullptr;
    if(n==4 && output && JS_IsArrayBuffer(args[3])){
        size_t size=0;
        prefix=JS_GetArrayBuffer(ctx,&size,args[3]);
        if(JS_HasException(ctx))return JS_EXCEPTION;
        if(size!=sizeof(report.prefix))prefix=nullptr;
    }
    try {
        if(!a->planner)a->planner=std::make_unique<Engine>();
        // ArrayBuffer storage is byte-addressed. Reuse an aligned copy
        // only after comparing all the bytes of this particular layout.
        const auto& known=a->planner->signature;
        std::vector<int32_t> map;
        if(bytes!=known.size()*sizeof(int32_t) || std::memcmp(known.data(),layout,bytes)){
            map.resize(bytes/sizeof(int32_t));
            std::memcpy(map.data(),layout,bytes);
        }
        std::memcpy(state.data(),view,length);
        const auto& slots=map.empty()?known:map;
        const int pick=a->planner->recommend(slots.data(),slots.size(),state.data(),state.size(),
                                             output?&report:nullptr);
        if(output)std::memcpy(output,report.values.data(),sizeof(report.values));
        if(prefix)std::memcpy(prefix,report.prefix.data(),sizeof(report.prefix));
        return JS_NewInt32(ctx,pick);
    } catch(const std::bad_alloc&){
        return JS_NewInt32(ctx,-1);
    }
}
static JSValue surfaceScores(JSContext* ctx,JSValueConst,int n,JSValueConst* args){
    if(n!=1 || !JS_IsArrayBuffer(args[0]))return JS_NewInt32(ctx,0);
    size_t bytes=0;
    auto* data=JS_GetArrayBuffer(ctx,&bytes,args[0]);
    if(!data && JS_HasException(ctx))return JS_EXCEPTION;
    return JS_NewInt32(ctx,tiles::mapped::Surface::run(data,bytes));
}
static JSValue visibleBeam(JSContext* ctx,JSValueConst,int n,JSValueConst* args){
    using tiles::mapped::VisibleBeam;
    if(n!=1 || !JS_IsArrayBuffer(args[0]))return JS_NewInt32(ctx,VisibleBeam::unsupported);
    size_t bytes=0;
    auto* data=JS_GetArrayBuffer(ctx,&bytes,args[0]);
    if(!data)return JS_HasException(ctx)?JS_EXCEPTION:JS_NewInt32(ctx,VisibleBeam::unsupported);
    auto* a=static_cast<Advisor*>(JS_GetContextOpaque(ctx));
    if(!a->visible)a->visible.reset(new(std::nothrow) VisibleBeam);
    return JS_NewInt32(ctx,a->visible?a->visible->run(data,bytes):VisibleBeam::unsupported);
}
static JSModuleDef* load(JSContext* ctx,const char* name,void* opaque){
    auto* a=static_cast<Advisor*>(opaque);
    char* code=a->host("source",name);
    if(!code){
        JS_ThrowReferenceError(ctx,"missing policy module %s",name);
        return nullptr;
    }
    JSValue module=JS_Eval(ctx,code,std::strlen(code),name,
        JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
    std::free(code);
    if(JS_IsException(module))return nullptr;
    auto* ptr=static_cast<JSModuleDef*>(JS_VALUE_GET_PTR(module));
    JS_FreeValue(ctx,module);
    return ptr;
}
int stop(JSContext*,void* opaque){
    return Clock::now()>static_cast<Advisor*>(opaque)->deadline;
}
char* failure(JSContext* ctx){
    JSValue ex=JS_GetException(ctx);
    const char* message=JS_ToCString(ctx,ex);
    std::string result="!";
    if(message)result+=message;
    JS_FreeCString(ctx,message);
    JS_FreeValue(ctx,ex);
    return copy(result.c_str());
}
char* advise(Advisor* a,const char* input){
    if(!a->rt){
        a->rt=JS_NewRuntime();
        if(!a->rt)return nullptr;
        JS_SetMemoryLimit(a->rt,192u*1024*1024);
        JS_SetMaxStackSize(a->rt,640u*1024);
        JS_SetInterruptHandler(a->rt,stop,a);
        JS_SetModuleLoaderFunc(a->rt,nullptr,load,a);
        a->ctx=JS_NewContext(a->rt);
        if(!a->ctx)return nullptr;
        JS_SetContextOpaque(a->ctx,a);
    }
    JS_UpdateStackTop(a->rt);
    auto* ctx=a->ctx;
    if(!ctx)return nullptr;
    JSValue global=JS_GetGlobalObject(ctx);
    if(!a->ready){
        JS_SetPropertyStr(ctx,global,"host",JS_NewCFunction(ctx,hostCall,"host",2));
        JS_SetPropertyStr(ctx,global,"templatePick",JS_NewCFunction(ctx,templatePick,"templatePick",4));
        JS_SetPropertyStr(ctx,global,"visibleBeam",JS_NewCFunction(ctx,visibleBeam,"visibleBeam",1));
        JS_SetPropertyStr(ctx,global,"surfaceScores",JS_NewCFunction(ctx,surfaceScores,"surfaceScores",1));
        constexpr char source[]="import './entry.mjs';";
        JSValue boot=JS_Eval(ctx,source,sizeof(source)-1,"boot.mjs",JS_EVAL_TYPE_MODULE);
        if(JS_IsException(boot)){JS_FreeValue(ctx,global);return failure(ctx);}
        if(JS_PromiseState(ctx,boot)==JS_PROMISE_REJECTED){
            JS_Throw(ctx,JS_PromiseResult(ctx,boot));
            JS_FreeValue(ctx,boot);JS_FreeValue(ctx,global);
            return failure(ctx);
        }
        JS_FreeValue(ctx,boot);
        a->ready=true;
    }
    JSValue fn=JS_GetPropertyStr(ctx,global,"advise");
    JSValue msg=JS_NewString(ctx,input);
    JSValue value=JS_Call(ctx,fn,global,1,&msg);
    JS_FreeValue(ctx,msg);JS_FreeValue(ctx,fn);JS_FreeValue(ctx,global);
    if(JS_IsException(value))return failure(ctx);
    const char* s=JS_ToCString(ctx,value);
    char* out=copy(s);
    JS_FreeCString(ctx,s);JS_FreeValue(ctx,value);
    return out;
}
}
API void* tile_new(){return new(std::nothrow) Advisor();}
API void tile_close(void* p){delete static_cast<Advisor*>(p);}
API char* tile_advise(void* p,const char* data,Host host){
    if(!p||!data||!host)return nullptr;
    auto* a=static_cast<Advisor*>(p);
    a->host=host;
    a->deadline=Clock::now()+std::chrono::seconds(20);
    char* result=nullptr;
    try{result=advise(a,data);}catch(...){}
    a->host=nullptr;
    return result;
}
