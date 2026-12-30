# Runtime verification architecture

VialCheck asks two questions about a compiled WebAssembly (WASM) module
and any supported intermediate representation supplied with it.

1. For the supplied test cases, do the evaluators and runtimes agree
   with each other and with the expected behavior?
2. For every input or execution allowed by the specification, does the
   program satisfy the required property?

Differential tests answer the first question. A proof checked by the Lean
kernel can answer the second within a declared model. Talos connects these
activities because its interpreter and its proofs use the same definitions
of WASM execution.

This contributor guide describes the target architecture. The
[frontend contract](#supporting-multiple-languages) explains how to add
a language. The [trust boundaries](#trust-boundaries) identify the
assumptions to document when you add a proof path. The examples include
research results and planned capabilities.

## From a build to a report

The project controls its build. The VialCheck verification engine takes
precompiled artifacts as its only input from the build. It accepts a
standalone WASM module or a standard, versioned artifact manifest. A
standalone module can come from any language that targets the supported
WASM profile.

### Artifact export and provenance

The Blood frontend uses a separate exporter. For each build
profile, it captures the checked Blood intermediate representation (BIR)
and the final WASM module from the **same compiler invocation**. It records
type and effect metadata, their source and the evidence that links
the artifacts to that invocation. Its work ends when it writes the
manifest and the associated files.

```mermaid
flowchart TD
    Build["Project build with the Blood compiler"] --> Export["Separate Blood exporter"]
    Export --> Pair["Checked BIR and final WASM"]
    Export --> Data["Types, effects and build evidence"]
    Pair --> Manifest["Versioned artifact manifest"]
    Data --> Manifest
    Other["Other language exporter"] -.-> Manifest
    Manifest --> Check["VialCheck validates artifacts and provenance"]
    Direct["Standalone WASM"] --> Check
    Check --> BIR["BIR backend when checked BIR is available"]
    Check --> WASM["WASM backend for the supplied module"]
```

The manifest identifies each artifact by kind, location and digest. It
records the compiler revision, build options, profile and invocation
identifier. It links to the capture evidence. The engine checks the
digests and the evidence that binds both artifacts to the same build.
A shared identifier alone cannot establish that link. If the evidence
is insufficient, the report marks the link as unverified. An independent
WASM check can still describe the supplied module.

The manifest can describe additional intermediate representations.
For example, a future Rust MIR or LLVM IR backend could use the same
scenario and reporting interfaces. Each new representation needs its
own decoder, evaluator and, for proofs, formal semantics. The shared
WASM backend remains available without a language-specific exporter.

### Two verification paths

VialCheck selects the checks that the artifacts and their evidence
support. The diagram shows a Blood project with both artifacts. Each
backend executes the same ordered scenarios independently. Dashed arrows
show optional comparisons.

```mermaid
flowchart TD
    BIR["Checked BIR"] --> Eval["BIR evaluator"]
    WASM["Final WASM module"] --> WT["Wasmtime"]
    WASM --> EN["Endive"]
    WASM -.-> BW["Bloody Wasm"]
    WASM --> WAT["Validate and convert to WAT"]
    WAT --> Talos["Talos semantics in Lean"]
    Spec["Approved Lean 4 specification"] --> Oracle["Executable Lean reference"]

    Eval --> Compare["Compare results, states and effects at each step"]
    WT --> Compare
    EN --> Compare
    BW -.-> Compare
    Talos -.-> Compare
    Oracle --> Compare
    External["External reference or test expectations"] -.-> Compare

    BIR --> BModel["BIR semantics in Lean"]
    BModel --> BProof["BIR proof"]
    Spec --> BProof
    Spec --> WProof["WASM proof"]
    Talos --> WProof
    BProof --> Kernel["Lean kernel checks each proof"]
    WProof --> Kernel
    Kernel --> Report["Verification report"]
    Compare --> Report
```

The BIR evaluator runs the captured representation independently of the
WASM runtimes. Wasmtime and Endive receive identical module bytes. Talos
uses a textual representation derived from those bytes. The engine aligns
observations by scenario and step. It keeps build profiles separate and
reports each selected reference independently. A standalone WASM run
has no BIR result.

### BIR support and proof scope

The reference protocol exercises rollback, suspension and restart.
The initial BIR and WASM proofs establish budget conservation and
monotonic spending on a projection of the protocol state. They assume
an initial budget of 10. Identify the projection and assumptions in the
report for each artifact.

For other applications, an executable Lean reference can supply expected
observations. Each formal claim requires a separate kernel check.

The BIR backend must support calls between functions, structures,
enumerations, control flow, state and memory operations, typed effects
and replay within the documented profile. The profile lists compatible
compiler revisions and supported operations. The backend identifies an
unsupported operation and reports which check it prevented. A WASM result
cannot fill a gap in the BIR trace.

For the reference case, the two proofs use the same property and the
same approved Lean specification revision. Each proof relates one
artifact to that specification under explicit assumptions. The pair
leaves compiler correctness and equivalence of all observable traces
open. Keep the BIR semantics separate from the reference application's
state and invariants so that other projects can use the same semantics.

## Supporting multiple languages

VialCheck uses a versioned frontend contract. A frontend connects a
language toolchain to the verification engine. Blood is the first
frontend. The Rust path below describes the planned integration.

An application can use the same approved Lean specification across
languages. Each frontend must explain how its own intermediate
representation (IR) implements that specification. Keep the semantics
of each IR separate. The common interfaces describe artifacts, scenarios,
observations, proof obligations and evidence.

```mermaid
flowchart TD
    CLI["VialCheck CLI"] --> Manager["Frontend selection and capability checks"]
    Manager --> Blood["Blood frontend and compiler"]
    Manager -.-> Rust["Rust frontend with Cargo and rustc"]
    Manager -.-> Other["Additional frontend and toolchain"]
    Blood --> BP["BIR and Blood WASM"]
    Rust --> RP["MIR and Rust WASM"]
    Other --> OP["Language IR and WASM"]
    BP --> Gate["Validate each build manifest and its evidence"]
    RP --> Gate
    OP --> Gate
    Gate --> IR["Select the semantics for this IR"]
    IR --> B["BIR model in Lean"]
    IR -.-> R["MIR model in Lean, possibly from Anneal"]
    IR -.-> O["Other language model in Lean"]
    Gate --> W["Select the final WASM for this build"]
    Direct["Standalone WASM"] --> W
    W --> Engines["Wasmtime and Endive"]
    W --> Talos["WASM model in Lean via Talos"]
    B --> Proofs["Check each target against the approved property"]
    R --> Proofs
    O --> Proofs
    Talos --> Proofs
    Spec["Approved Lean specification"] --> Proofs
    Proofs --> Kernel["Lean kernel"]
    Kernel --> Report["Report by build, artifact and property"]
    Engines --> Report
    Kernel --> Bundle["Proof bundle with artifacts and assumptions"]
```

### Responsibilities of a frontend

| Shared by the engine | Supplied by each frontend |
| --- | --- |
| CLI, project settings and toolchain selection | Project detection, compiler compatibility and build commands |
| Manifest format and provenance checks | Capture of IR, WASM and evidence of their common origin |
| Scenario format, comparison rules and diagnostics | Mapping of values, state, effects, errors and source locations |
| WASM runtimes and WASM proof infrastructure | IR decoder, evaluator and formal semantics for the supported operations |
| Proof status, cache, reports and proof bundles | Proof obligations, dependencies, assumptions and correspondence with the specification |

Keep project intent in `vialcheck.toml`. Record the actual build in the
artifact manifest. The CLI can use existing artifacts, invoke a project
build command or select a native frontend. All three paths use the same
artifact checks. A standalone WASM module can use the shared WASM path.

The Blood frontend can use an isolated instrumented toolchain. Detect
the installed compiler's capabilities first. As upstream interfaces
become available, qualify them against the same tests and retire the
corresponding patches.

### Choose a toolchain integration

Use the first approach that supplies the evidence the requested checks
require. Evaluate these options in order.

1. Use a documented compiler interface, such as `rustc --emit=mir`.
2. Use a compiler API or plugin, such as `rustc_driver` callbacks.
3. Evaluate an existing exporter, such as the MIR capture in Anneal.
4. Instrument an isolated compiler build, as in the Blood prototype.
5. Maintain a compiler fork only if the other options are insufficient.

Record the integration method, compiler revision, target, flags, build
profile, IR stage and scope of captured dependencies. Identify the steps
that the reviewer must trust. For an instrumented compiler, compare its
WASM with the original compiler's output on the qualification suite.
Repeat the comparison after each toolchain change. Report its scope.

### Describe and test capabilities

These proposed levels describe the intended coverage of a frontend.
Report the actual checks and gaps for each artifact separately. For
example, a frontend can support dual proofs while a specific program
uses an operation outside the supported profile.

| Level | Capability | Evidence to look for |
| --- | --- | --- |
| L0 | WASM execution | A supported standalone module validates and runs. |
| L1 | Behavioral comparison | Runtimes and references consume shared scenarios. Replay reproduces a divergence. |
| L2 | Compiler integration | The manifest binds the IR and final WASM to the same build. |
| L3 | Formal IR verification | The kernel checks a property on the IR model under stated assumptions. |
| L4 | Dual verification | Separate IR and WASM proofs refer to the same approved property and specification revision. |

In Phase 2, test the versioned contract with Blood and a minimal test
frontend independent of Blood. Exercise toolchain discovery, capability
reporting, standalone WASM and manifest validation. Replace the WASM
with a valid module from a different build. The engine must reject the
claimed pairing. Disable IR support and check that the report identifies
the missing capability while preserving independent WASM results.

### Early Rust and MIR feasibility study

Start this study in parallel with the Phase 2 migration. Reserve the full
Rust frontend and its qualification for Phase 4.

1. Use a small Rust library configured as a `cdylib` with a WASM export.
   Try to obtain the mid-level intermediate representation (MIR) and
   the final WASM in the same compiler invocation. For example, run
   `cargo rustc --target wasm32-unknown-unknown --release --lib -- --emit=mir,link`.
2. Record the compiler invocation and both artifact digests. Check which
   crates the capture covers. [Cargo](https://doc.rust-lang.org/cargo/commands/cargo-rustc.html)
   passes these extra arguments to the final invocation. Record how the
   proof handles calls into dependencies.
3. Compare the [compiler output](https://doc.rust-lang.org/rustc/command-line-arguments.html#--emit-specifies-the-types-of-output-files-to-generate)
   with structured capture via [compiler callbacks](https://rustc-dev-guide.rust-lang.org/rustc-driver/intro.html).
   The [text format of MIR](https://rustc-dev-guide.rust-lang.org/mir/index.html)
   can change. Check that the selected representation retains the types,
   operations and target layout needed for the property.
4. Evaluate [Anneal](https://github.com/google/anneal) for MIR capture,
   Lean semantics and proof obligations. Check support for the chosen
   compiler, WASM target and build evidence. Earlier work tested a Lean
   arithmetic tactic. The MIR integration requires a separate evaluation.
5. Produce a VialCheck manifest. Run the same WASM bytes in Wasmtime and
   Endive. Try to reuse an approved Lean property from the Blood example.
   Record the mappings, unsupported operations and unresolved obligations.

### Example of a port from Blood to Rust

Use the same scenarios and the same approved specification revision for
both implementations. When an original program is available, retain its
observations as an additional behavioral reference.

```mermaid
flowchart LR
    Cases["Shared scenarios"] --> Original["Original program, if available"]
    Cases --> Blood["Blood implementation"]
    Cases --> Rust["Rust implementation"]
    Original --> Compare["Compare observed traces"]
    Blood --> Compare
    Rust --> Compare
    Blood --> BIR["BIR proof"]
    Blood --> BW["Blood WASM proof"]
    Rust --> MIR["MIR proof"]
    Rust --> RW["Rust WASM proof"]
    Spec["Same approved Lean property"] --> BIR
    Spec --> BW
    Spec --> MIR
    Spec --> RW
```

For example, check that rollback preserves a charge of 3 from a budget of
10. Compare the remaining budget, the request identifiers and the order
of effects. Keep four proof verdicts, one for each artifact. Two programs
can both preserve the remaining budget of 7 and emit effects in different
orders. Full trace equivalence needs a separate proof.

## Runtime roles

| Engine | Role |
| --- | --- |
| [Wasmtime](https://github.com/bytecodealliance/wasmtime) | First-class WASM runtime for project tests and replay. |
| [Endive](https://github.com/bytecodealliance/endive) | First-class WASM runtime on the JVM. |
| [Bloody Wasm](https://github.com/evacchi/bloody-wasm) | Candidate for an optional independent interpreter written in Blood. |
| [Talos](https://github.com/cajal-technologies/talos) | WASM semantics in Lean 4 for proofs and optional execution checks. |

First-class support means that Wasmtime and Endive have equal standing
in configuration, test selection, diagnostics, replay and regression
coverage. If they disagree, the report preserves both observations.
The order of the runtimes gives neither result priority.

## Typed effects and replay

A program can return the expected state and still write the wrong value to
storage. VialCheck must compare the ordered effects at each step as well
as the state and result. The same trace format applies to Blood programs,
other WASM modules and external reference programs.

### Where to observe an effect

In the [reference Blood revision](https://github.com/anomalyco/blood/blob/73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd/README.md#replace-a-service-in-a-test),
`needs` declares the services a function requires. A `provide` block selects
implementations of these services. For example, an application can declare
its dependencies as follows (Blood pseudocode).

```blood
fn process(event: Event) -> State
    needs { Clock, Storage, Notification } {
    // Application logic
}
```

The service types describe the operations available to the program. An
execution trace shows which operations the program requested, with which
arguments and in which order. A deterministic state machine can also
return an ordered list of requests and receive replies as later events.
An adapter maps either form to the same trace. If a provider executes a
request from that list, the adapter links the reply to the original
request and counts the request once.

```mermaid
flowchart TD
    App["Blood application"] --> Services["Typed services"]
    Services --> Live["Live provider"]
    Services --> Record["Recording provider"]
    Services --> Sim["Simulation provider"]
    Services --> Replay["Replay provider"]
    Live --> World["External systems"]
    Record --> Live
    Record --> Trace["Recorded requests and replies"]
    Trace --> Replay
    Fixtures["Test inputs and virtual environment"] --> Sim
    Sim --> Observed["Ordered observations per execution"]
    Replay --> Observed
    Explicit["Explicit requests and reply events"] --> Observed
    Other["External reference adapter"] --> Observed
    Observed --> Compare["Compare each step with the selected references"]
    Compare --> Report["First divergence and effect coverage"]
```

| Provider | Behavior |
| --- | --- |
| Live | Calls the external system. |
| Recording | Records each request and the result or error from the live provider. |
| Simulation | Supplies controlled responses, such as a virtual clock or an in-memory store. |
| Replay | Checks each request before it supplies the recorded response. It never calls the live provider. |
| Fault injection | Simulates a failure, a timeout or an unavailable service at a selected step. |

These are proposed provider roles. Blood resolves service calls at compile
time. To use the same production WASM bytes for capture and replay, prefer
a provider that calls a host import. Wasmtime and Endive can then bind
that import to the selected behavior. A provider compiled into the module
can leave no corresponding import to intercept.

### What replay checks

The replay engine must support explicit simulated effects, a deterministic
virtual environment and full record and replay of the declared effects.
For example, a recording can contain this synchronous interaction.

```json
{
  "sequence": 3,
  "service": "Storage",
  "operation": "write",
  "arguments": {
    "key": "remaining_budget",
    "value": 42
  },
  "result": { "status": "success" }
}
```

1. Give each execution its own position in the same recording. For an
   asynchronous operation, record the request and reply as separate
   events. Preserve the request identifier, branch and delivery order.
2. Check the next request's position, service, operation and arguments
   before returning a result or error. Use exact structural equality by
   default. Report every alternative comparison rule and its version.
3. If the program writes `43` instead of `42`, report the first difference
   at `arguments.value` and withhold the recorded success. Detect extra
   and reordered requests. Check for missing requests at the end of the
   trace, even when the final state matches.
4. When a rollback reconstructs a prefix, use the recorded replies without
   repeating external actions. Keep the original branch in the history.

### How effects enter the proof

The Lean specification can represent requests as typed values. This
example shows the request side of a small protocol.

```lean
inductive Effect where
  | readClock
  | readStorage (key : String)
  | writeStorage (key : String) (value : Nat)
  | notify (message : String)
```

The specification defines which replies the environment can supply and
which sequences of requests the program may emit. For example, a rejected
request must produce no write, a duplicate reply must produce no second
notification, and a rollback must preserve the cumulative budget limit.
The BIR and WASM proofs must relate their concrete observations to this
protocol. The approved Lean specification is the authority for formal
certification. Generated declarations require review and approval.

### Effect integration and coverage

| Stage | Required capability |
| --- | --- |
| A. Manual providers | Supply a common recording and replay protocol that project authors can implement for their services. |
| B. Blood integration | Use supported service declarations to generate typed schemas, serializers, simulation, recording and replay providers, comparison contracts and draft Lean declarations. |
| C. Coverage analysis | Relate declared operations to checked BIR and the final WASM. Identify where each operation is observable and where an execution could bypass observation. |

To test observability, compile a small service call with a host import
and a second variant with an internal provider. For each variant and build
profile, capture the checked BIR and WASM together. Trace the operation
from its declaration through the BIR to the final module. Replay the same
module in Wasmtime and Endive. Change an argument and reverse two requests
in separate controls. Check that the report detects each visible change
and identifies any operation that the adapter cannot observe.

For each operation and artifact digest, report **covered** when the
evidence establishes observation at the declared boundary, **excluded**
when the contract explicitly omits it, or **unverified** when the evidence
is insufficient. Record the supporting evidence or the reason for the
gap. Keep these classifications separate from the operations exercised
by a particular test. A proof about a build with a test provider applies
to a different production build only if a proof connects the two for
the property in question.

### Effect coverage profiles

Use the **Regression** profile by default. The coverage profile applies
independently of the compiler build profile. An observed divergence
always gives `FAIL`, even if another required effect is unverified.
Keep both findings in the report.

If the observed results agree but a required effect is unverified,
apply the selected profile.

| Coverage profile | Result |
| --- | --- |
| Development | Allow the test to pass with a warning that identifies the gap. |
| Regression (default) | Return `INCONCLUSIVE` for the affected comparison. |
| Certification | Block certification of the affected property. |

For example, if the final state matches but a storage write can bypass
the recorder, the default result is `INCONCLUSIVE`. If the recorder
observes a write of `43` where the contract requires `42`, the result
is `FAIL` in every profile.

List the selected profile and each explicit exclusion in the report.
Include the version of the rule that defines each exclusion. A profile
cannot extend certification beyond the properties and assumptions of
the kernel-checked proofs for the approved Lean specification.

## Why Talos matters

Talos defines how WASM instructions change the program state. We can
execute these definitions on concrete inputs or use them in a Lean theorem
about a particular compiled function. The application specification states
what that function must do. Talos supplies the meaning of the instructions
that implement it.

Talos also provides tools for reasoning from a required result back to
the conditions that guarantee it. This technique is called *weakest
precondition calculus*. It helps a proof author handle branches, loops
and calls in smaller steps. A proof author must still relate the module's
arguments, memory, results and effects to the application specification.
The Lean kernel checks the resulting proof.

### Example of a budget check

The reference function accepts two unsigned 32-bit integers, `available`
and `cost`. It returns a remaining budget and an outcome. The sample WASM
export packs the remaining budget into bits 0–31 of an `i64` and the success
flag into bit 32.

| Available | Cost | Expected remaining | Expected outcome |
| ---: | ---: | ---: | --- |
| 10 | 3 | 7 | Success |
| 10 | 0 | 10 | Success |
| 10 | 11 | 10 | Rejected |

The last two rows show why the comparator must check both fields.
A runtime that incorrectly accepts the third request can still return
the expected remaining budget.

A test run gives evidence for the cases it executes. The corresponding
proof goal for the WASM model covers all 2⁶⁴ pairs of inputs under the
declared assumptions.

- If `cost ≤ available`, the call succeeds, subtraction cannot underflow,
  and `remaining + cost = available` in natural numbers.
- If `cost > available`, the call returns `Rejected` and preserves
  `available` as the remaining budget.

The proof must also account for execution failures under the stated
conditions. A claim about successful returns alone can leave a trap or
an execution that never returns outside its scope.

## What the rollback proofs trust

The trusted computing base (TCB) depends on the claim. For the reference
build, both proofs cover the same property. With an initial budget of 10,
the remaining budget plus all accepted charges equals 10, and cumulative
spending cannot decrease on rollback. Each proof covers a projection of
well-formed, reachable states with 32-bit budget values.

Read the diagram from top to bottom. **Orange** marks trusted components
or manual mappings. **Purple** marks the approved statement and its
premises. **Blue** marks checks on this build. **Green** marks conclusions
that the Lean kernel accepted. The kernel itself is part of the TCB.

```mermaid
flowchart TD
    Capture["Trusted build capture and compiler identity"]
    Pair["Check BIR and WASM hashes and common build records"]
    Capture --> Pair
    Pair --> BDecode["Trusted linked BIR decoder"]
    Pair --> WDecode["Trusted wasm-tools conversion and Talos decoder"]
    BDecode --> BCheck["Check ledger fields and charge operations"]
    WDecode --> WCheck["Check WAT digest and decoded rollback instructions"]
    BCheck --> BMap["Manual BIR mapping to ledger and history"]
    WCheck --> WMap["Manual WASM branch and memory mapping"]
    BMap --> Kernel["Trusted Lean kernel"]
    WMap --> Kernel
    Spec["Approved Lean property and model assumptions"] --> Kernel
    Kernel --> BSafe["Budget safety on projected BIR steps"]
    Kernel --> WSafe["Budget safety on projected WASM steps"]
    BSafe --> Report["Trusted certifier links results to artifacts"]
    WSafe --> Report

    classDef trusted fill:#FFE0B2,stroke:#9A4700,color:#402000
    classDef premise fill:#EDE0FF,stroke:#7040A0,color:#311451
    classDef check fill:#DCEEFF,stroke:#24649C,color:#0B3154
    classDef proved fill:#D7F5DF,stroke:#247144,color:#103D24
    class Capture,BDecode,WDecode,BMap,WMap,Kernel,Report trusted
    class Spec premise
    class Pair,BCheck,WCheck check
    class BSafe,WSafe proved
```

### How to audit a claim

- **Build origin.** The validator recomputes both artifact digests.
  It relies on the capture record for the compiler identity. A claim
  about the Blood source also requires evidence that compilation
  preserves the relevant behavior. The two artifact proofs leave this
  question open.
- **BIR.** The layout check examines the recorded operands and fields.
  The proof relies on the mapping from concrete operations to accepted
  charges. For example, only a tag-0 record adds a charge. A rollback
  copies that history and can append a zero-cost cancellation record.
- **WASM.** The reference module has no imports. The model assumes valid
  memory and paths without traps. The checks locate the decoded rollback
  branch for tag 7 and exclude the reply branch for tag 4. The mapping
  still relies on the interpretation of the ledger at byte offsets 96
  and 100 and how the branch copies the charge history.
- **Proof and report.** Check the approved specification digest, the
  theorem statement, its premises and the axioms it uses. The proof
  scripts allow `propext`, `Classical.choice` and `Quot.sound`. The
  certifier and its scripts must select the correct inputs and report
  the kernel results faithfully. Wasmtime and Endive supply separate
  observations for the cases they execute.

### Reducing trust in Phase 2

For each certified property, list its assumptions and trusted components,
including indirect dependencies. Require independent checks on both the
BIR and WASM paths within the supported profile. Include negative controls
that change an operand or select the wrong branch. Record which check
detects each change and which mappings still require trust.

Start the translation validation study with the mapping from BIR operations
to the Lean model. Have the translator emit a certificate for one captured
artifact. Check it against the original operations and the generated model.
For example, reverse the debit operands and require the checker to reject
the certificate. Evaluate the same approach for WASM. Remove a translation
step from the TCB only for claims covered by a verified checker and its
premises. A general proof of translator correctness is a later goal.

## Reading a verification report

The proposed workflow supports three levels of evidence.

| Level | Question | Evidence |
| --- | --- | --- |
| Differential testing | Which executions disagree on a supplied case? | Per-runtime observations, expected values when supplied, and a reproducible case. |
| Semantic validation | What does the executable model predict for that case? | Talos execution of the decoded module and comparison with the executable Lean reference when available. |
| Formal verification | Does the property hold throughout the declared scope? | Separate kernel-checked proofs for the BIR and WASM models, with the specification revision and assumptions. |

If all runtimes return the same wrong answer, a comparison between them
alone cannot reveal the error. An expected result or an independent
reference can expose it. If two runtimes disagree and no expected result
is available, the report can still identify and reproduce the divergence.

For each divergence, retain the input, case identifier, artifact digest,
build profile, runtime versions, expected result if available, and each
observed result. For effects, include the
[coverage assessment](#effect-integration-and-coverage), the
[coverage profile](#effect-coverage-profiles) and the first mismatched
request or reply, if any. Record a trap, a resource limit, an unsupported
operation or a missing observation separately from an application outcome
such as `Rejected`. Keep test coverage and proof status visible independently.

### Use BIR to investigate a divergence

Suppose the approved executable reference expects a remaining budget of
7 after rollback. The table shows possible observations for the same
step. Each row gives a starting point for investigation.

| Lean | BIR | Wasmtime | Endive | What to check first |
| ---: | ---: | ---: | ---: | --- |
| 7 | 7 | 7 | 7 | The observed values agree. Check the effects and the rest of the trace. |
| 7 | 10 | 10 | 10 | Inspect the application logic and the transformations that produced the BIR. |
| 7 | 7 | 10 | 10 | Inspect WASM generation, optimization and how both adapters decode the result. |
| 7 | 7 | 7 | 10 | Inspect the Endive adapter and runtime configuration. |
| 7 | 10 | 7 | 7 | Inspect the BIR decoder, evaluator and mapping to the application state. |

Use deterministic, versioned rules for these suggestions. Show the
observations that triggered each rule. A pattern can suggest several
causes, including an error in the reference or an adapter. Keep the
observations separate from the diagnosis.

## Specification extraction under study

This integration is under study. The existing verification paths can
run without an extractor.

The artifact exporter captures the program that the project built. A
specification extractor would read tests, contracts or external proofs
to recover the behavior their authors expect. The output determines
where it enters the verification process.

| Source | Proposed integration | Review boundary |
| --- | --- | --- |
| D1. Unit test or generated example | Send the concrete inputs and expected observations to the scenario runner. | The result applies to that execution. |
| D2. Property-based test or contract | Present a candidate Lean statement alongside the source assertion, input domain and assumptions. | Only a human-approved specification revision can define a new proof obligation for certification. |
| D3. External proof or certificate | Reconstruct a Lean proof for the corresponding approved obligation. | The Lean kernel must accept the proof. Report the assumptions and the link to the target artifact. |

### D2 feasibility study

Apply both approaches to the same Blood property-based tests.

- **A. Source analysis.** Read the test syntax to recover generators,
  preconditions and assertions. Link each part of the proposed Lean
  statement to the source expression that supports it.
- **B. Compiler analysis.** Inspect the compiler's internal representations,
  including checked BIR, for types, operations and control flow. Record
  which source constraints remain visible and which the compiler transforms
  or removes. Identify any data the Blood exporter can supply.

Compare semantic fidelity, implementation complexity and reuse potential.
Record any step that requires human interpretation. Approach C, inference
with a large language model, remains a topic for a later phase.

**Negative control.** Suppose a Blood property-based test generates budgets
from 0 to 10 and costs from 0 to the available budget. It checks that rollback
preserves the deduction. A candidate property would state that for every
pair **in that domain**, the remaining budget after rollback equals the
initial budget minus the cost. The example with budget 10 and cost 3
also gives a D1 scenario with expected result 7.

Check each candidate against two inputs that the test excludes. A budget
of 11 with cost 3 tests the upper bound. A budget of 10 with cost 11
tests the relation between the two inputs. Flag any candidate that
admits either pair. If an approach cannot recover a constraint, record
the gap. The reviewer can propose a wider domain separately. The study
leaves the approved specification unchanged.

## Trust boundaries

The initial Talos adapter reads WebAssembly Text Format (WAT). The
replay procedure checks the module digest, validates the binary with
`wasm-tools`, prints WAT and passes the text to the Talos decoder.
Exhausting the execution step limit leaves the result unresolved.

The link from a proof to a distributed binary depends on the capture
process, the conversion to WAT, the decoder, and the mapping of concrete
values to the specification. It also depends on the model of initial
memory, imports and host effects. A report must identify these assumptions
for each property. A theorem about the Talos model alone gives no proof
that a particular runtime implements every WASM instruction correctly.

The [reference Talos revision](https://github.com/cajal-technologies/talos/tree/33d92eb2ce0c90786dfc58ee9e590e3c74079024)
uses Lean 4.36.0. The original reference used Lean 4.35.0. Record the
versions for each proof path. Document the instructions the decoder
supports and each manual mapping from the module to the Lean model.
Use the pinned external Talos checkout for replay. Review the exact
integration and its distribution terms before shipping Talos components.
