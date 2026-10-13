# ElectricalSignoffCore

## Purpose and Scope

This module owns electrical topology, verified source inputs, typed failures,
and artifact execution contracts. Its parent is the
[package design](../../DESIGN.md). Its changed source-extraction responsibility
is the [TopologyExtraction component](TopologyExtraction/DESIGN.md).

## Responsibilities and Boundaries

Core publishes value/protocol contracts used by analysis axes. It does not own
layout mutation, host stage lifecycle, qualification, or release decisions.
Existing artifact adapters and topology validation remain module boundaries.

## Related Designs

| Design | Relationship | Contract Used | Summary | Cautions |
|---|---|---|---|---|
| [Package](../../DESIGN.md) | parent | standalone signoff composition | axis-independent core | no host dependency |
| [TopologyExtraction](TopologyExtraction/DESIGN.md) | child | source bundle, profile and extracting protocol | exact physical endpoint admission | schema 3 requires explicit migration |

## Architecture

```text
Verified artifact adapters -> TopologyExtraction -> ElectricalTopologyValidator
                                                   -> Analysis axis modules
```

## Contracts and Invariants

Topology validation rejects positive resistor self-edges before canonical
publication or analysis. Source-profile semantics belong to the extraction
component; topology schema and result schemas are separate contracts.

## Verification and Change Impact

`ElectricalSignoffEngineTests/ExtractionTests` covers actual source extraction
and native PI behavior. Engine and evidence targets cover the affected protocol,
artifact, CLI and axis composition. Host integration retains its own immutable
dependency adoption and real native-source proof.

## State, Ownership, and Lifecycle

Topology, configuration, terminal directions and payloads are Sendable values.
Extraction and analysis indexes belong to one call and do not escape. Existing
loaders/stores keep actor isolation and immutable creation; fallible bounded
read-session close remains mandatory. Cancellation must propagate through loader,
axis and persistence error handling rather than becoming a blocked result.

## Failure, Concurrency, and Constraints

Canonical topology admission decodes the already verified PDK bytes and requires
matching process/version and declared corner. Unknown corner or missing axis
semantics produces typed insufficientTopology. Derived numeric failure and solver
resource exhaustion use distinct typed errors. A completed payload is validated
before persistence and during result decode; coverage IDs alone cannot establish
numerical or semantic completeness. Exact payload design/layout/PDK/parasitic
identity and retained input IDs must agree with the execution provenance.

Terminal direction is an optional typed map for schema-compatible decoding.
Known gate pin direction is retained by extraction. Missing maps on legacy
non-driver devices mean all-consumer semantics; legacy whole-device drivers have
no authoritative pin-level meaning and must refuse ERC rather than guessing.
