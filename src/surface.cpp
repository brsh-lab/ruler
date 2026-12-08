#include "ou/surface.hpp"
#include <algorithm>
#include <cmath>
#include <map>
#include <set>
#include <stdexcept>
#include <string>

namespace ou {
namespace {
using Edge = std::pair<std::size_t,std::size_t>;
struct Use { std::size_t face,a,b; };
struct Topology {
    std::map<Edge,std::vector<Use>> edges;
    std::vector<std::vector<std::size_t>> incident;
    std::vector<std::set<std::size_t>> neighbors;
};
Edge key(std::size_t a,std::size_t b) { return std::minmax(a,b); }
Topology topology(const Mesh& m) {
    if(m.faces.empty() || m.vertices.empty()) throw std::runtime_error("Empty mesh");
    Topology t;
    t.incident.resize(m.vertices.size()); t.neighbors.resize(m.vertices.size());
    for(const auto p:m.vertices)
        if(!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z))
            throw std::runtime_error("Non-finite vertex coordinate");
    for(std::size_t fi=0;fi<m.faces.size();++fi) {
        const auto& f=m.faces[fi];
        if(std::set<std::size_t>(f.begin(),f.end()).size()!=4)
            throw std::runtime_error("Quad has repeated vertex indices");
        for(auto v:f) {
            if(v>=m.vertices.size()) throw std::runtime_error("Vertex index out of range");
            t.incident[v].push_back(fi);
        }
        for(int j=0;j<4;++j) {
            const auto a=f[j],b=f[(j+1)%4];
            auto d=m.vertices[a]-m.vertices[b];
            if(d.x*d.x+d.y*d.y+d.z*d.z<=1e-24)
                throw std::runtime_error("Zero-length edge");
            t.edges[key(a,b)].push_back({fi,a,b});
            t.neighbors[a].insert(b); t.neighbors[b].insert(a);
        }
    }
    for(const auto& entry:t.edges) {
        const auto& u=entry.second;
        if(u.size()!=2) throw std::runtime_error("Open or non-manifold edge; closed quad cage required");
        if(u[0].a!=u[1].b || u[0].b!=u[1].a)
            throw std::runtime_error("Inconsistent face orientation");
    }
    // Edges alone cannot detect a pinched vertex; require one connected face fan.
    for(std::size_t v=0;v<m.vertices.size();++v) {
        if(t.incident[v].empty()) throw std::runtime_error("Unused vertex");
        std::set<std::size_t> seen;
        std::vector<std::size_t> todo{t.incident[v].front()};
        while(!todo.empty()) {
            auto fi=todo.back(); todo.pop_back();
            if(!seen.insert(fi).second) continue;
            const auto& f=m.faces[fi];
            auto j=std::find(f.begin(),f.end(),v)-f.begin();
            for(auto w:{f[(j+1)%4],f[(j+3)%4]})
                for(auto use:t.edges.at(key(v,w)))
                    if(!seen.count(use.face)) todo.push_back(use.face);
        }
        if(seen.size()!=t.incident[v].size()) throw std::runtime_error("Pinched non-manifold vertex");
    }
    return t;
}
}
void validate(const Mesh& m) { (void)topology(m); }
Mesh subdivide(const Mesh& m) {
    const auto t=topology(m);
    std::vector<Vec3> fp;
    for(const auto& f:m.faces) {
        Vec3 p{}; for(auto i:f) p=p+m.vertices[i]; fp.push_back(p/4);
    }
    Mesh out;
    out.vertices.reserve(m.vertices.size()+t.edges.size()+m.faces.size());
    for(std::size_t i=0;i<m.vertices.size();++i) {
        auto p=m.vertices[i];
        double n=static_cast<double>(t.incident[i].size());
        Vec3 f{},r{};
        for(auto fi:t.incident[i]) f=f+fp[fi];
        for(auto j:t.neighbors[i]) r=r+(p+m.vertices[j])/2;
        f=f/n; r=r/static_cast<double>(t.neighbors[i].size());
        out.vertices.push_back((f+r*2+p*(n-3))/n);
    }
    std::map<Edge,std::size_t> eid;
    for(const auto& [e,u]:t.edges) {
        eid[e]=out.vertices.size();
        out.vertices.push_back((m.vertices[e.first]+m.vertices[e.second]+fp[u[0].face]+fp[u[1].face])/4);
    }
    auto start=out.vertices.size();
    out.vertices.insert(out.vertices.end(),fp.begin(),fp.end());
    out.faces.reserve(m.faces.size()*4);
    for(std::size_t fi=0;fi<m.faces.size();++fi) {
        const auto& f=m.faces[fi];
        for(int j=0;j<4;++j)
            out.faces.push_back({f[j],eid.at(key(f[j],f[(j+1)%4])),start+fi,eid.at(key(f[(j+3)%4],f[j]))});
    }
    return out;
}
Mesh refine(Mesh m,unsigned levels,std::size_t max_faces) {
    validate(m);
    if(levels>8) throw std::runtime_error("Maximum 8 subdivision levels");
    auto count=m.faces.size();
    if(count>max_faces) throw std::runtime_error("Input exceeds face budget");
    for(unsigned i=0;i<levels;++i) {
        if(count>max_faces/4) throw std::runtime_error("Refinement face budget exceeded; reduce levels");
        count*=4;
    }
    for(unsigned i=0;i<levels;++i) m=subdivide(m);
    return m;
}
std::vector<Vec3> limit_positions(const Mesh& m) {
    const auto t=topology(m);
    std::vector<Vec3> out;
    for(std::size_t i=0;i<m.vertices.size();++i) {
        double n=static_cast<double>(t.incident[i].size());
        auto p=m.vertices[i]*(n*n);
        for(auto j:t.neighbors[i]) p=p+m.vertices[j]*4;
        for(auto fi:t.incident[i]) {
            const auto& f=m.faces[fi];
            auto j=std::find(f.begin(),f.end(),i)-f.begin();
            p=p+m.vertices[f[(j+2)%4]];
        }
        out.push_back(p/(n*(n+5)));
    }
    return out;
}
}
