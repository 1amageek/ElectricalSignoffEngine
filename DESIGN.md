# ElectricalSignoffEngine Design

## Purpose

Power-integrity and electrical-reliability analysis over shared extracted topology.

## Responsibility boundary

This package owns the schemas and engine protocols listed in its public products. It must remain usable without UI state and without the Xcircuite runtime.

## Non-responsibilities

- Routing or layout mutation
- Geometric DRC primitives
- Final release approval

## Dependency direction

```text
standard artifacts / canonical references
                 ↓
ElectricalSignoffEngine protocols and result schemas
                 ↓
native or external-tool backends
                 ↓
Xcircuite composition and stage execution
                 ↓
DesignFlowKernel and .xcircuite artifacts
```

Backends may depend on lower-level data packages. This package must never import `Xcircuite` or `circuit-studio`.

The native backend accepts two explicit lanes: a verified canonical topology JSON artifact, or a verified JSON source bundle containing LogicDesign, PhysicalDesign, PowerIntent, PDK, canonical PEX and an electrical extraction profile. The source extractor preserves routed geometry and connectivity and blocks when current, layer, device or process semantics are unavailable. It does not silently treat GDS/OASIS bytes as electrical semantics; binary layout conversion remains an upstream adapter responsibility.

## Direct child designs

| Design | Responsibility |
|---|---|
| [ElectricalSignoffCore](Sources/ElectricalSignoffCore/DESIGN.md) | Core topology, typed source admission, validation and artifact contracts |

Routed-width/material and exact DBU endpoint extraction contracts are owned by
[TopologyExtraction](Sources/ElectricalSignoffCore/TopologyExtraction/DESIGN.md).
The package composes the retained network into native PI/EM axes. Xcircuite owns
source fixture migration and exact lower commit adoption; PhysicalDesign owns
source geometry qualification. Extraction-profile schema 3 is separate from
canonical topology and result schemas.

## Trust model

Kernel availability, corpus validation, oracle correlation, process-scoped qualification and release approval are distinct states. The package reports capability and evidence; Xcircuite and ToolQualification apply flow policy.

## Artifact requirements

All outputs are immutable run artifacts. A content reference retains format,
digest, and byte count; an availability binding identifies where that exact
content can be read; execution provenance identifies the producer and exact
input design/PDK state needed to reproduce the result.

Every axis result binds its exact input artifact set, in-process invocation,
environment fingerprint, implementation version, and executable SHA-256. The
aggregate result records the same input set and lists every axis producer as a
supporting tool. Evidence manifests bind location-independent output references
to that producer provenance without mixing filesystem or service availability
into evidence identity. Construction and decoding reject incomplete completed
results, producer/provenance mismatches, noncanonical evidence, or artifacts
that are not bound to the retained execution.

`LocalElectricalArtifactStore` receives an artifact root and
`ElectricalArtifactNamespace`. It validates every namespace, run, axis, and
artifact path segments, rejects traversal and symbolic-link escapes, and
creates each report path once using a completed temporary file and an atomic
hard-link create. The root is revalidated before and after directory creation
so a late symbolic-link or non-directory replacement is rejected. Identical repeated content is a typed duplicate
error; different content at the same path is a typed conflict.
`InMemoryElectricalArtifactStore` enforces the same immutability contract.
Neither store owns `.xcircuite`, run lifecycle, approval, resume, design, or
layout state.

## Qualification boundary

```mermaid
flowchart LR
  Spec[Versioned corpus spec] --> Native[Native signoff runner]
  Native --> Expected[Status / count / diagnostics / tolerance comparison]
  Oracle[Independent oracle] --> Agreement[Per-case correlation]
  Expected --> Agreement
  Agreement --> Report[Immutable domain assessment report]
  Report --> Observation[ObservationRecord]
  Observation --> Evidence[ToolQualification evidence]
  Evidence --> Trust[ToolQualification record and policy]
  Trust --> Release[Release eligibility]
```

The runner records native artifacts and oracle observations in each case result.
An oracle observation is independent only when its immutable qualification
artifact binds a distinct oracle binary and exact input/output artifacts to the
same process scope. A native-only pass is corpus evidence; it is not process
qualification.

## Exact PDK Identity Dependency Adoption

[Package.swift](Package.swift) owns the exact revisions consumed by this package.
This adoption consumes the updated PDKCore product directly or transitively.
[Checked PDK identity values](../../Foundation/PDKKit/Sources/PDKCore/Identity/DESIGN.md)
and their immutable schema-2 representation remain owned by the lower contract.
Manifest discovery/exact loading remains owned by
[PDKDiscovery](../../Foundation/PDKKit/Sources/PDKDiscovery/ManifestLoading/DESIGN.md).
Transitive revisions must agree with the composing Xcircuite graph without overrides.
This dependency change preserves this package's domain implementation; lower
behavioral evidence and host identity/provenance tests establish the consumed
contract, not process qualification or unexecuted domain test coverage.

## Verification and Change Impact

The package manifest consumes the [CoreSpice host deployment contract](../CoreSpice/DESIGN.md#responsibilities-and-boundaries) through its exact dependency closure. Changes to that contract require resolution and affected host-product verification.

## Actual-Cell Host Contract Adoption

This package adopts exact LogicDesign/TimingEngine/PhysicalDesignEngine host
contracts through Package.swift. Foundation encoding of retained logical values
is explicitly supplied by LogicDesignSerialization. Retained draft designs are
not reinterpreted as checked actual-cell netlists or functional proofs. Domain
algorithms and qualification policy remain unchanged; timeout-bounded host tests
verify the consumed execution paths. No local override enters release metadata.

## Stage III Native Analysis Contract

The accepted scope preserves all five native axes, operating conditions,
verified topology/source lanes, and immutable evidence. Qualification and release
remain downstream authorities. Exact dependency selectors are root-owned.

| Boundary | Required behavior |
|---|---|
| Numerics | Reject non-finite derived voltage, conductance, RHS, solve output, current, density, stress and lifetime before a passing metric or report can be constructed. Numerical failure is distinct from unavailable semantics and artifact persistence. |
| Corner | Verify the exact PDK manifest identity and declared corner in both lanes. Explicit corner rules are required when the topology declares a corner map; the legacy unscoped rule set applies only to the declared typical corner. |
| ERC | Terminal directions originate in typed gate/library source facts. Legacy non-driver devices remain consumers; an ambiguous whole-device driver without terminal directions is incomplete analysis. Required terminal voltage characterization must be present. |
| Resources | The solver owns request-retained configurable matrix-byte and elimination-work budgets, checks integer arithmetic before allocation, and checks cancellation at net/pivot boundaries. The default budgets permit existing independent-rail fixtures; exceeding a budget is a typed refusal, never a partial result. |
| Evidence | Completed axis payloads retain finite metrics, coherent violation/findings, complete coverage, exact payload/request identity and input artifacts. Persistence and reload must preserve these bindings. |
| CLI | Completed clean/violating, blocked, failed and cancelled execution have truthful exit status. Checked fixtures use the consumed exact PDK/Physical/PEX schemas. |

```text
Verified inputs -> exact identity/corner admission -> axis semantic admission
    -> bounded cancellable native calculation -> finite/coherent payload
    -> immutable report -> retained result -> concrete Host consumer
```

The topology-extraction child remains authoritative for route-length PEX R
allocation and sheet resistance. Via records support the existing characterized
current-density checks; they do not establish a cross-layer resistor graph or
exact branch physics. No new inference or process model is introduced.

Verification uses independent analytic fixtures and concrete counterexamples:
finite overflow, unknown corner, floating input of a driver, missing voltage,
solver budget exhaustion, cancellation, invalid completed evidence, CLI status,
source capture/reload, route-width and PEX length allocation. API and actual built
CLI proofs precede the coherent owner commit. Exact Host/Studio adoption and
cumulative same-candidate proof remain system-owned.

The default solver budget is 64 MiB for two dense matrices/row metadata/RHS and
100 million conservative elimination work units per solve. Positive caller
budgets may vary; checked overflow and pre-allocation admission always apply.
Changing defaults requires the independent-rail latency and exact budget-boundary
proof. These are execution limits, not a process qualification claim.

## Final Dependency Floor Compatibility

The exact final Foundation, LogicDesign, PDKKit, PhysicalDesignEngine and PEXEngine
selectors in Package.swift adopt the system-owned final floor. Production source
and behavioral tests remain byte-identical to the Stage III native analysis
candidate. The existing [native analysis contract](#stage-iii-native-analysis-contract)
and topology-extraction law remain authoritative. Focused source JSON decoding,
independent R/IR/J, report capture/reload and semantic/numerical refusals verify
this adoption. DEF grammar qualification and final Host/Cockpit consumption are
owned by their respective packages/system stages.

## Physical DRC Compatibility Readoption

Package.swift adopts the exact PhysicalDesignEngine revision containing the
normalized native DRC deadline/cancellation contract. Electrical source and tests
remain unchanged. The direct JSON source consumer verifies the existing native
width/R/IR/J and retained input/report contract after adoption. DRC failure
execution remains Physical/DRC-owned; no electrical model, profile or qualification
claim changes. Prior unaffected behavioral and actual CLI evidence is retained.

The exact Physical selector also adopts the native LogicEngine closure after
Legacy product removal. That removed path is outside this unchanged native JSON
source profile; the same R/IR/J and artifact-binding consumer verifies readoption.

## Public logic and physical dependencies

Use the published PhysicalDesignEngine dependency selectors for the direct
LogicDesign, CircuiteFoundation, PDKKit and PEXEngine products. Verify the
exact resolved graph without local package overrides. The topology and
measurement contracts remain unchanged. Check both source and canonical
inputs, raw CLI results, immutable artifacts and refusal on incomplete
analysis. Host adoption and process qualification remain separate decisions.
