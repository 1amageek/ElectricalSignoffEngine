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

## Routed width and material contract

The PhysicalDesign source owns each routed segment's positive `widthDBU` and
positive integer `unitsPerMicron`. Native extraction admits these integers only
when they are exactly representable by the Double numerical backend, then
converts the actual width to micrometers. An absent width is unqualified and
throws `insufficientTopology`; nonpositive or unrepresentable width/units throw
`malformedTopology`. Profile geometry never supplies a missing route width.
Segment identity, net, endpoints and layer remain bound to the source.

Version 2 of `ElectricalTopologyExtractionProfile.LayerRule` declares a uniform
sheet material through `sheetResistanceOhmsPerSquare` and `thicknessMicron`.
Both are explicit finite positive characterization inputs. With no PEX
resistance for the net, the native law is `R = Rsheet * centerlineLength / W`,
using the same micrometer unit for length and actual width. The cross-section
`W * thickness` must be finite and positive. Unsupported width or material
semantics fail rather than infer geometry, process defaults or coefficients.
The old ambiguous profile width and resistance-per-length fields are removed;
old profiles have no compatibility conversion and require explicit migration.
Caller-owned profile artifacts retain the material law and its input identity;
PDK identity/rule-limit binding does not qualify the sheet coefficients.

When canonical PEX supplies net resistance, that measured input remains the
resistance authority under the existing length allocation; it is not scaled by
the sheet model or route width. The actual route width still determines EM
cross-section. Native PI solves the retained resistor topology, computes IR
drop from solved node voltages, and computes `J = I / (W * thickness)` from
solved segment current. Extraction and PI do not claim electromagnetic or
foundry qualification from this uniform-sheet model.

```text
Verified PhysicalDesign width + units -> actual segment W
Verified profile v2 sheet material -> R = Rsheet * L / W (without PEX R)
Canonical PEX R ---------------------> retained R (when present)
Retained R -> native network solve -> IR, I -> J using actual W * thickness
```

`ExtractionTests` owns source JSON width preservation, direct extractor width
admission, independent one-resistor R/IR/J values for two actual widths,
unknown/invalid width rejection, material/schema boundaries, PEX resistance
preservation, exact artifact loading and pre-execution aggregate cancellation.
The numerical fixture is explicitly synthetic, not a process qualification
corpus. Existing engine and evidence suites verify the affected public
composition. Xcircuite owns host fixture/profile migration and final retained
stage integration; PhysicalDesign owns source geometry qualification.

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
