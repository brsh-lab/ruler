#include "worker_qos.hpp"
#include "ou/intersections.hpp"
#include "ou/nurbs.hpp"
#include "nurbs_projection.hpp"
#include <cmath>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <set>

namespace {
using namespace ou;

struct NonRegularFit : std::runtime_error {
    using std::runtime_error::runtime_error;
};

double dot(Vec3 a, Vec3 b) { return a.x*b.x + a.y*b.y + a.z*b.z; }
double norm(Vec3 a) { return std::sqrt(dot(a,a)); }
Vec3 normal(const PatchJet& jet) {
    const auto a = jet.du, b = jet.dv;
    return {a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x};
}

struct FitScore {
    double loss{};
    double patch_to_stl{};
    double stl_to_patch{};
};

void add_residual(const Quad& face, const PatchJet& jet, double u, double v,
                  Vec3 target, double emphasis, std::vector<Vec3>& offsets,
                  std::vector<double>& weights) {
    const auto n = normal(jet);
    const double magnitude = norm(n);
    if (magnitude < 1e-12) return;
    const auto unit = n/magnitude;
    const auto delta = unit*dot(unit,target - jet.point);
    const double factors[] = {(1-u)*(1-v), u*(1-v), u*v, (1-u)*v};
    for (int k=0; k<4; ++k) {
        const double weight = factors[k]*emphasis;
        offsets[face[k]] = offsets[face[k]] + delta*weight;
        weights[face[k]] += weight;
    }
}

PatchJet refine_parameter(const BezierPatch& patch, Vec3 target, double& u, double& v) {
    auto jet = evaluate(patch,u,v);
    for (int i=0; i<5; ++i) {
        const auto d = target - jet.point;
        const double a = dot(jet.du,jet.du), b = dot(jet.du,jet.dv), c = dot(jet.dv,jet.dv);
        const double determinant = a*c - b*b;
        if (determinant < 1e-24) break;
        const double r = dot(jet.du,d), s = dot(jet.dv,d);
        const double next_u = std::clamp(u + (c*r - b*s)/determinant,0.,1.);
        const double next_v = std::clamp(v + (a*s - b*r)/determinant,0.,1.);
        const auto trial = evaluate(patch,next_u,next_v);
        if (norm(trial.point - target) >= norm(jet.point - target)) break;
        u = next_u;
        v = next_v;
        jet = trial;
    }
    return jet;
}

std::vector<Vec3> sample_source(const TriMesh& source, double tolerance, bool refine_edges) {
    std::vector<Vec3> samples;
    if (refine_edges) samples = source.vertices;
    samples.reserve(samples.size() + source.faces.size());
    std::set<std::pair<std::size_t,std::size_t>> edges;
    std::size_t remaining = 1000000;
    for (const auto& face : source.faces) {
        samples.push_back((source.vertices[face[0]] + source.vertices[face[1]] +
                           source.vertices[face[2]])/3);
        if (!refine_edges || !remaining) continue;
        for (int j=0; j<3; ++j) {
            const auto a = face[j], b = face[(j+1)%3];
            const auto start = source.vertices[a], delta = source.vertices[b] - start;
            const auto divisions = static_cast<unsigned>(
                std::clamp(std::ceil(norm(delta)/(2*tolerance)),1.,48.));
            if (divisions == 1 || !edges.emplace(std::minmax(a,b)).second) continue;
            for (unsigned i=1; i<divisions && remaining; ++i, --remaining)
                samples.push_back(start + delta*(double(i)/divisions));
        }
    }
    return samples;
}

FitScore sample_fit(const std::vector<Vec3>& source_samples, const SourceSurface& surface,
                    const PatchNetwork& network, double threshold, bool two_sided, bool refine_edges,
                    std::vector<Vec3>* offsets = nullptr) {
    std::vector<double> weights;
    if (offsets) weights.assign(offsets->size(),.001);
    FitScore result;
    const unsigned resolution = two_sided ? 6 : 4;
    for (std::size_t f=0; f<network.patches.size(); ++f)
        for (unsigned i=0; i<=resolution; ++i) for (unsigned j=0; j<=resolution; ++j) {
            const double u = double(i)/resolution, v = double(j)/resolution;
            const auto jet = evaluate(network.patches[f],u,v);
            const auto hit = surface.nearest(jet.point);
            result.patch_to_stl = std::max(result.patch_to_stl,hit.distance_mm);
            const double excess = std::max(0.,hit.distance_mm - threshold);
            result.loss += excess*excess;
            if (!offsets) continue;
            const auto n = normal(jet);
            const double magnitude = norm(n);
            if (magnitude < 1e-12 || dot(n/magnitude,hit.normal) < .1) continue;
            add_residual(network.cage.faces[f],jet,u,v,hit.point,.2 + std::min(8.,25*excess),
                         *offsets,weights);
        }

    if (two_sided) {
        constexpr unsigned steps = 2;
        const auto proxy = triangulated(tessellate(network,steps));
        const SourceSurface near_patch(proxy);
        for (const auto target : source_samples) {
            const auto hit = near_patch.nearest(target);
            if (hit.distance_mm < threshold*.66) continue;
            auto [patch,u,v] = patch_coordinate(proxy,hit,steps);
            const auto jet = refine_parameter(network.patches[patch],target,u,v);
            const double distance = norm(jet.point - target);
            result.stl_to_patch = std::max(result.stl_to_patch,distance);
            const double excess = std::max(0.,distance - threshold);
            const double high = refine_edges ? std::max(0.,distance - 1.45*threshold) : 0.;
            result.loss += excess*excess + 25*high*high;
            if (offsets && excess > 0.) {
                const double emphasis = refine_edges ? std::min(150.,55*excess + 1200*high)
                                                    : std::min(12.,40*excess);
                add_residual(network.cage.faces[patch],jet,u,v,target,emphasis,*offsets,weights);
            }
        }
    }
    if (offsets) for (std::size_t i=0; i<offsets->size(); ++i) (*offsets)[i] = (*offsets)[i]/weights[i];
    return result;
}

Mesh fit_cage(const TriMesh& source, Mesh cage, double tolerance, bool refine_edges) {
    const SourceSurface surface(source);
    const auto source_samples = sample_source(source,tolerance,refine_edges);
    auto rebuild = [](const Mesh& mesh) {
        auto network = fit_limit_patches(mesh);
        optimize_seam_planes(network,40,true,true);
        return network;
    };
    auto network = rebuild(cage);
    auto unresolved = check_patch_regularity(network).unresolved_cells;
    for (bool two_sided : {false,true}) {
        if (refine_edges && !two_sided) continue;
        // The first stage starts at the interpolating cage. The second uses
        // updated correspondences and the two-sided sampled loss.
        const auto reference = cage.vertices;
        std::vector<double> shortest(reference.size(),std::numeric_limits<double>::infinity());
        for (const auto& face : cage.faces) for (int j=0; j<4; ++j) {
            const auto a = face[j], b = face[(j+1)%4];
            const double d = norm(reference[a] - reference[b]);
            shortest[a] = std::min(shortest[a],d);
            shortest[b] = std::min(shortest[b],d);
        }
        const unsigned iterations = refine_edges ? 16 : (two_sided ? 12 : 10);
        const double threshold = tolerance*(refine_edges ? .58 : (two_sided ? .56 : .52));
        for (unsigned i=0; i<=iterations; ++i) {
            std::vector<Vec3> offsets(reference.size());
            const auto score = sample_fit(source_samples,surface,network,threshold,two_sided,refine_edges,&offsets);
            std::cout << (two_sided ? "Two-sided" : "Patch fitting") << " pass " << i
                      << ": sampled residual " << score.patch_to_stl << " mm";
            if (two_sided) std::cout << " / " << score.stl_to_patch << " mm";
            std::cout << ", unresolved Jacobian cells " << unresolved << std::endl;
            if (i == iterations || score.loss == 0.) break;
            bool accepted = false;
            for (double step : {1.4,.7,.35,.175}) {
                auto trial = cage;
                for (std::size_t j=0; j<reference.size(); ++j) {
                    auto movement = trial.vertices[j] + offsets[j]*step - reference[j];
                    const double length = norm(movement), limit = .65*shortest[j];
                    if (length > limit) movement = movement*(limit/length);
                    trial.vertices[j] = reference[j] + movement;
                }
                auto next = rebuild(trial);
                const auto next_score = sample_fit(source_samples,surface,next,threshold,two_sided,refine_edges);
                const auto next_unresolved = check_patch_regularity(next).unresolved_cells;
                if (next_unresolved > unresolved || next_score.loss >= score.loss) continue;
                cage = std::move(trial);
                network = std::move(next);
                unresolved = next_unresolved;
                accepted = true;
                break;
            }
            if (!accepted) break;
        }
    }
    if (unresolved) throw NonRegularFit("Fitted cage has unresolved surface regularity");
    return cage;
}
}

int main(int argc, char** argv) {
    ou::set_worker_qos();
    const bool refine_edges = argc == 6 && std::string(argv[5]) == "--refine-edges";
    const bool refine_cage = argc == 6 && std::string(argv[5]) == "--refine-cage";
    if (argc != 5 && !refine_edges && !refine_cage) {
        std::cerr << "Usage: ou-nurbs-fit source.stl cage.obj output.obj tolerance-mm [--refine-edges|--refine-cage]\n"
                     "--refine-cage writes a subdivided, source-projected quad cage; it is not an accepted fit.\n";
        return 2;
    }
    try {
        std::size_t used = 0;
        const std::string value = argv[4];
        const double tolerance = std::stod(value,&used);
        if (used != value.size() || !std::isfinite(tolerance) || tolerance <= 1e-8)
            throw std::runtime_error("Expected a positive, finite tolerance");
        if (std::filesystem::exists(argv[3])) throw std::runtime_error("Output exists");
        const auto source = ou::read_binary_stl(argv[1]);
        auto cage = ou::read_obj(argv[2]);
        if (refine_cage) {
            // Add degrees of freedom where the coarse smooth fit cannot follow
            // source detail. Acceptance still requires the complete NURBS gates.
            cage = ou::refine(std::move(cage),1,200000);
            const ou::SourceSurface surface(source);
            for (auto& point : cage.vertices) point = surface.nearest(point).point;
            ou::validate(cage);
            ou::write_obj(cage,argv[3]);
            std::cout << "Source-projected refinement: " << cage.faces.size() << " quads\n";
            return 0;
        }
        if (!refine_edges) cage = ou::interpolating_limit_cage(cage,16,true);
        ou::write_obj(fit_cage(source,std::move(cage),tolerance,refine_edges),argv[3]);
        return 0;
    } catch (const NonRegularFit& error) {
        std::cerr << "Error: " << error.what() << '\n';
        return 3;
    } catch (const std::exception& error) {
        std::cerr << "Error: " << error.what() << '\n';
        return 1;
    }
}
