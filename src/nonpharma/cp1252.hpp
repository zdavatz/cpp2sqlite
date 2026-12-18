//
//  cp1252.hpp
//  nonpharma
//
//  ©ywesee GmbH -- all rights reserved
//  License GPLv3.0 -- see License File
//
//  ZurRose's transfer.dat is Windows-1252 (a superset of ISO-8859-1), the
//  database is UTF-8. Until 18.12.2026 transfer.cpp copied the name bytes
//  as they were, so 26'369 German names in nonpharma.db were not UTF-8
//  ("PURELL H\xE4ndedesinfektion", GTIN 1007385200776): a SQLite client shows
//  a replacement character and a search for "Händedesinfektion" finds
//  nothing. Reported by Hexabit. Header-only and without Boost, so it can be
//  tested on its own.

#ifndef cp1252_hpp
#define cp1252_hpp

#include <string>

namespace CP1252
{

// Windows-1252 0x80..0x9F; 0 where the code page leaves the byte undefined.
static const char32_t HIGH[32] = {
    0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
    0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178};

inline void appendUtf8(std::string &out, char32_t cp)
{
    if (cp < 0x80) {
        out += static_cast<char>(cp);
    } else if (cp < 0x800) {
        out += static_cast<char>(0xC0 | (cp >> 6));
        out += static_cast<char>(0x80 | (cp & 0x3F));
    } else {
        out += static_cast<char>(0xE0 | (cp >> 12));
        out += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
        out += static_cast<char>(0x80 | (cp & 0x3F));
    }
}

// Convert a Windows-1252 string to UTF-8. Bytes the code page leaves
// undefined (0x81 0x8D 0x8F 0x90 0x9D) become U+FFFD.
inline std::string toUtf8(const std::string &in)
{
    std::string out;
    out.reserve(in.size() + in.size() / 8);
    for (unsigned char c : in) {
        if (c < 0x80)
            out += static_cast<char>(c);
        else if (c < 0xA0)
            appendUtf8(out, HIGH[c - 0x80] ? HIGH[c - 0x80] : 0xFFFD);
        else
            appendUtf8(out, c); // 0xA0..0xFF map to U+00A0..U+00FF
    }
    return out;
}

}

#endif /* cp1252_hpp */
