CXX = clang++
CPPFLAGS = -Iinclude
CXXFLAGS = -std=c++17 -O3 -g -Wall -Wextra -Wpedantic
ifeq ($(shell uname -sm),Darwin arm64)
CXXFLAGS += -mcpu=native
endif
CORE = surface obj remesh cross_field patch projection global_remesh intersections distance_bounds nurbs step nurbs_bounds
OBJECTS = $(addprefix build/,$(addsuffix .o,$(CORE)))
.PHONY: all test demo clean
all: build/ou-nurbs-fit build/ou-patch-step build/ou-profile build/ou-nurbs-verify build/ou-nurbs build/ou-surface build/ou-quadremesh build/ou-field build/ou-patch build/ou-global build/ou-check build/ou-bounds build/ou-deviation
build:
	mkdir -p build
build/%.o: src/%.cpp Makefile | build
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) -MMD -MP -c $< -o $@
build/test_%.o: tests/%.cpp Makefile | build
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) -MMD -MP -c $< -o $@
build/ou-surface: $(OBJECTS) build/main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/ou-quadremesh: $(OBJECTS) build/quadremesh_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/ou-field: $(OBJECTS) build/field_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/ou-patch: $(OBJECTS) build/patch_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/ou-global: $(OBJECTS) build/global_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/core-tests: $(OBJECTS) build/test_core_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/remesh-tests: $(OBJECTS) build/test_remesh_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/field-tests: $(OBJECTS) build/test_field_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/patch-tests: $(OBJECTS) build/test_patch_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/global-tests: $(OBJECTS) build/test_global_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
test: all build/nurbs-tests build/core-tests build/remesh-tests build/field-tests build/patch-tests build/global-tests build/intersection-tests build/bounds-tests
	./build/nurbs-tests examples/cube.obj build/nurbs-test.step
	python3 tools/check_step.py build/nurbs-test.step
	python3 tools/check_step.py build/nurbs-test.packed.step --grouped
	python3 tools/check_step.py build/nurbs-test.per-quad-packed.step --grouped
	PYTHONDONTWRITEBYTECODE=1 python3 tests/step_pipeline_tests.py
	./build/bounds-tests
	./build/intersection-tests
	./build/global-tests examples/cube.obj
	./build/patch-tests
	./build/field-tests
	./build/remesh-tests examples/cube.obj
	./build/core-tests examples/cube.obj
	./build/ou-surface examples/cube.obj build/cli-negative.obj nope > build/negative.log 2>&1; test $$? -eq 1
	test ! -e build/cli-negative.obj
build/ou-check: $(OBJECTS) build/check_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/intersection-tests: $(OBJECTS) build/test_intersection_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/ou-bounds: $(OBJECTS) build/bounds_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/ou-deviation: $(OBJECTS) build/deviation_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/bounds-tests: $(OBJECTS) build/test_bounds_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@
demo: build/ou-surface
	./build/ou-surface examples/cube.obj build/cube-limit-$$(date +%s).obj 2 limit
clean:
	rm -rf build
-include $(wildcard build/*.d)

build/ou-nurbs: $(OBJECTS) build/nurbs_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
build/nurbs-tests: $(OBJECTS) build/test_nurbs_tests.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/ou-nurbs-verify: $(OBJECTS) build/nurbs_verify_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/ou-profile: $(OBJECTS) build/profile_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/ou-patch-step: $(OBJECTS) build/patch_step_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/ou-nurbs-fit: $(OBJECTS) build/nurbs_fit_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@
