#include "GPUCoordinator.hpp"
#include <cassert>
#include <iostream>
int main(int argc, char **argv) {
  GPUCoordinatorGate gate;
  assert(!gate.defer(1000,true));
  gate.submitted(1000);
  gate.completed(1010);
  if (argc > 1 && std::string_view(argv[1]) == "cancel") {
    assert(gate.defer(1010,true));
    assert(!gate.defer(1020,false));
    assert(!gate.wake());
    assert(!gate.defer(1050,true));
    return 0;
  }
  if (argc > 1) {
    assert(!gate.defer(1010,true));
    assert(!gate.wake());
    return 0;
  }
  assert(gate.defer(1010,true));
  assert(gate.wake() && *gate.wake() == 1040);
  assert(gate.defer(1020,true)); // An early poll must not reset the wait.
  assert(!gate.defer(1044,true)); // Extra scheduler latency is not pacing.
  gate.submitted(1044);
  gate.completed(1047);
  assert(gate.defer(1047,true));
  assert(!gate.defer(1048,false));
  assert(!gate.wake());
  std::cout << "PASS Splash gate at 25% and idle release\n";
}
