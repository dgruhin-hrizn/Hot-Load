# Ship a cooperating worker

1. Start with [the reference worker](../Adapters/example_worker.py) and [protocol v1](Protocol.md). Use a distinct ID for each independent submission loop. Hold the resource lease only while doing work.
2. Bound the batch. For asynchronous GPU work, wait for completion before measuring. Never sleep on a callback needed for GPU progress. Measure actual pauses. Release your lease in a cancellation handler or finally block.
3. Write a small test entry point. Read GPU_COORDINATOR_ROOT, GPU_COORDINATOR_ID and HOT_LOAD_TEST_RESOURCE from the environment. Atomically write the current effective integer budget to observed in the test directory. Stop when stop appears. Never use production data for this test.
4. Run the contract checks on a trusted worker. This executes the command as your account. It isolates scheduling state only.
5. Add static metadata to Registry/engines.json and tests for an idle server, work, cancellation and failure. Submit a PR with the engine version, hardware, measured pauses, solo and concurrent results. Explain which paths remain observational. No dynamic downloads or executable code in registry entries.

~~~sh
python3 -B Tools/check_adapter.py -- python3 -B Adapters/example_worker.py
python3 -B Tools/check_adapter.py --cpu -- python3 -B Adapters/example_worker.py
~~~

A passing contract check verifies observed behavior in the harness. It cannot establish GPU core ownership, safety or model output quality.

## Creative tools

Add FFmpeg, Blender or HandBrakeCLI in Applications. Choose the CPU page and copy the CPU launch command from the row menu. Append your executable and arguments. Use a new job. The launcher governs its direct child only. A separately spawned renderer or a GPU encoding backend requires its own integration.

~~~sh
python3 -B "/Applications/Hot Load.app/Contents/Resources/Adapters/gpucoord.py" --cpu ffmpeg -- ffmpeg -i input.mov -c:v libx264 output.mp4
~~~
