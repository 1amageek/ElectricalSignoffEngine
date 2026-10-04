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
