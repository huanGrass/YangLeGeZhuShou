#pragma once
#include <array>
#include <cstdint>
#include <vector>
#include <string>

#ifdef _WIN32
#define API extern "C" __declspec(dllexport)
#else
#define API extern "C" __attribute__((visibility("default")))
#endif

namespace tiles {
// Symbols only have meaning within a frame. No built-in icon catalogue.
constexpr int maxPatterns = 32;
constexpr int patternSide = 16;
using Pattern = std::array<uint8_t, patternSide * patternSide * 3>;
struct Card {
    int x, y, size, face;
    bool reserve=false,blind=false,marked=false,bolt=false;
    int timer=0,rimDx=0,rimCount=0;
    std::string stack;
    std::vector<int> parents;
};
struct Board {
    int width = 0, height = 0, trayY = 0;
    std::vector<Pattern> patterns;
    std::vector<Card> slots;
    std::vector<int> hand;
    int pitch=0;
    int left=0, playWidth=0, trayWidth=0, failedSlot=0, found=0, filled=0;
    bool limited=false;
    std::string reason;
    std::array<int,3> buttons{{-1,-1,-1}};
    // Left, top, width and height in the original capture. Zero if unconfirmed.
    std::array<std::array<int,4>,3> buttonRects{};
    std::vector<Card> hidden;
    // Image-only evidence. Never eligible for scoring or clicks.
    std::vector<Card> unlinked;
    std::vector<Card> cards;
    std::string error;
    // Only a diagnostic for failed scans. Never an input to matching or scoring.
    std::string theme;
    // The number grid has no tray, hand or pattern bank. Zeroes are gaps.
    std::string ten;
    std::array<int,4> tenBounds{}; // left, top, width, height (without frame)
};
Board read(const uint8_t* rgba, int w, int h, const uint8_t* templates=nullptr,int bytes=0);
std::string serialize(const Board&,bool offBoard=false);
bool hasGameEvidence(const uint8_t* rgba,const Board&);
bool hasMiniGameLayout(const uint8_t* rgba,int w,int h);
}

// The caller frees both the input allocation and the returned UTF-8 string.
API uint8_t* tile_alloc(int32_t size);
API void tile_free(void* p);
API char* tile_scan_known(const uint8_t* rgba, int32_t w, int32_t h,
                          const uint8_t* bank, int32_t bytes);
API char* tile_scan(const uint8_t* rgba, int32_t w, int32_t h);

// 160 row-major cells (0 = empty). Returns the number of inclusive
// top-left / bottom-right index pairs written to a 160 byte output buffer.
API int32_t tile_ten_solve(const uint8_t* digits, uint8_t* pairs, int32_t capacity);


// Map current frame IDs to previous IDs. Unmatched symbols receive fresh IDs.
API int32_t tile_map_faces(const uint8_t* prior, int32_t priorBytes,
                           const uint8_t* current, int32_t currentBytes,
                           uint8_t* mapping, int32_t capacity);
