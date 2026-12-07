# Layout benchmark

A standalone SwiftPM package that measures the raw `layout()` call from
`SwiftLayout` over a corpus of real DOT graphs plus deterministic synthetic
graphs. It is deliberately **not** part of the root package, so `swift test` in
the repository stays fast and dependency-free.

The benchmark measures the Rust engine across the UniFFI boundary: parsing,
SwiftUI-facing bookkeeping, and rendering are outside the timed region. Use the
sample app when you want to profile the coordinator or `Canvas` rendering.

## Requirements

- macOS 13 or newer (the package uses `getrusage` for peak RSS).
- Swift 6.0 toolchain.
- Network access once, to fetch the Graphviz corpus.

## Quick start

From the repository root:

```sh
# Fetch Graphviz 14.1.5's tests/ tree (~60 MB, sparse clone).
Scripts/fetch-dot-corpus.sh

# Build once in release mode, then benchmark the default corpus.
swift run --package-path Benchmarks -c release layout-benchmark

# Machine-readable results for tracking regressions.
swift run --package-path Benchmarks -c release layout-benchmark \
    --iterations 5 --json benchmark-report.json
```

Without a corpus checkout, the command falls back to a quick synthetic run, so
it is usable immediately after cloning. `layout-benchmark --help` lists every
option.

## Corpus

`Scripts/fetch-dot-corpus.sh` performs a shallow, blob-filtered clone of
Graphviz's GitLab repository and sparse-checks-out only `tests/`. The default
tag is **14.1.5**, which contains the two unusually large real-world cases:

| File | Nodes | Edges | Note |
| --- | ---: | ---: | --- |
| `tests/2475_1.dot` | 150,851 | 152,490 | sparse node/edge cloud |
| `tests/2475_2.dot` | 10,762 | 10,607 | medium real-world graph |
| `tests/2371.dot` | 30,000 | 16,925 | all edges labeled; label-placement stress |
| `tests/1864.dot` | 16,878 | 31,185 | expands to ~7.9M dummy nodes |

Other large files in the same tree (`2593.dot`, …) are also picked up
automatically. To use another Graphviz release:

```sh
GRAPHVIZ_TAG=16.1.2 Scripts/fetch-dot-corpus.sh
# or, to replace an existing checkout:
FORCE=1 GRAPHVIZ_TAG=16.1.2 Scripts/fetch-dot-corpus.sh
```

The checkout lives at `.dot-corpus/graphviz` and is git-ignored. The default
corpus is the curated `tests/graphs` collection plus `2475_1.dot` and
`2475_2.dot`; pass `--corpus PATH` to point at a directory or individual `.dot`
/ `.gv` / Graphviz `-Tjson0` file. Directories are searched recursively.

The rest of Graphviz's `tests/` directory is a regression and fuzz tree. It is
useful for coverage and verification, but the 1864 DOT-dump case still takes
about a minute and a half: cycle breaking creates a very deep layering, and the
resulting ~7.9M dummy nodes make the returned route set expensive to decode
across UniFFI. The whole tree is therefore opt-in:

```sh
... layout-benchmark --corpus .dot-corpus/graphviz/tests --iterations 1
# Skip the remaining heavy DOT-dump case:
... layout-benchmark --corpus .dot-corpus/graphviz/tests --exclude /1864.dot
```

The DOT reader is intentionally small and self-contained. It supports
directed/undirected and strict graphs, quoted and HTML strings, comments,
subgraphs (including subgraph edge endpoints), edge chains, ports, and
attribute defaults. It is not a replacement for `dot`: the corpus contains
intentionally malformed fuzz/regression inputs, so a handful of files are
skipped and reported. Use `--fail-on-invalid` when you want that to be an
error, and `--parse-only` to inspect corpus coverage without running layout.

## Useful runs

```sh
# Parse only: validates the reader and shows the largest graphs.
... layout-benchmark --parse-only --corpus .dot-corpus/graphviz/tests

# The heavy real-world cases, three timed layouts each.
... layout-benchmark \
    --corpus .dot-corpus/graphviz/tests/2475_1.dot \
    --corpus .dot-corpus/graphviz/tests/2475_2.dot \
    --iterations 3

# Whole corpus, one timed layout per graph (good for a smoke test).
... layout-benchmark --iterations 1 --warmup 0

# Skip graphs above 20k nodes, or exclude paths by substring.
... layout-benchmark --max-nodes 20000
... layout-benchmark --exclude /2475_1.dot --exclude /2593.dot

# Synthetic stress cases only: quick | standard | large.
... layout-benchmark --synthetic-profile standard --iterations 3

# Swap engine strategy.
... layout-benchmark --algorithm median-relax --routing orthogonal \
    --direction left-to-right
```

Synthetic graphs cover shapes the Graphviz corpus under-represents: long
chains, wide layers, grids, cycles, random DAGs, parallel edges, self-loops,
and label-heavy chains. They are deterministic across runs.

## What is measured

For each graph the harness performs `--warmup` untimed layouts, then
`--iterations` timed calls to the raw `layout(nodes:edges:config:)` binding.
Reported per graph:

- `median`, `p95`, and worst observed latency.
- Node/edge counts, self-loops, and labeled edges.
- Verification status and failure details.

The aggregate section reports the sum of per-graph medians (effective time),
median/p95/p99/max across graphs, graphs/nodes/edges per second, wall clock,
and peak RSS. JSON reports contain the same data plus the full skip list, run
configuration, and size buckets.

Timing is intentionally **not** parallel. Run the benchmark on an otherwise
idle machine, use the same build configuration and hardware when comparing
numbers, and prefer medians over single runs.

## Verification

`--verify` (the default) checks engine-contract invariants after the last
timed layout:

- exactly one finite position per input node, with no unknown or missing ids;
- exactly one route per input edge, preserving the caller's edge ids and
  endpoints;
- finite waypoints and arrowheads, with the arrow tip at the route's last
  waypoint;
- label position present exactly when label dimensions were supplied;
- self-loop metadata matches self-loop inputs;
- finite, non-inverted bounds that contain every node rectangle, route
  waypoint, and reserved edge-label rectangle.

These are contract checks, not aesthetics: the corpus deliberately contains
ugly and degenerate graphs.

The benchmark calls the raw FFI entry point. The engine emits every route in
the caller's `from` → `to` direction, including edges it reversed for cycle
breaking, so `GraphLayoutCoordinator` passes route geometry through unchanged.
Its separate regression tests cover that contract.

## Exit codes

| Code | Meaning |
| ---: | --- |
| `0` | Success (individual graphs may still have failed). |
| `2` | Usage or I/O error. |
| `3` | At least one graph failed verification. |
| `4` | Corpus files were skipped and `--fail-on-invalid` was set. |

Layout errors are reported in the output and JSON but do not by themselves
change the exit code, because recording engine failures is part of the
benchmark's job.

## Package layout

- `Sources/LayoutBenchmarkCore` — DOT parser, fixture builder, synthetic
  generators, verification, statistics. Covered by `swift test --package-path
  Benchmarks`.
- `Sources/LayoutBenchmark` — CLI, corpus discovery, measurement loop,
  reporting.
