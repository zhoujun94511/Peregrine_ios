# Stub diagnostics host whitebox

Run from the repository root (no device, Simulator, network or dependency install):

```sh
PEREGRINE_WHITEBOX_REPORT_DIR=tools/launch/.local/source-diagnostics-20261101/stub-green python3 -B -m unittest discover -s tools/launch/tests -p test_stub_hit_test.py -v
```

To run the same current assertions against the frozen old production sources,
set `PEREGRINE_STUB_SOURCE_ROOT=tools/launch/.local/source-diagnostics-20261101/baseline`
and select `stub-red` as the report root. The archive is read only; tests and
boundary sources come from the current checkout. This env variable selects an
archive beneath the repository with the original `Peregrine/peregrine-stub/`
layout. It never copies fixtures into or changes the frozen baseline.

The test compiles and links the actual `screen/PGStubHitTest.m`, `stub.m`,
`screen/PGStubViewExtractor.m`, `screen/PGStubLeakTracker.m`,
`screen/PGStubTreeBuilder.m`, and `network/PGStubNetWatch.m`
using macOS clang, ARC, Foundation and CoreGraphics. It calls the production
helper and the production `elementTree`/`appInfo` methods. The new `diagnostics`
selector is discovered with `respondsToSelector:` and invoked through its IMP;
there is no replacement implementation, generated production extraction,
source patching, runtime swizzling, or success fallback when it is absent.
The old sources compile and run; missing API/fields fail literal assertions.

`UIKit/UIKit.h` and `PGFakeUIKit.h/.m` supply host property carriers, view
attachment/ancestry, scripted rectangles, screen/window identity, affine
coordinate transport, and scripted public `hitTest:withEvent:` results or
exceptions. They do not model actual UIKit hit selection, rendering,
occlusion, gestures, scenes or screen semantics. Foundation main-thread checks
and background workers are real. `PGTreeStub` overrides only the source window
inventory and optional view filter; production tree building, eligibility,
filtering and evidence logic execute unchanged.

`PGFakeServices.m` (and legacy `GCDWebServer*.h` retained only for frozen
2026-11-01 baseline comparison) are compile/link boundaries for unused HTTP
and performance services (`stub.m` now uses built-in `transport/PGStubServer.h`
instead of `GCDWebServer`). Every operational service entry point raises an
exception. Nothing starts a listener, samples performance or launches an app.
Production `+load` only registers an observer for a host-only notification that
the suite never posts. The compiler keeps `-Wall -Wextra -Werror`, with
`-Wno-unused-parameter` for pre-existing unused callback parameters in `stub.m`.

The original 75 scenarios and their assertions remain intact. Added cases
check version/scope and conservation, positive/negative/nil hits, zero budget,
requests 128 and 129, clamping, conversion/outside/throwing call counts, all ten
unknown reasons, guard precedence, propagated guard exceptions, immutable
snapshots, and eight concurrent workers (1,024 off-main requests plus 128 main
requests). UIKit getter tripwires check early returns and that snapshots make
no UIKit reads. Tree tests exercise nested known evidence, multiple roots,
first-root outer diagnostics, no diagnostics in `elem_info` or children, no
eligible requests, empty/filtered-empty arrays and JSON serialization.

The v1 wire dictionary has `version: 1`, `scope: eligible_probe_requests`,
`limit`, `requests`, `attempts`, `hit_test_calls`, `target`, `blocked`, `unknown`
and `unknown_reasons`. `attempts` is the original consumed `_reads` budget;
`hit_test_calls` increments immediately before a public call, including throws.
Conversion exceptions and outside points spend budget without a public call.
Every request records exactly one target, blocked or unknown result; reason
counts partition unknown. Reasons are sparse and limited to `off_main`,
`no_visible_window`, `multiple_windows`, `context_unavailable`,
`budget_exhausted`, `detached`, `window_unavailable`, `invalid_geometry`,
`outside_window`, `exception`. Guards retain their previous short-circuit order.
Existing guard-getter exceptions still propagate and are counted as unknown;
the existing probe exceptions still return nil. Unknown never becomes false.

`source_diagnostics` is optional metadata on the outer first root only,
after all roots finish (including `depth_limited` from `PGStubTreeBuilder.m`
when recursion depth is capped, which also sets `truncated: true`). An empty
tree remains `[]`, so it has no diagnostics.
`appInfo.source_capabilities` advertises protocol versions only; it does not
prove that a Runner loaded this source. Older stubs and logs have neither
field. Runner consumers must allow absence and validate supplied diagnostics;
Runner code is outside this change's allowed write set and is not tested here.

Each invocation retains a unique `stub-hit-test/run-*` directory: original
source/input bytes and SHA-256s, command argv/cwd, SDK/compiler versions, raw
stdout/stderr and exits, named checks/snapshots/trees, executable and its hash,
and output hashes. Inputs are checked before/after compilation and execution.
All evidence is saved before assertions, including compilation failures,
crashes and invalid JSON; a failed attempt is never overwritten by a later pass.
The first valid red was `stub-red/stub-hit-test/run-373wqb_q`: compile exit 0,
native exit 1, original 75/75 passing and 22 newly failing scenarios. An earlier
compile-boundary failure is retained but is not considered red evidence.

The former README's infinite-rectangle finding describes an older helper.
The frozen 2026-11-01 production baseline already rejects `CGRectInfinite`;
the existing assertion now passes without a behavior change in this slice.
This suite proves host contract behavior only. Real UIKit routing, build/install
identity, actual Stub loading and device/Simulator acceptance remain separate;
`../fixtures/hit_test_fixture.m` is archived as an unexecuted UIKit reference.

`FROZEN.sha256` archives the original 2026-11-01 baseline snapshot checksums
for historical reference (later modularization updated `PGFakeServices.m` and
`test_stub_hit_test.py`). Production bytes are separately archived in each run.
