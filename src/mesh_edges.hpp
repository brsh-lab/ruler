#pragma once

#include <algorithm>
#include <array>
#include <cstddef>
#include <functional>
#include <utility>
#include <vector>

namespace ou::detail {
using Edge = std::pair<std::size_t,std::size_t>;

struct EdgeHash {
    std::size_t operator()(Edge edge) const noexcept {
        const auto a = std::hash<std::size_t>{}(edge.first);
        const auto b = std::hash<std::size_t>{}(edge.second);
        return a ^ (b + 0x9e3779b9U + (a << 6) + (a >> 2));
    }
};

struct EdgeUse {
    Edge edge;
    std::size_t face;
    int side;
};

template<std::size_t N>
std::vector<EdgeUse> sorted_edge_uses(const std::vector<std::array<std::size_t,N>>& faces) {
    std::vector<EdgeUse> uses;
    uses.reserve(N*faces.size());
    for (std::size_t i=0; i<faces.size(); ++i) {
        const auto& face = faces[i];
        for (std::size_t j=0; j<N; ++j)
            uses.push_back({std::minmax(face[j],face[(j+1)%N]),i,static_cast<int>(j)});
    }
    std::sort(uses.begin(),uses.end(),[](const auto& a,const auto& b){
        if (a.edge!=b.edge) return a.edge<b.edge;
        if (a.face!=b.face) return a.face<b.face;
        return a.side<b.side;
    });
    return uses;
}
}
