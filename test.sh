#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PYTHONDONTWRITEBYTECODE=1
./build.sh
python3 Tools/check_bundle.py
swiftc -swift-version 5 Sources/{Policy,ProcessMeter,Launcher,Archive,Autopilot,Checks,Engine,ConnectionReport,Memory,Automation,SessionMetrics,Scheduling,Discovery,Thermals,Sensors,FanControl}.swift Sources/ActivityTimeline.swift Tests/ActivityTests.swift Sources/PacingCheck.swift Sources/SetupPlan.swift Tests/SetupTests.swift Tests/PacingTests.swift Tests/LearningTests.swift Tests/PolicyTests.swift -o build/test-policy
build/test-policy
swiftc -swift-version 5 Sources/{Policy,ProcessMeter,Launcher,Archive,Autopilot,Checks,Engine,ConnectionReport,Memory,Automation,SessionMetrics,Scheduling,Discovery,Thermals,Sensors,FanControl}.swift Tests/ConnectionTests.swift -o build/test-connections
swiftc -swift-version 5 Sources/{Policy,ProcessMeter,Launcher,Archive,Autopilot,Checks,Engine,ConnectionReport,Memory,Automation,SessionMetrics,Scheduling,Discovery,Thermals,Sensors,FanControl,BoostSession,MenuBarLayout}.swift Helper/Session.swift Tests/ThermalTests.swift -o build/test-thermals
build/test-thermals
swiftc -swift-version 5 Sources/MenuFan.swift Tests/MenuFanTests.swift -o build/test-menu-fan
build/test-menu-fan
swiftc -swift-version 5 Adapters/GPUClient.swift Tests/Client.swift -o build/test-swift
build/test-swift
xcrun clang++ -std=c++17 -IAdapters -Wall -Wextra -Werror Tests/Client.cpp -o build/test-cpp
build/test-cpp
xcrun clang++ -std=c++20 -IAdapters -Wall -Wextra -Werror Tests/Gate.cpp -o build/test-gate
python3 -m unittest discover -s Tests -v
if command -v cargo >/dev/null; then
    CARGO_TARGET_DIR="$PWD/build/rust" cargo test --locked --manifest-path Adapters/Rust/Cargo.toml
else
    echo "Rust test skipped. Install Cargo and rustc 1.89+ to run it."
fi
python3 Tools/check_adapter.py -- python3 Adapters/example_worker.py
python3 Tools/check_adapter.py --cpu -- python3 Adapters/example_worker.py
python3 Tools/stress.py --cycles 24

if command -v go >/dev/null; then
    export HOT_LOAD_TEST_BINARY="$PWD/build/Hot Load.app/Contents/MacOS/GPUCoordinator"
    (cd Adapters/Go && go vet ./... && go test -count=1 -race ./... && go build -o ../../build/go-probe ./cmd/probe)
    python3 Tools/check_adapter.py -- build/go-probe
    python3 Tools/check_adapter.py --cpu -- build/go-probe
else
    echo "Go tests skipped. Install a current Go release to run them."
fi
