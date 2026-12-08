#include "ou/cross_field.hpp"
#include <algorithm>
#include <cmath>
#include <complex>
#include <map>
#include <set>
#include <stdexcept>

namespace ou {
namespace {
using C=std::complex<double>;
Vec3 cross(Vec3 a,Vec3 b){return {a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x};}
double dot(Vec3 a,Vec3 b){return a.x*b.x+a.y*b.y+a.z*b.z;}
double norm(Vec3 p){return std::sqrt(dot(p,p));}
Vec3 unit(Vec3 p){double n=norm(p);if(n<1e-12||!std::isfinite(n))throw std::runtime_error("Invalid field vector");return p/n;}
Vec3 transport(Vec3 v,Vec3 from,Vec3 to){
    // Minimal 3D rotation taking adjacent face normals to each other.
    double c=std::clamp(dot(from,to),-1.,1.);auto k=cross(from,to);
    if(c < -0.999999)throw std::runtime_error("Opposing adjacent normals; repair input or split field patches");
    return v+cross(k,v)+cross(k,cross(k,v))/(1+c);
}
struct Frame {Vec3 center,n,x,y;double confidence;};
struct Link {std::size_t to;C rotation;double weight;};
}
Vec3 LongitudinalGuide::direction_at(Vec3 point) const {
    if(tangents.empty()) return axis;
    const auto index=std::clamp((dot(point-origin,axis)-first)/spacing,0.,double(tangents.size()-1));
    const auto lower=static_cast<std::size_t>(index);
    const auto upper=std::min(lower+1,tangents.size()-1);
    const double fraction=index-lower;
    return unit(tangents[lower]*(1-fraction)+tangents[upper]*fraction);
}

LongitudinalGuide estimate_longitudinal_guide(const TriMesh& mesh,Vec3 fallback_axis) {
    LongitudinalGuide guide;
    guide.axis=unit(fallback_axis);
    std::vector<Vec3> centers;
    std::vector<double> areas;
    double total=0;
    for(auto face:mesh.faces){
        const auto a=mesh.vertices.at(face[0]),b=mesh.vertices.at(face[1]),c=mesh.vertices.at(face[2]);
        const double area=norm(cross(b-a,c-a))*.5;
        centers.push_back((a+b+c)/3);
        areas.push_back(area);
        guide.origin=guide.origin+centers.back()*area;
        total+=area;
    }
    if(!std::isfinite(total)||total<=0) throw std::runtime_error("Invalid source area for direction guide");
    guide.origin=guide.origin/total;
    std::array<Vec3,3> matrix{};
    for(std::size_t i=0;i<centers.size();++i){
        const auto p=centers[i]-guide.origin;
        const double weight=areas[i]/total;
        matrix[0]=matrix[0]+p*(p.x*weight);
        matrix[1]=matrix[1]+p*(p.y*weight);
        matrix[2]=matrix[2]+p*(p.z*weight);
    }
    auto covariance=[&](Vec3 axis){return matrix[0]*axis.x+matrix[1]*axis.y+matrix[2]*axis.z;};
    Vec3 axis=guide.axis;
    for(auto candidate:{Vec3{1,0,0},Vec3{0,1,0},Vec3{0,0,1}})
        if(dot(candidate,covariance(candidate))>dot(axis,covariance(axis))) axis=candidate;
    for(int i=0;i<20;++i) axis=unit(covariance(axis));
    const double spread=dot(axis,covariance(axis));
    const double variance=matrix[0].x+matrix[1].y+matrix[2].z;
    // Isotropic shapes have no reliable lengthwise direction.
    if(spread<.68*variance) return guide;
    guide.axis=axis;
    double low=0,high=0;
    for(auto p:mesh.vertices){
        const double t=dot(p-guide.origin,axis);
        low=std::min(low,t);
        high=std::max(high,t);
    }
    constexpr int bins=16;
    guide.spacing=(high-low)/bins;
    guide.first=low+.5*guide.spacing;
    std::array<Vec3,bins> offsets{};
    std::array<double,bins> weights{};
    for(std::size_t i=0;i<centers.size();++i){
        const auto p=centers[i]-guide.origin;
        const double t=dot(p,axis);
        const auto bin=std::clamp(static_cast<int>((t-low)/guide.spacing),0,bins-1);
        weights[bin]+=areas[i];
        offsets[bin]=offsets[bin]+(p-axis*t)*areas[i];
    }
    std::array<Vec3,bins> smooth{};
    for(int i=0;i<bins;++i){
        double weight=0;
        for(int j=std::max(0,i-2);j<=std::min(bins-1,i+2);++j){
            const double factor=3-std::abs(i-j);
            smooth[i]=smooth[i]+offsets[j]*factor;
            weight+=weights[j]*factor;
        }
        if(weight>0) smooth[i]=smooth[i]/weight;
        else if(i>0) smooth[i]=smooth[i-1];
    }
    for(int i=0;i<bins;++i){
        const int left=std::max(0,i-1),right=std::min(bins-1,i+1);
        auto slope=(smooth[right]-smooth[left])/((right-left)*guide.spacing);
        // Keep the estimated end-cap branches from steering the entire shaft.
        const double magnitude=norm(slope);
        if(magnitude>.5) slope=slope*(.5/magnitude);
        guide.tangents.push_back(unit(axis+slope));
    }
    return guide;
}

CrossField solve_cross_field(const TriMesh& m,const FieldOptions& o){
    if(m.faces.empty())throw std::runtime_error("Empty field mesh");
    if(o.sweeps==0||o.sweeps>500||!std::isfinite(o.guide_weight)||o.guide_weight<0)throw std::runtime_error("Invalid field solver options");
    const auto guide=unit(o.guide_axis);std::vector<Frame> frames;
    struct Use {std::size_t face,a,b;};
    std::map<std::pair<std::size_t,std::size_t>,std::vector<Use>> edge_uses;
    std::vector<std::vector<std::size_t>> incident(m.vertices.size());
    for(std::size_t fi=0;fi<m.faces.size();++fi){auto f=m.faces[fi];
        if(std::set<std::size_t>(f.begin(),f.end()).size()!=3)throw std::runtime_error("Repeated triangle vertex");
        for(auto i:f){if(i>=m.vertices.size())throw std::runtime_error("Field vertex index out of range");auto p=m.vertices[i];if(!std::isfinite(p.x)||!std::isfinite(p.y)||!std::isfinite(p.z))throw std::runtime_error("Non-finite field vertex");incident[i].push_back(fi);}
        auto a=m.vertices[f[0]],b=m.vertices[f[1]],c=m.vertices[f[2]];
        auto n=unit(cross(b-a,c-a));
        const auto direction=o.curve?o.curve->direction_at((a+b+c)/3):guide;
        auto x=direction-n*dot(direction,n);double confidence=norm(x);
        if(confidence<1e-8){Vec3 fallback=std::abs(n.x)<.8?Vec3{1,0,0}:Vec3{0,1,0};x=fallback-n*dot(fallback,n);}
        x=unit(x);frames.push_back({(a+b+c)/3,n,x,unit(cross(n,x)),confidence});
        for(int j=0;j<3;++j)edge_uses[std::minmax(f[j],f[(j+1)%3])].push_back({fi,f[j],f[(j+1)%3]});
    }
    std::vector<std::vector<Link>> links(frames.size());std::size_t edge_count=0;
    for(const auto&[key,uses]:edge_uses){(void)key;
        if(uses.size()>2)throw std::runtime_error("Non-manifold field edge");
        if(uses.size()==1)continue;
        if(uses[0].a!=uses[1].b||uses[0].b!=uses[1].a)throw std::runtime_error("Inconsistent field face orientation");
        auto a=uses[0].face,b=uses[1].face;auto& f=frames[a];auto& g=frames[b];
        const bool opposing=dot(g.n,f.n)<-.999999;
        C r{1,0};
        if(!opposing){
            const auto gx=transport(g.x,g.n,f.n);
            const double angle=std::atan2(dot(gx,f.y),dot(gx,f.x));
            r=std::polar(1.,4*angle);
        }
        // Keep fan connectivity while cutting directional transport at a fold
        // where the rotation between the normals is undefined.
        const double weight=opposing?0:1;
        links[a].push_back({b,r,weight});links[b].push_back({a,std::conj(r),weight});
        if(weight>0)++edge_count;
    }
    // One connected incident face fan at every referenced vertex.
    for(std::size_t v=0;v<incident.size();++v)if(!incident[v].empty()){
        std::set<std::size_t> allowed(incident[v].begin(),incident[v].end()),seen;
        std::vector<std::size_t> todo{incident[v].front()};
        while(!todo.empty()){auto f=todo.back();todo.pop_back();if(!seen.insert(f).second)continue;for(auto l:links[f])if(allowed.count(l.to)&&!seen.count(l.to))todo.push_back(l.to);}
        if(seen.size()!=allowed.size())throw std::runtime_error("Pinched field vertex");
    }
    std::vector<C> z(frames.size(),C{1,0});
    auto energy=[&](){double e=0;for(std::size_t i=0;i<z.size();++i){e+=o.guide_weight*frames[i].confidence*std::norm(z[i]-C{1,0});for(auto l:links[i])if(i<l.to)e+=l.weight*std::norm(z[i]-l.rotation*z[l.to]);}return e;};
    CrossField out;out.report.initial_energy=energy();
    // Exact coordinate minimization on the unit circle for each fourfold angle.
    // z=exp(4*i*theta): directions are identical modulo a quarter turn.
    for(unsigned sweep=0;sweep<o.sweeps;++sweep)for(std::size_t i=0;i<z.size();++i){C sum{o.guide_weight*frames[i].confidence,0};for(auto l:links[i])sum+=l.weight*l.rotation*z[l.to];if(std::abs(sum)>1e-14)z[i]=sum/std::abs(sum);}
    out.report.final_energy=energy();out.report.faces=frames.size();out.report.interior_edges=edge_count;out.report.sweeps=o.sweeps;
    std::vector<double> mismatch;
    for(std::size_t i=0;i<z.size();++i){double a=std::arg(z[i])/4;auto& f=frames[i];Vec3 u=f.x*std::cos(a)+f.y*std::sin(a);out.samples.push_back({f.center,f.n,u,cross(f.n,u)});
        for(auto l:links[i])if(i<l.to&&l.weight>0)mismatch.push_back(std::abs(std::arg(std::conj(z[i])*l.rotation*z[l.to]))*.25*180/std::acos(-1.));}
    if(!mismatch.empty()){std::sort(mismatch.begin(),mismatch.end());for(double x:mismatch)out.report.mean_mismatch_degrees+=x;out.report.mean_mismatch_degrees/=mismatch.size();out.report.p95_mismatch_degrees=mismatch[static_cast<std::size_t>(.95*(mismatch.size()-1))];}
    if(out.report.final_energy>out.report.initial_energy+1e-7*std::max(1.,out.report.initial_energy))throw std::runtime_error("Field energy increased unexpectedly");
    return out;
}
}
