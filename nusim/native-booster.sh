#!/usr/bin/env bash
# Build B-Human's Booster app (Src/Apps/Booster) natively on x86_64 for NUSim, instead of cross-compiling for the
# robot's arm64 Orin. Patches the sources (idempotent: each patch is skipped once applied), then builds.
#   BHUMAN_DIR  the checkout (default: the parent of this script's directory)
#   BOOSTER_SDK Booster SDK 1.7.0 (d5d8f7ae76), only needed when Util/BoosterRoboticsSDK/lib/Linux has no x86_64 SDK
#   JOBS        build jobs (default 8)
#   PATCH_ONLY  set: patch the sources, don't build
set -euo pipefail
cd "${BHUMAN_DIR:-$(dirname "$(readlink -f "$0")")/..}"
SDK=${BOOSTER_SDK:-}   # Booster SDK 1.7.0, the release whose headers B-Human vendors

# 1. BOOSTER_NATIVE: skip the arm64 toolchain and use x86_64 ("Linux") copies of the vendored libraries
cmake_file=Make/CMake/CMakeLists.txt
if ! grep -q BOOSTER_NATIVE $cmake_file; then
    python3 - "$cmake_file" <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
text = text.replace('LinuxArm64', '${BOOSTER_ARCH_DIR}')
text = text.replace('"${BHUMAN_PREFIX}/Util/Buildchain/Booster/lib/libasound.so.2.0.0"', '"${BOOSTER_ALSA}"')
text = text.replace('if(BUILD_BOOSTER)\n  set(CMAKE_TOOLCHAIN_FILE', 'if(BUILD_BOOSTER AND NOT BOOSTER_NATIVE)\n  set(CMAKE_TOOLCHAIN_FILE', 1)
text = text.replace('project(B-Human LANGUAGES CXX)\n', 'project(B-Human LANGUAGES CXX)\n\nif(BOOSTER_NATIVE)\n  add_compile_options(-march=native)\n  set(BOOSTER_ARCH_DIR Linux)\n  set(BOOSTER_ALSA /usr/lib/x86_64-linux-gnu/libasound.so)\nelse()\n  set(BOOSTER_ARCH_DIR LinuxArm64)\n  set(BOOSTER_ALSA "${CMAKE_CURRENT_SOURCE_DIR}/../../Util/Buildchain/Booster/lib/libasound.so.2.0.0")\nendif()\n', 1)
# The robot (arm64) build has no CompiledNN, the desktop's x86 JIT: its networks run through ONNX instead
text = text.replace('  include("../CMake/CompiledNN.cmake")\nendif()', '  if(NOT BUILD_BOOSTER)\n    include("../CMake/CompiledNN.cmake")\n  endif()\nendif()', 1)
open(path, 'w').write(text)
EOF
fi
# BOOSTER_NATIVE for every target (the option and skill library is its own target)
grep -q "add_compile_definitions(BOOSTER_NATIVE)" $cmake_file ||
    sed -i 's|^  add_compile_options(-march=native)$|&\n  add_compile_definitions(BOOSTER_NATIVE)|' $cmake_file
grep -q "add_compile_definitions(BOOSTER_NATIVE)" $cmake_file

# The robot's asmjit is a header shim (CompiledNN2ONNX/arm64/include). On x86_64 the image code JITs with the real one.
rm -rf Util/CompiledNN2ONNX/arm64/include/asmjit
bhuman_cmake=Make/CMake/B-Human.cmake
grep -q "BOOSTER_NATIVE" $bhuman_cmake || sed -i 's|^  target_link_libraries(B-Human${TARGET_SUFFIX} PRIVATE Booster::Booster::SDK)$|&\n  if(BOOSTER_NATIVE)\n    target_link_libraries(B-Human${TARGET_SUFFIX} PRIVATE asmjit)\n    target_compile_definitions(B-Human${TARGET_SUFFIX} PRIVATE BOOSTER_NATIVE)\n  endif()|' $bhuman_cmake
grep -q "BOOSTER_NATIVE" $bhuman_cmake

# NUSim has no LED service (rt/LightControlApiTopic): each LED update would block Motion until the RPC times out
provider=Src/Modules/Infrastructure/BoosterProvider/BoosterProvider.cpp
python3 - "$provider" <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
old = "  if(Global::getSettings().robotType == Settings::k1)\n  {\n    if(!systemSensorData.emergencyMode)\n    {\n      const bool on"
new = "#ifdef BOOSTER_NATIVE\n  if(false)\n#else\n  if(Global::getSettings().robotType == Settings::k1)\n#endif\n  {\n    if(!systemSensorData.emergencyMode)\n    {\n      const bool on"
if new not in text:
    assert text.count(old) == 1
    text = text.replace(old, new)
# Torque and temperature come from motor_state_parallel, which NUSim fills with the 12 leg motors only
old = "    jointSensorData.torque[index] = lowState.motor_state_parallel()[joint].tau_est();\n    const unsigned char temperature = lowState.motor_state_parallel()[joint].temperature();\n"
new = "    const auto& motors = lowState.motor_state_parallel().size() == lowState.motor_state_serial().size()\n                         ? lowState.motor_state_parallel() : lowState.motor_state_serial();\n    jointSensorData.torque[index] = motors[joint].tau_est();\n    const unsigned char temperature = motors[joint].temperature();\n"
if new not in text:
    assert text.count(old) == 1
    text = text.replace(old, new)
open(path, "w").write(text)
EOF

# In the sim nobody presses the robot's buttons: stay in custom mode after start-up instead of going back to damping
# until F1 is held, and start the player active instead of unstiff until stand is held
booster_cmake=Make/CMake/Booster.cmake
grep -q "BOOSTER_NATIVE" $booster_cmake || sed -i 's|^  add_executable(Booster ${BOOSTER_SOURCES})$|&\n  if(BOOSTER_NATIVE)\n    target_compile_definitions(Booster PRIVATE BOOSTER_NATIVE)\n  endif()|' $booster_cmake
grep -q "BOOSTER_NATIVE" $booster_cmake
python3 - Src/Apps/Booster/Main.cpp Src/Modules/Infrastructure/GameStateProvider/GameStateProvider.cpp <<'EOF'
import sys
main, game_state = sys.argv[1:]
text = open(main).read()
old = "      // Switch K1 back into damping mode\n      if(settings.robotType == Settings::k1)\n"
new = "      // Switch K1 back into damping mode\n#ifdef BOOSTER_NATIVE\n      if(false)\n#else\n      if(settings.robotType == Settings::k1)\n#endif\n"
if new not in text:
    assert text.count(old) == 1
    open(main, "w").write(text.replace(old, new))
text = open(game_state).read()
old = "  if(gameState.state != GameState::afterHalf)\n"
new = "#ifdef BOOSTER_NATIVE\n  static bool started = false;\n  if(!started)\n  {\n    started = true;\n    setToActive();\n  }\n#endif\n\n" + old
if new not in text:
    assert text.count(old) == 1
    open(game_state, "w").write(text.replace(old, new))
EOF
# Without buttons a K1 never leaves the behaviour's "inactive" and "prepare" states (left by holding stand, then walk)
# or play dead (left only into prepare): go active whenever there is no emergency, and leave play dead as in SimRobot
python3 - Src/Modules/BehaviorControl/SkillBehaviorControl/Options/HandlePhysicalRobot.cpp Src/Modules/MotionControl/MotionEngine/MotionEngine.cpp <<'EOF'
import sys
option, engine = sys.argv[1:]
text = open(option).read()
old = "    else if(SystemCall::getMode() == SystemCall::simulatedRobot && theGameState.playerState"
new = "#ifdef BOOSTER_NATIVE\n    else\n      goto active;\n#else\n" + old
if new not in text:
    assert text.count(old) == 1
    end = "      goto prepare;\n  }\n"
    assert text.count(end) == 1
    text = text.replace(old, new).replace(end, "      goto prepare;\n#endif\n  }\n")
    open(option, "w").write(text)
text = open(engine).read()
for old in ("         (SystemCall::getMode() != SystemCall::physicalRobot\n",
            "  request.motion = SystemCall::getMode() == SystemCall::simulatedRobot ? MotionRequest::stand : MotionRequest::prepare;\n"):
    new = "#ifdef BOOSTER_NATIVE\n" + old.replace("SystemCall::getMode() != SystemCall::physicalRobot", "true").replace("SystemCall::getMode() == SystemCall::simulatedRobot", "true") + "#else\n" + old + "#endif\n"
    if new not in text:
        assert text.count(old) == 1
        text = text.replace(old, new)
open(engine, "w").write(text)
EOF

# The CPU temperature comes from the robot's thermal zones in /sys, which a container needn't have: report none
python3 - Src/Modules/Infrastructure/BoosterProvider/BoosterProvider.cpp <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
for old in ("    zoneTemperatureFiles[i] = ::open(zoneTemperaturePath, O_RDONLY);\n    ASSERT(zoneTemperatureFiles[i] >= 0);\n",
            "  char buffer[8];\n  ssize_t length = ::pread(zoneTemperatureFiles[zone], buffer, 8, 0);\n"):
    if old.startswith("    zone"):
        new = ("#ifdef BOOSTER_NATIVE\n    zoneTemperatureFiles[i] = -1;\n#else\n" + old + "#endif\n")
    else:
        new = "#ifdef BOOSTER_NATIVE\n  return SensorData::off;\n#endif\n" + old
    if new not in text:
        assert text.count(old) == 1, old
        text = text.replace(old, new)
open(path, "w").write(text)
EOF

# Team messages go to the first wl* interface's broadcast address: in the sim, to every robot on this machine instead
python3 - Src/Libs/Network/UdpComm.cpp <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
old = "std::string UdpComm::getWifiBroadcastAddress()\n{\n"
new = old + "#ifdef BOOSTER_NATIVE\n  return \"255.255.255.255\";\n#endif\n"
if new not in text:
    assert text.count(old) == 1
    open(path, "w").write(text.replace(old, new))
EOF

# On the robot it has the CPU to itself and runs its threads at SCHED_FIFO. Sharing a machine with the sim, those would
# starve the sim's physics thread (no LowState for over 50 ms is an emergency), so every thread stays SCHED_OTHER
python3 - Src/Libs/Platform/Linux/Thread.cpp Src/Apps/Booster/Main.cpp <<'EOF'
import sys
thread, main = sys.argv[1:]
text = open(thread).read()
old = "      default:\n        param.sched_priority = priority;\n        VERIFY(!pthread_setschedparam(thread->native_handle(), SCHED_FIFO, &param));\n"
new = "      default:\n#ifdef BOOSTER_NATIVE\n        VERIFY(!pthread_setschedparam(thread->native_handle(), SCHED_OTHER, &param));\n#else\n        param.sched_priority = priority;\n        VERIFY(!pthread_setschedparam(thread->native_handle(), SCHED_FIFO, &param));\n#endif\n"
if new not in text:
    assert text.count(old) == 1
    open(thread, "w").write(text.replace(old, new))
text = open(main).read()
old = "  param.sched_priority = 21; // One more than Motion\n  if(pthread_setschedparam(pthread_self(), SCHED_FIFO, &param))\n"
new = "  param.sched_priority = 21; // One more than Motion\n#ifdef BOOSTER_NATIVE\n  if(false)\n#else\n  if(pthread_setschedparam(pthread_self(), SCHED_FIFO, &param))\n#endif\n"
if new not in text:
    assert text.count(old) == 1
    open(main, "w").write(text.replace(old, new))
EOF

# Every robot of a match shares the sim's IPC namespace (its camera segments), so the assert log's shared memory and
# the body-connected semaphore get a name per robot: $BHUMAN_INSTANCE appended when it is set
python3 - Src/Libs/Platform/Robot/BHAssert.cpp Src/Apps/Booster/Main.cpp <<'EOF'
import sys
assert_file, main = sys.argv[1:]
text = open(assert_file).read()
old = '    fd = shm_open("/bhuman_assert", O_CREAT | O_RDWR, S_IRUSR | S_IWUSR);\n'
new = ('#ifdef BOOSTER_NATIVE\n'
       '    const char* instance = getenv("BHUMAN_INSTANCE");\n'
       '    const std::string name = std::string("/bhuman_assert") + (instance ? std::string("_") + instance : std::string());\n'
       '    fd = shm_open(name.c_str(), O_CREAT | O_RDWR, S_IRUSR | S_IWUSR);\n'
       '#else\n' + old + '#endif\n')
if new not in text:
    assert text.count(old) == 1
    text = text.replace(old, new)
    if "#include <string>" not in text:
        text = text.replace("#include <cstring>\n", "#include <cstring>\n#include <string>\n", 1)
    if "#include <cstdlib>" not in text:
        text = text.replace("#include <cstring>\n", "#include <cstdlib>\n#include <cstring>\n", 1)
    open(assert_file, "w").write(text)
text = open(main).read()
old = ('      const char* signalName = "/bhuman_body_connected";\n'
       '      sem_t* signal;\n'
       '      Signal() : signal(sem_open(signalName, O_CREAT, 0600, 0)) {}\n'
       '      ~Signal() {if(signal) sem_unlink(signalName);}\n')
new = ('#ifdef BOOSTER_NATIVE\n'
       '      const std::string signalName = std::string("/bhuman_body_connected") + (getenv("BHUMAN_INSTANCE") ? std::string("_") + getenv("BHUMAN_INSTANCE") : std::string());\n'
       '      sem_t* signal;\n'
       '      Signal() : signal(sem_open(signalName.c_str(), O_CREAT, 0600, 0)) {}\n'
       '      ~Signal() {if(signal) sem_unlink(signalName.c_str());}\n'
       '#else\n' + old + '#endif\n')
if new not in text:
    assert text.count(old) == 1
    open(main, "w").write(text.replace(old, new))
EOF

# Nobody hears the sim robot, and flite's resampler (cst_wave_resample) memcpys overlapping buffers, which x86's
# memcpy doesn't survive (AddressSanitizer: memcpy-param-overlap, then heap corruption): print what it would say or
# play, and neither synthesise nor play it
python3 - Src/Libs/Platform/Linux/SoundPlayer.cpp <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
for old in ('      fprintf(stderr, "Saying %s\\n", text.c_str());\n#endif\n',
            '      fprintf(stderr, "Playing %s\\n", first.fileOrText.c_str());\n'):
    new = old + "#ifdef BOOSTER_NATIVE\n      continue;\n#endif\n"
    if new not in text:
        assert text.count(old) == 1, old
        text = text.replace(old, new)
open(path, "w").write(text)
EOF

# MessageQueue::filter compacts a queue into itself, so appending a range of it copies between overlapping memory:
# memmove, not memcpy (AddressSanitizer: memcpy-param-overlap in Debug::removeRepetitions)
python3 - Src/Libs/Streaming/MessageQueue.cpp <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
for old, new in (("    std::memcpy(buffer + used, range.first.current, srcSize);\n",
                  "    std::memmove(buffer + used, range.first.current, srcSize);\n"),
                 ("        std::memcpy(dest, src, size);\n", "        std::memmove(dest, src, size);\n")):
    if new not in text:
        assert text.count(old) == 1, old
        text = text.replace(old, new)
open(path, "w").write(text)
EOF

# The networks ask for TensorRT and CUDA, which the robot's ONNX runtime has. Use each only when this one has it.
onnx_header=Util/CompiledNN2ONNX/include/CompiledNN2ONNX/CompiledNN.h
python3 - "$onnx_header" <<'EOF'
import sys
path = sys.argv[1]
text = open(path).read()
has = '[]{{ const auto p = Ort::GetAvailableProviders(); return std::find(p.begin(), p.end(), "{}") != p.end(); }}()'
for flag, provider in (("useTensorRT", "TensorrtExecutionProvider"), ("useCUDA", "CUDAExecutionProvider")):
    text = text.replace(f"      if(settings.{flag})\n", f"      if(settings.{flag} && {has.format(provider)})\n", 1)
if "#include <algorithm>" not in text:
    text = text.replace("#pragma once\n", "#pragma once\n\n#include <algorithm>\n", 1)
open(path, "w").write(text)
EOF
grep -q "TensorrtExecutionProvider" $onnx_header

# PATCH_ONLY=1: stop here, with the sources patched and nothing built
[ -n "${PATCH_ONLY:-}" ] && exit 0

# 2. The x86_64 SDK. It resolves FastDDS by itself (NUbots links it alone), so FastCDR, FastRTPS and foonathan are stubs.
lib=Util/BoosterRoboticsSDK/lib/Linux
mkdir -p $lib
if [ ! -f $lib/libbooster_robotics_sdk.a ]; then
    [ -n "$SDK" ] || { echo "no x86_64 Booster SDK in $lib: set BOOSTER_SDK to Booster SDK 1.7.0" >&2; exit 1; }
    cp $SDK/lib/x86_64/libbooster_robotics_sdk.a $lib/
fi
[ -f $lib/libfastcdr.so ] || echo | clang -shared -x c - -o $lib/libfastcdr.so
[ -f $lib/libfastrtps.so ] || echo | clang -shared -x c - -o $lib/libfastrtps.so
[ -f $lib/libfoonathan_memory-0.7.3.a ] || ar rc $lib/libfoonathan_memory-0.7.3.a

# 3. arm64-only libraries with no x86_64 build: the wake word library gets no-op stubs, RealSense (T1 only) is empty
mkdir -p Util/libduerwen/lib/Linux Util/librealsense2/lib/Linux
cat > /tmp/duerwen.c <<'EOF'
typedef void *HWWakeup;
int Duerwen_wakeup_init(HWWakeup *handle, int lang) { (void)lang; *handle = 0; return 0; }
int Duerwen_wakeup_three_write_data(HWWakeup h, short *a, short *b, short *c, short *r, short *o1, short *o2, short *o3, short *n) { return 0; }
int Duerwen_doa_three_write_data(HWWakeup h, int *w, short *a, short *b, short *c, short *n, int len) { *w = 0; return 0; }
int Duerwen_wakeup_unit(HWWakeup h) { return 0; }
EOF
duerwen=Util/libduerwen/lib/Linux/libduerwen_wakeup_DOA_v1.1.0_20251113.so
[ -f $duerwen ] || clang -shared -fPIC /tmp/duerwen.c -o $duerwen
# RealSense (the T1's camera) has no x86_64 library here: every rs2_ function RealSenseProvider calls returns 0.
# The K1's threads never use it. The functions are listed from the provider's object file once it is compiled.
rs_stub=Util/librealsense2/lib/Linux/librealsense2.so.2.55.1
[ -f $rs_stub ] || echo | clang -shared -x c - -o $rs_stub

# 4. Configure and build only the Booster app
build=Build/Linux/CMake/Develop/BoosterNative
cmake -S Make/CMake -B $build -G Ninja -DBUILD_BOOSTER=ON -DBOOSTER_NATIVE=ON -DCMAKE_BUILD_TYPE=Develop
ninja -C $build -j "${JOBS:-8}" Booster || {
    object=$(find $build -name "RealSenseProvider.cpp.o" | head -1)
    nm -u "$object" | awk '$2 ~ /^rs2_/ {print "void *" $2 "(void) { return 0; }"}' > /tmp/rs2.c
    clang -shared -fPIC /tmp/rs2.c -o $rs_stub
    ninja -C $build -j "${JOBS:-8}" Booster
}
