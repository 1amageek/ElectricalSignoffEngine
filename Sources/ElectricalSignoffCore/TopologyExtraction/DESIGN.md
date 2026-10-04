# TopologyExtraction

## Purpose and Scope

Convert a verified canonical source bundle into electrical topology, preserving
routed physical endpoint identity and characterized resistances. The parent is
[ElectricalSignoffCore](../DESIGN.md); this component has no children.

## Responsibilities and Boundaries

The component owns `ElectricalTopologyExtracting`, the native implementation,
source bundle/profile values and the per-extraction physical node builder.
Artifact reading and digest verification are upstream adapters; PI solving,
host layout conversion, layer/contact qualification and release are other owners.

## Related Designs

| Design | Relationship | Contract Used | Summary | Cautions |
|---|---|---|---|---|
| [Core](../DESIGN.md) | parent | typed topology validation | publication boundary | positive wire self-edges fail |
| [Package](../../../DESIGN.md) | used by | native axis composition | retained network is analyzed directly | input qualification is not inferred |
| [PhysicalDesignEngine](../../../../PhysicalDesignEngine/DESIGN.md) | depends on | integer DBU snapshot endpoints and widths | geometry authority | shared DBU is explicit connectivity |

## Architecture

```text
Verified PhysicalDesignSnapshot (integer DBU) + schema 3 profile + process rules
    -> per-run node key (netID, xDBU, yDBU)
    -> retained segment endpoints / R / width / thickness
    -> topology validator -> native PI solve -> IR / current density
```

## Contracts and Invariants

Physical node identity uses the source integer DBU coordinates and net ID.
Different integer coordinates remain different nodes, including separations
smaller than 0.5 micrometers. Equal coordinates on different nets stay separate.
Route endpoints and vias reuse only an exact key. Physical pins are registered
before routes and retain their declared node IDs; gate terminal and load bindings
use those pin IDs. Existing route fallback IDs remain reproducible at new keys.

Multiple different declared pin IDs at the same net/DBU key require alias
semantics absent from the current topology IR. Such inputs fail with typed
`insufficientTopology`, rather than dropping one identity or leaving an isolated
alias node. Supporting them requires a value-owned alias contract and behavior
proof. This profile does not infer cross-layer/device connectivity.

`ElectricalTopologyExtractionProfile` schema 3 removes the proximity-tolerance
field and initializer parameter. Decode checks schema before other fields and
rejects schema 1/2; a schema 3 document containing the obsolete
`connectivityToleranceMicron` key is also a typed failure. No near-node policy is
silently ignored. Topology/result schema versions are independently unchanged.

Actual routed positive `widthDBU` and positive exactly representable
`unitsPerMicron` remain geometry authority. Missing width fails; profile material
does not supply width. The explicit sheet law is
`R = sheetResistanceOhmsPerSquare * centerlineLength / actualWidth`; EM uses
`actualWidth * thicknessMicron`. Canonical PEX net resistance, when present,
remains the authority under the existing route-length allocation. Finite positive
resistance and geometry are required before publication. These numerical laws do
not imply foundry or electromagnetic qualification.

## Runtime Flows

Validate profile/process inputs, register declared pins, resolve each actual route
endpoint by exact DBU key, retain vias and gate bindings, resolve explicit
source/load rules, then validate the complete topology. No partial topology is
published after a typed failure. Source artifact decoding invokes the same
profile admission as direct construction/extraction. The upstream source loader
propagates domain schema/policy errors unchanged, preserving structured
diagnostics; ordinary decoding errors remain malformed-source failures.

## State, Ownership, and Lifecycle

The node dictionaries are local value-owned mutable state of one synchronous
`extract` call. They do not escape or share mutations across calls/targets. Exact
dictionary lookup replaces all-points nearest-distance scans. Storage remains
proportional to retained pins/endpoints/vias; this change introduces no arbitrary
resource ceilings or wall-time guarantee.

## Failure, Concurrency, and Constraints

Unsupported profile schemas/obsolete fields, unrepresentable geometry and
unsupported coincident pin identities throw typed errors. Different extraction
calls share no mutable node state. Numeric micrometer values are derived output;
they never determine DBU node equality. A positive segment cannot be a self-edge.

## Verification and Change Impact

[ExtractionTests](../../../Tests/ElectricalSignoffEngineTests/ExtractionTests.swift)
uses short adjacent series segments to distinguish exact DBU identity from
proximity collapse and checks independent sum-R/static/dynamic IR through the
actual native solver. It also checks obsolete schema/key decode rejection,
coincident-pin admission, positive-self-edge validation and existing source
width/PEX/artifact behavior. The package targets run once after focused proof.
Xcircuite owns selected native DEF-source integration after exact commit adoption.
