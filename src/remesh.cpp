#include "ou/remesh.hpp"
#include "ou/cross_field.hpp"
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <fstream>
#include <functional>
#include <iostream>
#include <limits>
#include <map>
#include <queue>
#include <set>
#include <stdexcept>
#include <tuple>

namespace ou {
namespace {
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
double norm(Vec3 a){return std::sqrt(dot(a,a));}
using Edge=std::pair<std::size_t,std::size_t>;
Edge key(std::size_t a,std::size_t b){return std::minmax(a,b);}
struct Q {
    double a[4][4]{}; double weight{};
    Q operator+(const Q& o)const {Q r;for(int i=0;i<4;++i)for(int j=0;j<4;++j)r.a[i][j]=a[i][j]+o.a[i][j];r.weight=weight+o.weight;return r;}
    double cost(Vec3 p)const {double v[]={p.x,p.y,p.z,1},s=0;for(int i=0;i<4;++i)for(int j=0;j<4;++j)s+=v[i]*a[i][j]*v[j];return std::max(0.0,s);}
    Vec3 optimum(Vec3 p,Vec3 q)const {
        double m[3][4];for(int i=0;i<3;++i){for(int j=0;j<3;++j)m[i][j]=a[i][j];m[i][3]=-a[i][3];}
        bool singular=false;
        for(int c=0;c<3;++c){int r=c;for(int i=c+1;i<3;++i)if(std::abs(m[i][c])>std::abs(m[r][c]))r=i;
            if(std::abs(m[r][c])<1e-10){singular=true;break;}
            for(int j=c;j<4;++j)std::swap(m[c][j],m[r][j]);
            auto s=m[c][c];for(int j=c;j<4;++j)m[c][j]/=s;
            for(int i=0;i<3;++i)if(i!=c){s=m[i][c];for(int j=c;j<4;++j)m[i][j]-=s*m[c][j];}}
        Vec3 best=(p+q)/2;
        for(auto v:{p,q})if(cost(v)<cost(best))best=v;
        if(!singular){Vec3 v{m[0][3],m[1][3],m[2][3]};
            if(std::isfinite(v.x)&&std::isfinite(v.y)&&std::isfinite(v.z)&&norm(v-(p+q)/2)<=norm(p-q)&&cost(v)<cost(best))best=v;}
        return best;
    }
};
struct Candidate {double score;std::size_t a,b;std::uint64_t va,vb;Vec3 p;bool operator<(const Candidate&o)const{return score>o.score;} };
std::uint32_t read_u32(std::istream& in){unsigned char b[4];in.read(reinterpret_cast<char*>(b),4);if(!in)throw std::runtime_error("Truncated STL");return std::uint32_t(b[0])|(std::uint32_t(b[1])<<8)|(std::uint32_t(b[2])<<16)|(std::uint32_t(b[3])<<24);}
float read_float(std::istream& in){auto n=read_u32(in);float f;std::memcpy(&f,&n,4);return f;}
void put_u32(std::ostream& out,std::uint32_t x){for(int i=0;i<4;++i)out.put(static_cast<char>((x>>(8*i))&255));}
void put_float(std::ostream& out,double x){float f=static_cast<float>(x);std::uint32_t n;std::memcpy(&n,&f,4);put_u32(out,n);}
}
TriMesh read_binary_stl(const std::filesystem::path& path){
    std::ifstream in(path,std::ios::binary);if(!in)throw std::runtime_error("Cannot open STL");
    in.seekg(80);auto n=read_u32(in);
    if(std::filesystem::file_size(path)!=84ull+50ull*n)throw std::runtime_error("Only binary STL supported (size mismatch)");
    if(n==0||n>500000)throw std::runtime_error("STL triangle budget is 1..500000");
    TriMesh m;std::map<std::tuple<double,double,double>,std::size_t> ids;
    for(std::uint32_t i=0;i<n;++i){for(int j=0;j<3;++j)(void)read_float(in);Triangle f;
        for(auto& v:f){Vec3 p{read_float(in),read_float(in),read_float(in)};
            if(!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z))throw std::runtime_error("Non-finite STL point");
            auto t=std::make_tuple(p.x,p.y,p.z);auto found=ids.find(t);if(found==ids.end()){v=m.vertices.size();ids[t]=v;m.vertices.push_back(p);}else v=found->second;}
        in.ignore(2);if(!in)throw std::runtime_error("Truncated STL attribute");m.faces.push_back(f);}
    return m;
}
Mesh quad_remesh(TriMesh m,const RemeshOptions& options,RemeshReport& report){
    const auto begin=std::chrono::steady_clock::now();
    if(options.target_quads<24||options.target_quads>100000)throw std::runtime_error("Target quads must be 24..100000");
    if(!std::isfinite(options.plane_tolerance_mm)||options.plane_tolerance_mm<=0)throw std::runtime_error("Positive finite plane tolerance required");
    if(m.faces.empty())throw std::runtime_error("Empty triangle mesh");
    if(!std::isfinite(options.field_alignment_weight)||options.field_alignment_weight<0)throw std::runtime_error("Invalid field alignment weight");
    report={};report.input_triangles=m.faces.size();
    const auto nv=m.vertices.size();
    std::vector<std::set<std::size_t>> incident(nv);
    std::vector<Q> quadrics(nv);std::vector<Vec3> initial_normals;std::vector<bool> feature_vertex(nv);std::map<Edge,std::vector<std::pair<std::size_t,std::size_t>>> edges;
    std::set<Triangle> unique_faces;
    for(std::size_t fi=0;fi<m.faces.size();++fi){auto f=m.faces[fi];auto sorted=f;std::sort(sorted.begin(),sorted.end());
        if(sorted[0]==sorted[1]||sorted[1]==sorted[2]||!unique_faces.insert(sorted).second)throw std::runtime_error("Degenerate or duplicate triangle");
        for(auto v:f){if(v>=nv)throw std::runtime_error("Bad triangle index");incident[v].insert(fi);}
        Vec3 n=cross(m.vertices[f[1]]-m.vertices[f[0]],m.vertices[f[2]]-m.vertices[f[0]]);double len=norm(n);
        if(len<1e-12)throw std::runtime_error("Zero area triangle");n=n/len;initial_normals.push_back(n);
        double p[]={n.x,n.y,n.z,-dot(n,m.vertices[f[0]])};Q q;q.weight=1;
        for(int i=0;i<4;++i)for(int j=0;j<4;++j)q.a[i][j]=p[i]*p[j];
        for(auto v:f)quadrics[v]=quadrics[v]+q;
        for(int j=0;j<3;++j)edges[key(f[j],f[(j+1)%3])].push_back({f[j],f[(j+1)%3]});
    }
    for(const auto&[e,u]:edges){(void)e;if(u.size()!=2||u[0].first!=u[1].second||u[0].second!=u[1].first)throw std::runtime_error("STL must be a consistently oriented closed manifold");}
    if(options.protect_sharp_features)for(const auto& entry:edges){auto e=entry.first;std::vector<std::size_t> faces;for(auto f:incident[e.first])if(incident[e.second].count(f))faces.push_back(f);if(faces.size()==2&&dot(initial_normals[faces[0]],initial_normals[faces[1]])<.7071067811865476){feature_vertex[e.first]=true;feature_vertex[e.second]=true;}}
    std::vector<bool> alive(nv,true),face_alive(m.faces.size(),true);std::vector<std::uint64_t> version(nv);
    auto neighbors=[&](std::size_t v){std::set<std::size_t> n;for(auto fi:incident[v])for(auto w:m.faces[fi])if(w!=v)n.insert(w);return n;};
    // Initial vertex fans must be connected (reject a pinched vertex).
    for(std::size_t v=0;v<nv;++v){if(incident[v].empty())throw std::runtime_error("Unused triangle vertex");
        std::set<std::size_t> seen;std::vector<std::size_t> stack{*incident[v].begin()};
        while(!stack.empty()){auto fi=stack.back();stack.pop_back();if(!seen.insert(fi).second)continue;
            for(auto w:m.faces[fi])if(w!=v)for(auto fj:incident[w])if(incident[v].count(fj)&&!seen.count(fj))stack.push_back(fj);}
        if(seen.size()!=incident[v].size())throw std::runtime_error("Pinched triangle vertex");}
    std::priority_queue<Candidate> queue;
    auto enqueue=[&](std::size_t a,std::size_t b){if(a>b)std::swap(a,b);auto q=quadrics[a]+quadrics[b];auto p=q.optimum(m.vertices[a],m.vertices[b]);queue.push({q.cost(p),a,b,version[a],version[b],p});};
    for(const auto&[e,u]:edges){(void)u;enqueue(e.first,e.second);}edges.clear();
    std::size_t remaining=m.faces.size();const auto target_tri=std::max<std::size_t>(12,options.target_quads/2);
    while(remaining>target_tri&&!queue.empty()){
        const auto c=queue.top();queue.pop();auto a=c.a,b=c.b;
        if(!alive[a]||!alive[b]||version[a]!=c.va||version[b]!=c.vb)continue;
        auto na=neighbors(a),nb=neighbors(b);if(!na.count(b))continue;
        auto q=quadrics[a]+quadrics[b];if(std::sqrt(c.score/std::max(1.0,q.weight))>options.plane_tolerance_mm)continue;
        std::set<std::size_t> common;std::set_intersection(na.begin(),na.end(),nb.begin(),nb.end(),std::inserter(common,common.end()));
        std::set<std::size_t> opposite;std::size_t removed=0;
        for(auto fi:incident[a])if(incident[b].count(fi)){++removed;for(auto v:m.faces[fi])if(v!=a&&v!=b)opposite.insert(v);}
        if(removed!=2||opposite.size()!=2||common!=opposite)continue;
        std::set<std::size_t> affected=incident[a];affected.insert(incident[b].begin(),incident[b].end());
        bool valid=true;std::set<Triangle> resulting;
        for(auto fi:affected){auto old=m.faces[fi];bool hasa=std::find(old.begin(),old.end(),a)!=old.end(),hasb=std::find(old.begin(),old.end(),b)!=old.end();if(hasa&&hasb)continue;
            auto f=old;for(auto&v:f)if(v==b)v=a;auto sorted=f;std::sort(sorted.begin(),sorted.end());if(!resulting.insert(sorted).second){valid=false;break;}
            auto pos=[&](std::size_t v){return v==a?c.p:m.vertices[v];};
            auto oldn=cross(m.vertices[old[1]]-m.vertices[old[0]],m.vertices[old[2]]-m.vertices[old[0]]);
            auto newn=cross(pos(f[1])-pos(f[0]),pos(f[2])-pos(f[0]));
            auto l0=norm(oldn),l1=norm(newn);
            auto denom=dot(pos(f[1])-pos(f[0]),pos(f[1])-pos(f[0]))+dot(pos(f[2])-pos(f[1]),pos(f[2])-pos(f[1]))+dot(pos(f[0])-pos(f[2]),pos(f[0])-pos(f[2]));
            if(l1<1e-12||dot(oldn,newn)<0.2*l0*l1||2*std::sqrt(3.0)*l1/denom<0.30){valid=false;break;}}
        if(!valid)continue;
        std::set<std::size_t> touched=na;touched.insert(nb.begin(),nb.end());touched.insert(a);touched.insert(b);
        for(auto fi:affected){auto f=m.faces[fi];for(auto v:f)incident[v].erase(fi);
            bool hasa=std::find(f.begin(),f.end(),a)!=f.end(),hasb=std::find(f.begin(),f.end(),b)!=f.end();
            if(hasa&&hasb){face_alive[fi]=false;--remaining;continue;}
            for(auto&v:f)if(v==b)v=a;m.faces[fi]=f;for(auto v:f)incident[v].insert(fi);}
        m.vertices[a]=c.p;quadrics[a]=q;feature_vertex[a]=feature_vertex[a]||feature_vertex[b];alive[b]=false;++report.collapses;
        for(auto v:touched)++version[v];
        for(auto v:touched)if(alive[v])for(auto w:neighbors(v))enqueue(v,w);
        if(report.collapses%2000==0)std::cerr<<"reduce: "<<remaining<<" triangles\n";
        // Discard stale entries to keep heap memory bounded.
        if(queue.size()>1000000){decltype(queue) fresh;for(std::size_t v=0;v<nv;++v)if(alive[v])for(auto w:neighbors(v))if(v<w){auto qq=quadrics[v]+quadrics[w];auto p=qq.optimum(m.vertices[v],m.vertices[w]);fresh.push({qq.cost(p),v,w,version[v],version[w],p});}queue.swap(fresh);}
    }
    report.reduced_triangles=remaining;
    std::vector<FieldSample> face_alignment(m.faces.size());
    if(options.field_alignment_weight>0){TriMesh reduced;reduced.vertices=m.vertices;std::vector<std::size_t> source_ids;
        for(std::size_t i=0;i<m.faces.size();++i)if(face_alive[i]){reduced.faces.push_back(m.faces[i]);source_ids.push_back(i);}
        auto field=solve_cross_field(reduced,{options.guide_axis,120,options.guide_curve?.12:.03,options.guide_curve});for(std::size_t i=0;i<source_ids.size();++i)face_alignment[source_ids[i]]=field.samples[i];}

    struct Pair {double score;std::size_t a,b;Quad quad;Edge diagonal;};std::vector<Pair> candidates;
    std::map<Edge,std::vector<std::size_t>> current_edges;
    for(std::size_t fi=0;fi<m.faces.size();++fi)if(face_alive[fi])for(int j=0;j<3;++j)current_edges[key(m.faces[fi][j],m.faces[fi][(j+1)%3])].push_back(fi);
    for(const auto&[edge,uses]:current_edges){if(uses.size()!=2)throw std::runtime_error("Simplifier broke manifold edge");
        auto a=uses[0],b=uses[1];std::map<std::size_t,std::size_t> next;
        for(auto fi:{a,b}){auto f=m.faces[fi];for(int j=0;j<3;++j)if(key(f[j],f[(j+1)%3])!=edge)next[f[j]]=f[(j+1)%3];}
        if(next.size()!=4)continue;Quad f{};f[0]=next.begin()->first;for(int j=1;j<4;++j)f[j]=next.at(f[j-1]);if(next.at(f[3])!=f[0])continue;
        auto normal=[&](std::size_t fi){auto t=m.faces[fi];auto n=cross(m.vertices[t[1]]-m.vertices[t[0]],m.vertices[t[2]]-m.vertices[t[0]]);return n/norm(n);};
        double alignment=dot(normal(a),normal(b));if(alignment<(options.protect_sharp_features?.7071067811865476:.5))continue;
        Vec3 n=normal(a)+normal(b);n=n/norm(n);double shortest=1e100,longest=0,angle_error=0;bool convex=true;
        for(int j=0;j<4;++j){auto e=m.vertices[f[(j+1)%4]]-m.vertices[f[j]],prev=m.vertices[f[j]]-m.vertices[f[(j+3)%4]];
            double le=norm(e),lp=norm(prev);shortest=std::min(shortest,le);longest=std::max(longest,le);
            if(dot(cross(prev,e),n)<=1e-10)convex=false;double corner=std::abs(dot(prev,e)/(le*lp));if(corner>0.906307787)convex=false;angle_error+=corner;}
        double field_cost=0;
        if(options.field_alignment_weight>0)for(auto fi:{a,b})for(int j=0;j<4;++j){auto e=m.vertices[f[(j+1)%4]]-m.vertices[f[j]];auto frame=face_alignment[fi];double x=dot(e,frame.u),y=dot(e,frame.v),r=x*x+y*y;if(r>1e-20)field_cost+=1-(x*x*x*x-6*x*x*y*y+y*y*y*y)/(r*r);}
        if(convex&&longest/shortest<4)candidates.push_back({angle_error+longest/shortest+2*(1-alignment)+options.field_alignment_weight*field_cost/8,a,b,f,edge});}
    std::sort(candidates.begin(),candidates.end(),[](const Pair&a,const Pair&b){if(a.score!=b.score)return a.score<b.score;return std::tie(a.a,a.b)<std::tie(b.a,b.b);});
    std::vector<std::size_t> polygon_degree(nv);for(const auto& entry:current_edges){++polygon_degree[entry.first.first];++polygon_degree[entry.first.second];}
    std::vector<bool> matched(m.faces.size());std::vector<std::vector<std::size_t>> polygons;
    auto available=[&](const Pair& pair){
        return !matched[pair.a]&&!matched[pair.b]&&
               polygon_degree[pair.diagonal.first]>3&&polygon_degree[pair.diagonal.second]>3;
    };
    auto match=[&](const Pair& pair){
        --polygon_degree[pair.diagonal.first];
        --polygon_degree[pair.diagonal.second];
        matched[pair.a]=matched[pair.b]=true;
        polygons.emplace_back(pair.quad.begin(),pair.quad.end());
        report.paired_triangles+=2;
    };
    if(options.guide_curve){
        using Rank=std::pair<double,std::size_t>;
        std::priority_queue<Rank,std::vector<Rank>,std::greater<Rank>> pairs;
        auto cost=[&](const Pair& pair){
            const auto a=static_cast<double>(polygon_degree[pair.diagonal.first]);
            const auto b=static_cast<double>(polygon_degree[pair.diagonal.second]);
            return pair.score-.48*(a+b-9);
        };
        for(std::size_t i=0;i<candidates.size();++i)
            if(available(candidates[i]))pairs.emplace(cost(candidates[i]),i);
        while(!pairs.empty()){
            auto [rank,i]=pairs.top();
            pairs.pop();
            const auto& pair=candidates[i];
            if(!available(pair))continue;
            const double updated=cost(pair);
            // Existing priorities can only increase as endpoint degrees drop.
            if(updated>rank)pairs.emplace(updated,i);
            else match(pair);
        }
    }else{
        for(const auto& pair:candidates)if(available(pair))match(pair);
    }
    for(std::size_t fi=0;fi<m.faces.size();++fi)if(face_alive[fi]&&!matched[fi]){polygons.emplace_back(m.faces[fi].begin(),m.faces[fi].end());++report.unpaired_triangles;}
    // Conforming all-quad transition on the recombined polygon mesh; no T junctions.
    Mesh out;std::map<std::size_t,std::size_t> vid;std::map<Edge,std::size_t> midpoint;
    for(const auto& f:polygons)for(auto v:f)if(!vid.count(v)){vid[v]=out.vertices.size();out.vertices.push_back(m.vertices[v]);}
    for(const auto& f:polygons)for(std::size_t j=0;j<f.size();++j){auto e=key(f[j],f[(j+1)%f.size()]);if(!midpoint.count(e)){midpoint[e]=out.vertices.size();out.vertices.push_back((m.vertices[e.first]+m.vertices[e.second])/2);}}
    for(const auto& f:polygons){Vec3 center{};for(auto v:f)center=center+m.vertices[v];auto ci=out.vertices.size();out.vertices.push_back(center/static_cast<double>(f.size()));
        for(std::size_t j=0;j<f.size();++j)out.faces.push_back({vid.at(f[j]),midpoint.at(key(f[j],f[(j+1)%f.size()])),ci,midpoint.at(key(f[(j+f.size()-1)%f.size()],f[j]))});}
    validate(out);report.output_quads=out.faces.size();report.target_reached=report.output_quads<=static_cast<std::size_t>(options.target_quads*1.15);
    report.elapsed_seconds=std::chrono::duration<double>(std::chrono::steady_clock::now()-begin).count();return out;
}
void write_tri_stl(const Mesh& m,const std::filesystem::path& path){
    if(m.faces.size()>std::numeric_limits<std::uint32_t>::max()/2)throw std::runtime_error("Too many STL triangles");
    std::ofstream out(path,std::ios::binary);if(!out)throw std::runtime_error("Cannot write STL");
    char header[80]{};std::string label="OU experimental QuadRemesh triangulated preview; millimetres";std::memcpy(header,label.data(),label.size());out.write(header,80);put_u32(out,static_cast<std::uint32_t>(m.faces.size()*2));
    for(auto f:m.faces)for(auto tri:{Triangle{f[0],f[1],f[2]},Triangle{f[0],f[2],f[3]}}){auto p=m.vertices[tri[0]],q=m.vertices[tri[1]],r=m.vertices[tri[2]],n=cross(q-p,r-p);auto len=norm(n);if(len>0)n=n/len;
        for(auto v:{n,p,q,r}){put_float(out,v.x);put_float(out,v.y);put_float(out,v.z);}out.put(0);out.put(0);}
    out.flush();if(!out)throw std::runtime_error("STL write failed");
}
}
