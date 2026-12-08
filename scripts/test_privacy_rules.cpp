// Compile with: g++ -std=c++17 -Wall -Wextra -Werror -Icrates scripts/test_privacy_rules.cpp -o
// /tmp/oriel-privacy-rules-test This exercises the production domain classifier; the Qt
// resource-type gate needs native WebEngine validation and is not exercised by this Qt-free test.
#include "oriel-desktop/include/privacy_rules.h"
#include <iostream>
#include <string_view>

int main() {
    struct Case {
        std::string_view name;
        std::string_view host;
        std::string_view first;
        bool ads;
        bool trackers;
        bool navigation_or_download;
        bool blocked;
    };
    const Case cases[]{
        {"ad host", "doubleclick.net", "course.example", true, true, false, true},
        {"ad subdomain", "pagead.doubleclick.net", "course.example", true, false, false, true},
        {"tracker host", "google-analytics.com", "course.example", false, true, false, true},
        {"tracker subdomain", "stats.google-analytics.com", "course.example", false, true, false,
         true},
        {"ad switch disabled", "doubleclick.net", "course.example", false, true, false, false},
        {"tracker switch disabled", "google-analytics.com", "course.example", true, false, false,
         false},
        {"all switches disabled", "doubleclick.net", "course.example", false, false, false, false},
        {"unknown third party", "assets.example", "course.example", true, true, false, false},
        {"exact first party", "doubleclick.net", "doubleclick.net", true, true, false, false},
        {"first-party child", "cdn.doubleclick.net", "doubleclick.net", true, true, false, false},
        {"first-party parent", "doubleclick.net", "www.doubleclick.net", true, true, false, false},
        {"first-party sibling", "cdn.doubleclick.net", "www.doubleclick.net", true, true, false,
         false},
        {"tracker first party", "stats.google-analytics.com", "google-analytics.com", true, true,
         false, false},
        {"host suffix is not a domain", "notdoubleclick.net", "course.example", true, true, false,
         false},
        {"listed prefix is not a domain", "doubleclick.net.example", "course.example", true, true,
         false, false},
        {"misleading first-party suffix", "doubleclick.net", "notdoubleclick.net", true, true,
         false, true},
        {"misleading first-party prefix", "doubleclick.net", "doubleclick.net.example", true, true,
         false, true},
        {"canonical DNS trailing dot", "doubleclick.net.", "course.example.", true, true, false,
         true},
        {"first-party trailing dot", "cdn.doubleclick.net.", "doubleclick.net.", true, true, false,
         false},
        {"missing request host", "", "course.example", true, true, false, false},
        {"missing first-party host", "doubleclick.net", "", true, true, false, false},
        {"ad navigation or download", "doubleclick.net", "course.example", true, true, true, false},
        {"tracker navigation or download", "google-analytics.com", "course.example", true, true,
         true, false},
    };
    for (const auto &test : cases) {
        const bool actual = oriel::privacy::block(test.host, test.first, test.ads, test.trackers,
                                                  test.navigation_or_download);
        if (actual != test.blocked) {
            std::cerr << "FAIL: " << test.name << '\n';
            return 1;
        }
    }
    std::cout << "PASS: " << sizeof(cases) / sizeof(cases[0])
              << " production domain-filter cases\n";
}
