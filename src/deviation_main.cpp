#include "ou/projection.hpp"
#include "worker_qos.hpp"
#include <cmath>
#include <fstream>
#include <iostream>
#include <sstream>
#include <stdexcept>
#include <string>

int main(int argc, char** argv) {
    ou::set_worker_qos();
    if (argc != 4) {
        std::cerr << "Usage: ou-deviation source.stl preview.obj distances.f32\n";
        return 2;
    }
    try {
        const auto input = ou::read_binary_stl(argv[1]);
        const ou::SourceSurface source(input);
        std::ifstream preview(argv[2]);
        std::ofstream output(argv[3], std::ios::binary);
        if (!preview || !output) throw std::runtime_error("Cannot open deviation input or output");
        std::string line;
        std::size_t samples = 0;
        while (std::getline(preview, line)) {
            std::istringstream row(line);
            std::string kind;
            row >> kind;
            if (kind != "v") continue;
            ou::Vec3 point;
            if (!(row >> point.x >> point.y >> point.z)
                || !std::isfinite(point.x) || !std::isfinite(point.y) || !std::isfinite(point.z)) {
                throw std::runtime_error("Invalid preview vertex");
            }
            const auto distance = static_cast<float>(source.nearest(point).distance_mm);
            if (!std::isfinite(distance)) throw std::runtime_error("Invalid deviation distance");
            output.write(reinterpret_cast<const char*>(&distance), sizeof(distance));
            ++samples;
        }
        output.flush();
        if (!samples || preview.bad() || !output) throw std::runtime_error("Cannot write deviation samples");
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
