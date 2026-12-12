"""Wrap an MLX-LM streaming iterator without modifying the MLX-LM package."""
import time
from gpucoord import Client, ROOT


def paced_stream(*args, app_id="mlx-lm", root=ROOT, rate_context=None, **kwargs):
    from mlx_lm import stream_generate
    from mlx import core as mx
    stream = stream_generate(*args, **kwargs)
    with Client(app_id, root) as client:
        last, count = time.monotonic(), 0
        cost = 0.0
        try:
            while True:
                start = time.monotonic()
                try:
                    result = next(stream)
                except StopIteration:
                    return
                cost += time.monotonic() - start
                if (client.budget() or 100) == 100:
                    cost = 0.0
                elif cost >= 0.004:
                    before_sync = time.monotonic()
                    mx.synchronize()
                    client.rest(cost + time.monotonic() - before_sync)
                    cost = 0.0
                elapsed = time.monotonic() - last
                if elapsed >= 0.5:
                    n = result.generation_tokens
                    client.report((n-count)/elapsed, context=rate_context if count else None)
                    last, count = time.monotonic(), n
                yield result
        finally:
            stream.close()
