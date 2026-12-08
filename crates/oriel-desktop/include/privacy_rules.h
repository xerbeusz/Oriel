#pragma once
#include <string_view>
#include <unordered_set>

namespace oriel::privacy {
// Small, deliberately conservative seed list of dedicated ad and analytics hosts.
// These are domain rules only, not an EasyList-compatible cosmetic/URL filter.
inline const std::unordered_set<std::string_view> &ad_hosts() {
    static const std::unordered_set<std::string_view> hosts{"doubleclick.net",
                                                            "googlesyndication.com",
                                                            "googleadservices.com",
                                                            "adnxs.com",
                                                            "adsrvr.org",
                                                            "pubmatic.com",
                                                            "rubiconproject.com",
                                                            "openx.net",
                                                            "criteo.com",
                                                            "criteo.net",
                                                            "bidswitch.net",
                                                            "adform.net",
                                                            "adroll.com",
                                                            "advertising.com",
                                                            "media.net",
                                                            "contextweb.com",
                                                            "smartadserver.com",
                                                            "indexexchange.com",
                                                            "yieldmo.com",
                                                            "casalemedia.com",
                                                            "taboola.com",
                                                            "outbrain.com",
                                                            "revcontent.com",
                                                            "adtechus.com",
                                                            "adition.com",
                                                            "smaato.net",
                                                            "lijit.com",
                                                            "sonobi.com",
                                                            "sharethrough.com",
                                                            "33across.com",
                                                            "undertone.com",
                                                            "adzerk.net",
                                                            "spotxchange.com",
                                                            "innovid.com",
                                                            "servedby.flashtalking.com",
                                                            "adservice.google.com",
                                                            "ads.youtube.com"};
    return hosts;
}
inline const std::unordered_set<std::string_view> &tracker_hosts() {
    static const std::unordered_set<std::string_view> hosts{"google-analytics.com",
                                                            "analytics.google.com",
                                                            "googletagmanager.com",
                                                            "scorecardresearch.com",
                                                            "quantserve.com",
                                                            "demdex.net",
                                                            "omtrdc.net",
                                                            "2o7.net",
                                                            "hotjar.com",
                                                            "hotjar.io",
                                                            "mouseflow.com",
                                                            "fullstory.com",
                                                            "clarity.ms",
                                                            "amplitude.com",
                                                            "mixpanel.com",
                                                            "segment.io",
                                                            "api.segment.io",
                                                            "adobedtm.com",
                                                            "nr-data.net",
                                                            "branch.io",
                                                            "appsflyer.com",
                                                            "adjust.com",
                                                            "matomo.cloud",
                                                            "chartbeat.com",
                                                            "chartbeat.net",
                                                            "plausible.io",
                                                            "stats.wp.com",
                                                            "bat.bing.com",
                                                            "connect.facebook.net",
                                                            "analytics.tiktok.com",
                                                            "analytics.twitter.com",
                                                            "analytics.pinterest.com",
                                                            "pixel.quantserve.com",
                                                            "bluekai.com",
                                                            "krxd.net",
                                                            "exelator.com",
                                                            "rlcdn.com",
                                                            "tapad.com",
                                                            "agkn.com",
                                                            "audienceinsights.net",
                                                            "everesttech.net"};
    return hosts;
}
inline std::string_view trim_dot(std::string_view host) {
    if (!host.empty() && host.back() == '.')
        host.remove_suffix(1);
    return host;
}
inline bool within(std::string_view host, std::string_view domain) {
    return !domain.empty() &&
           (host == domain ||
            (host.size() > domain.size() && host[host.size() - domain.size() - 1] == '.' &&
             host.substr(host.size() - domain.size()) == domain));
}
inline bool matches(std::string_view host, std::string_view first,
                    const std::unordered_set<std::string_view> &rules) {
    for (auto part = host; !part.empty();) {
        if (rules.find(part) != rules.end() && !within(first, part))
            return true;
        const auto dot = part.find('.');
        if (dot == std::string_view::npos)
            break;
        part.remove_prefix(dot + 1);
    }
    return false;
}
inline bool block(std::string_view host, std::string_view first, bool ads, bool trackers,
                  bool navigation_or_download) {
    host = trim_dot(host);
    first = trim_dot(first);
    if (navigation_or_download || host.empty() || first.empty() || host == first ||
        within(host, first) || within(first, host))
        return false;
    return (ads && matches(host, first, ad_hosts())) ||
           (trackers && matches(host, first, tracker_hosts()));
}
} // namespace oriel::privacy
