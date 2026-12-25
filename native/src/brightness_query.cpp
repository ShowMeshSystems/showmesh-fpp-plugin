#include "showmesh/brightness_query.h"

#include <cmath>
#include <utility>
#include <vector>

#include "showmesh/excluded_ranges.h"
#include "showmesh/json.h"

#ifndef SHOWMESH_PLUGIN_VERSION
#define SHOWMESH_PLUGIN_VERSION "dev"
#endif

namespace showmesh {

namespace {

constexpr bool safeVersion(std::string_view v) {
    if (v.empty() || v.size() > 64) return false;
    for (const char c : v) {
        const bool alnum = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
        if (!alnum && c != '.' && c != '-' && c != '+' && c != '_') return false;
    }
    return true;
}

static_assert(safeVersion(SHOWMESH_PLUGIN_VERSION),
              "SHOWMESH_PLUGIN_VERSION must be 1 to 64 of A-Z a-z 0-9 . + _ -");

}  // namespace

const char* const kPluginVersion = SHOWMESH_PLUGIN_VERSION;

const char* const kBrightnessQueryPath = "/showmesh/brightness";
const char* const kBrightnessQueryLanPath = "/api/plugin-apis/showmesh/brightness";

BrightnessQueryResponse brightnessQueryResponseFor(const json::CanonicalResult& rendered) {
    // No numbers on failure: a zeroed document would be read as a real ceiling of 0.
    if (!rendered.ok) return BrightnessQueryResponse{500, std::string()};
    return BrightnessQueryResponse{200, rendered.text};
}

BrightnessQueryResponse renderBrightnessQuery(const BrightnessEngine& engine, TimeMillis now,
                                              std::string_view pluginVersion) {
    std::vector<json::Value::Member> members;
    members.emplace_back("schemaVersion", json::Value::makeNumber(kBrightnessQuerySchemaVersion));
    members.emplace_back("ceiling", json::Value::makeNumber(std::lround(engine.ceilingAt(now))));
    members.emplace_back("ceilingTarget", json::Value::makeNumber(std::lround(engine.ceilingTarget())));
    members.emplace_back("ceilingFadeEndMillis",
                         json::Value::makeNumber(static_cast<double>(engine.ceilingFadeEndMillisAt(now))));
    members.emplace_back("ceilingChangedAtMillis",
                         json::Value::makeNumber(static_cast<double>(engine.ceilingChangedAtMillis())));
    members.emplace_back("transitionGain", json::Value::makeNumber(std::lround(engine.gainAt(now))));
    members.emplace_back("effectiveOutput", json::Value::makeNumber(engine.effectivePercentAt(now)));
    members.emplace_back("fadeActive", json::Value::makeBool(engine.fadingAt(now)));
    members.emplace_back("weatherGateClosed", json::Value::makeBool(engine.weatherGateClosed()));
    members.emplace_back("channelRanges", rangesValue(engine.ranges().apply));
    members.emplace_back("excludedRanges", rangesValue(engine.ranges().exclude));
    members.emplace_back("updatedAtMillis", json::Value::makeNumber(static_cast<double>(now)));
    members.emplace_back("pluginVersion", json::Value::makeString(std::string(
                                              pluginVersion.empty() ? "dev" : pluginVersion)));
    json::CanonicalResult rendered = json::canonicalize(json::Value::makeObject(std::move(members)));
    return brightnessQueryResponseFor(rendered);
}

}  // namespace showmesh
