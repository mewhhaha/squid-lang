import {
  captureCompletion,
  type ProjectCompletionOptions,
  type ProjectCompletionResult,
  readCompletion,
} from "./editor_completion.ts";
export type {
  ProjectCompletionItem,
  ProjectCompletionOptions,
  ProjectCompletionResult,
} from "./editor_completion.ts";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import {
  type DispatchExplanation,
  readDispatchExplanation,
  readTypedHole,
  type TypedHoleDiagnostic,
} from "./type_diagnostics.ts";
import {
  type AssetBuildStats,
  type AssetDependency,
  type AssetImports,
  captureAssetImports,
  type CompiledAsset,
  withAssetImports,
} from "./assets.ts";

import {
  captureNativeAssets,
  type NativeAssetOptions,
  readNativeAssetReply,
} from "./native_assets.ts";
export type {
  NativeAssetImport,
  NativeAssetKind,
  NativeAssetOptions,
} from "./native_assets.ts";

export const maxFrameBytes = 64 * 1024 * 1024;
const maxMetadataBytes = 16 * 1024 * 1024;
type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
export type ProjectStats = { [key: string]: Json };
export type ProjectBuildStats = ProjectStats & {
  frontend: ProjectStats;
  sourceBytes: number;
  /** Modules with fresh Core for this build and modules reused from a session or bundle. */
  freshModules: number;
  cachedModules: number;
  /** Distinct source acquisitions (including overlays) and prior syntax trees copied this build. */
  sourceLoad?: { sourceReads: number; reusedSyntaxModules: number };
  emittedFunctions: number;
  sparksVectorized?: number;
  sparksScalarFallback?: number;
  /** Phase clocks; empty unless `profileBackend` was set. */
  phaseProfile: ProjectStats;
};
export interface ProjectSourceLocation {
  filename: string;
  start: number;
  end: number;
  offset_encoding: "utf8_bytes";
}
export interface ProjectDiagnosticContext extends ProjectSourceLocation {
  kind: "callee" | "argument" | "left_operand" | "right_operand";
}
export interface ProjectDiagnosticBlame {
  kind: "moved" | "borrowed" | "aliased" | "parameter" | "";
  start: number;
  end: number;
  subjectStart: number;
  subjectEnd: number;
  holderStart: number;
  holderEnd: number;
}
export interface ProjectDiagnostic {
  filename: string;
  stage: string;
  code: string;
  start: number;
  end: number;
  message: string;
  offset_encoding: "utf8_bytes";
  utf16?: { start: number; end: number } | null;
  /** Present for @hole on compiler versions publishing semantic snapshots. */
  hole?: TypedHoleDiagnostic;
  /** Present when dispatch failed: the candidates it considered and why. */
  explanation?: DispatchExplanation;
  /** Original callee location for a caller-dependent specialization failure. */
  related?: ProjectSourceLocation | null;
  /** Source expressions involved in a type, effect, or dispatch mismatch. */
  contexts?: ProjectDiagnosticContext[];
  /** Secondary blame span (move site, borrow holder, or borrowed parameter). */
  blame?: ProjectDiagnosticBlame;
  origins?: Array<
    ProjectSourceLocation & {
      kind: "quote" | "generator" | "splice" | "invocation";
    }
  >;
  details?: unknown;
}
export type ProjectBuildResult =
  | {
    success: true;
    revision: number;
    bytes: Uint8Array<ArrayBuffer>;
    stats: ProjectBuildStats;
    /** Content snapshots addressed by the guest's nominal asset handles. */
    assets?: readonly CompiledAsset[];
    assetStats?: AssetBuildStats;
    assetDependencies?: readonly AssetDependency[];
  }
  | {
    success: false;
    revision: number;
    diagnostics: ProjectDiagnostic[];
  };
export interface StorageBudgets {
  temporaryBytes?: number;
  growerBytes?: number;
  persistentBytes?: number;
  transportBytes?: number;
  ownerCapacity?: number;
}
export interface ProjectCompilerOptions {
  executable: string | URL;
  entry: string | URL;
  prelude?: string | URL | null;
  stdRoot?: string | URL | null;
  imports?: Readonly<Record<string, string | URL>>;
  dependencies?: string | URL | null;
  /** Collect phase clocks and allocation counts for each build. */
  profileBackend?: boolean;
  /** Stream bounded phase, module and region progress records over stderr. */
  profileTrace?: boolean;
  /** Accepted for Pen settings; the direct backend lays out fixed regions. */
  storage?: Readonly<StorageBudgets>;
  /** Lowers modules on 1..16 workers; default stays serial. */
  semanticWorkers?: number;
  /** Independent frontend module workers (1..16). Omit for the compiler default. */
  frontendWorkers?: number;
  /** Process-local inference limit, included in compiler identity. */
  inferenceBudget?: number;
  /** Keep runtime bounds checks for indexed accesses without a static proof. */
  runtimeIndexChecks?: boolean;
  /** Opt-in Wasm 3.0 relaxed FMA (f32x4.relaxed_madd / relaxed_nmadd). */
  relaxedSimd?: boolean;
  /** Opt-in Wasm 3.0 tail calls (return_call) for non-self tail calls. */
  tailCalls?: boolean;
  /** Shorthand enabling both relaxedSimd and tailCalls. */
  wasm3?: boolean;
  /** Emit first-class `test "..."` declarations and the `squid:tests` custom section. */
  testMode?: boolean;
  /** Configurable stack budget in MiB (1..1024; default 128). */
  stackMb?: number;
  /** Configurable heap budget in MiB (1..1024; default 128). */
  heapMb?: number;
  /** Configurable host transport budget in MiB (1..1024; default 2). */
  transportMb?: number;
  startupTimeoutMs?: number;
  expectedCompilerIdentity?: string;
  assets?: AssetImports;
  /** Parse captured external inputs directly in the native compiler. */
  nativeAssets?: NativeAssetOptions;
}
export interface ProjectCompiler {
  readonly pid: number;
  readonly compilerIdentity: string;
  /** Bounded diagnostic progress; remains available after dispose/cancellation. */
  readonly profileProgress?: ProjectProfileProgress;
  build(options?: ProjectBuildOptions): Promise<ProjectBuildResult>;
  complete(
    options: ProjectCompletionOptions,
  ): Promise<ProjectCompletionResult>;
  close(): Promise<void>;
  dispose(): Promise<void>;
}
export type ProjectProfileEvent =
  | {
    kind: "begin";
    build: number;
    space: ProjectProfileSpace;
    id: number;
    thread: number;
    stage: string;
    unit: number;
    start: number;
    end: number;
    at_us: number;
  }
  | {
    kind: "end";
    build: number;
    space: ProjectProfileSpace;
    id: number;
    thread: number;
    stage: string;
    unit: number;
    start: number;
    end: number;
    at_us: number;
    us: number;
    cpu_us: number | null;
    input_items: number;
    output_items: number;
  }
  | {
    kind: "module";
    build: number;
    space: ProjectProfileSpace;
    unit: number;
    filename: string;
    bytes: number;
  }
  | {
    kind: "phases";
    build: number;
    space: ProjectProfileSpace;
    active: string;
    phase_us: readonly number[];
    at_us: number;
  }
  | {
    kind: "detail";
    build: number;
    space: ProjectProfileSpace;
    thread: number;
    stage: string;
    unit: number;
    start: number;
    end: number;
    items: number;
    at_us: number;
  };
export interface ProjectProfileProgress {
  readonly events: readonly ProjectProfileEvent[];
  readonly modules: readonly {
    space: ProjectProfileSpace;
    unit: number;
    filename: string;
    bytes: number;
  }[];
  readonly phases: Extract<ProjectProfileEvent, { kind: "phases" }> | null;
  readonly activeRegions: readonly Extract<
    ProjectProfileEvent,
    { kind: "begin" }
  >[];
  readonly slowRegions: readonly Extract<
    ProjectProfileEvent,
    { kind: "end" }
  >[];
  /** Inclusive completed check.module totals; parallel module spans may overlap. */
  readonly moduleTimings: readonly ProjectModuleTiming[];
  readonly activeDropped: number;
  readonly dropped: number;
}
export interface ProjectModuleTiming {
  readonly space: ProjectProfileSpace;
  readonly unit: number;
  readonly calls: number;
  readonly us: number;
  /** Null once any completed record lacked a thread CPU clock. */
  readonly cpuUs: number | null;
  readonly cpuAvailable: boolean;
}
export type ProjectProfileSpace = "source" | "core";
export interface ProjectBuildOptions {
  signal?: AbortSignal;
  /** Complete overrides for this build. Missing keys read disk; null hides a file.
   * Paths may name new virtual files. Contents are copied before queueing. */
  sources?: Readonly<Record<string, string | null>>;
  /** External file overrides for configured parsers, relative to the entry. */
  assetSources?: Readonly<
    Record<string, string | Uint8Array<ArrayBuffer> | null>
  >;
}
export class ProjectProtocolError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ProjectProtocolError";
  }
}
function record(value: unknown, label: string): Record<string, unknown> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    throw new ProjectProtocolError(`${label} must be an object`);
  }
  return value as Record<string, unknown>;
}
function keys(
  value: Record<string, unknown>,
  allowed: readonly string[],
  label: string,
) {
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) {
      throw new TypeError(`Unsupported ${label} option/field: ${key}`);
    }
  }
}
function natural(value: unknown, label: string): number {
  if (!Number.isSafeInteger(value) || (value as number) < 0) {
    throw new ProjectProtocolError(`Invalid ${label}`);
  }
  return value as number;
}
function path(value: unknown, label: string): string {
  const text = value instanceof URL
    ? fileURLToPath(new URL(value.href))
    : value;
  if (
    typeof text !== "string" || !text.length || text.includes("\0") ||
    !text.isWellFormed()
  ) throw new TypeError(`${label} must be a nonempty path`);
  return resolve(text);
}
function stats(value: unknown, label: string): ProjectStats {
  const object = record(value, label);
  const inspect = (item: unknown): void => {
    if (Array.isArray(item)) {
      for (const child of item) inspect(child);
      return;
    }
    if (item && typeof item === "object") {
      for (const [key, child] of Object.entries(item)) {
        if (key === "const_steps" || key === "remaining_steps") {
          throw new ProjectProtocolError(
            "Source fuel is unsupported by the project protocol",
          );
        }
        inspect(child);
      }
    }
  };
  inspect(object);
  return object as ProjectStats;
}
function buildStats(value: unknown): ProjectBuildStats {
  const object = stats(value, "stats");
  for (
    const field of [
      "sourceBytes",
      "freshModules",
      "cachedModules",
      "emittedFunctions",
    ]
  ) {
    natural(object[field], `stats ${field}`);
  }
  for (const field of ["frontend", "phaseProfile"]) {
    stats(object[field], `stats ${field}`);
  }
  if (object.sourceLoad !== undefined) {
    const load = stats(object.sourceLoad, "stats sourceLoad");
    natural(load.sourceReads, "sourceLoad sourceReads");
    natural(load.reusedSyntaxModules, "sourceLoad reusedSyntaxModules");
  }
  return object as ProjectBuildStats;
}
function diagnostic(value: unknown): ProjectDiagnostic {
  const object = record(value, "diagnostic");
  for (const name of ["filename", "stage", "code", "message"]) {
    if (typeof object[name] !== "string") {
      throw new ProjectProtocolError(`Invalid diagnostic ${name}`);
    }
  }
  const start = natural(object.start, "diagnostic start");
  const end = natural(object.end, "diagnostic end");
  if (start > end || object.offset_encoding !== "utf8_bytes") {
    throw new ProjectProtocolError("Invalid diagnostic offsets");
  }
  if (object.utf16 != null) {
    const utf16 = record(object.utf16, "UTF-16 offsets");
    if (
      natural(utf16.start, "UTF-16 start") > natural(utf16.end, "UTF-16 end")
    ) throw new ProjectProtocolError("Invalid UTF-16 range");
  }
  if (object.related != null) {
    const location = record(object.related, "related location");
    const filename = location.filename;
    if (
      typeof filename !== "string" || !filename.length ||
      filename.includes("\0") || !filename.isWellFormed()
    ) throw new ProjectProtocolError("Invalid related filename");
    const start = natural(location.start, "related start");
    const end = natural(location.end, "related end");
    if (start > end || location.offset_encoding !== "utf8_bytes") {
      throw new ProjectProtocolError("Invalid related offsets");
    }
    object.related = { filename, start, end, offset_encoding: "utf8_bytes" };
  }
  if (object.origins !== undefined) {
    if (!Array.isArray(object.origins) || object.origins.length > 8) {
      throw new ProjectProtocolError("Invalid generated origins");
    }
    object.origins = object.origins.map((item) => {
      const location = record(item, "generated origin");
      const kind = location.kind;
      if (
        typeof kind !== "string" ||
        !["quote", "generator", "splice", "invocation"].includes(kind)
      ) {
        throw new ProjectProtocolError("Invalid generated origin kind");
      }
      const filename = location.filename;
      if (
        typeof filename !== "string" || !filename.length ||
        filename.includes("\0") || !filename.isWellFormed()
      ) {
        throw new ProjectProtocolError("Invalid generated origin filename");
      }
      const start = natural(location.start, "generated origin start");
      const end = natural(location.end, "generated origin end");
      if (start > end || location.offset_encoding !== "utf8_bytes") {
        throw new ProjectProtocolError("Invalid generated origin offsets");
      }
      return { kind, filename, start, end, offset_encoding: "utf8_bytes" };
    });
  }
  // These convenience fields are derived only from the validated wire payload.
  delete object.hole;
  delete object.explanation;
  delete object.contexts;
  delete object.blame;
  if (object.code === "typed_hole" && object.details != null) {
    try {
      object.hole = readTypedHole(record(object.details, "hole details").hole);
    } catch {
      throw new ProjectProtocolError("Invalid typed-hole diagnostic");
    }
  }
  if (
    object.details != null && typeof object.details === "object" &&
    "explanation" in object.details
  ) {
    try {
      object.explanation = readDispatchExplanation(
        (object.details as Record<string, unknown>).explanation,
      );
    } catch {
      throw new ProjectProtocolError("Invalid dispatch explanation");
    }
  }
  if (
    object.details != null && typeof object.details === "object" &&
    "contexts" in object.details
  ) {
    const contexts = (object.details as Record<string, unknown>).contexts;
    if (!Array.isArray(contexts) || contexts.length > 2) {
      throw new ProjectProtocolError("Invalid diagnostic contexts");
    }
    object.contexts = contexts.map((item) => {
      const context = record(item, "diagnostic context");
      const kind = context.kind;
      if (
        kind !== "callee" && kind !== "argument" &&
        kind !== "left_operand" && kind !== "right_operand"
      ) throw new ProjectProtocolError("Invalid diagnostic context kind");
      const start = natural(
        context.span && record(context.span, "context span").start,
        "context start",
      );
      const end = natural(
        context.span && record(context.span, "context span").end,
        "context end",
      );
      if (start > end) {
        throw new ProjectProtocolError("Invalid diagnostic context offsets");
      }
      return {
        kind,
        filename: object.filename,
        start,
        end,
        offset_encoding: "utf8_bytes",
      };
    });
  }
  if (
    object.details != null && typeof object.details === "object" &&
    ("origin_kind" in object.details || "subject_end" in object.details)
  ) {
    const d = object.details as Record<string, unknown>;
    const kind = typeof d.origin_kind === "string" ? d.origin_kind : "";
    if (
      kind === "" || kind === "moved" || kind === "borrowed" ||
      kind === "aliased" || kind === "parameter"
    ) {
      const originStart = natural(d.origin_start ?? 0, "blame origin start");
      const originEnd = natural(d.origin_end ?? 0, "blame origin end");
      const subjectStart = natural(
        d.subject_start ?? 0,
        "blame subject start",
      );
      const subjectEnd = natural(d.subject_end ?? 0, "blame subject end");
      const holderStart = natural(d.holder_start ?? 0, "blame holder start");
      const holderEnd = natural(d.holder_end ?? 0, "blame holder end");
      if (
        originStart <= originEnd && subjectStart <= subjectEnd &&
        holderStart <= holderEnd
      ) {
        object.blame = {
          kind,
          start: originStart,
          end: originEnd,
          subjectStart,
          subjectEnd,
          holderStart,
          holderEnd,
        };
      }
    }
  }
  return object as unknown as ProjectDiagnostic;
}
function abortError(): DOMException {
  return new DOMException("Project build aborted", "AbortError");
}
interface Job {
  cancelled: boolean;
  active: boolean;
  reject(error: unknown): void;
  cleanup(): void;
}
interface Frame {
  metadata: Record<string, unknown>;
  payload: Uint8Array<ArrayBuffer>;
}

class ProjectProcess implements ProjectCompiler {
  readonly #child: Deno.ChildProcess;
  readonly #reader: ReadableStreamDefaultReader<Uint8Array<ArrayBuffer>>;
  readonly #writer: WritableStreamDefaultWriter<Uint8Array<ArrayBuffer>>;
  readonly #status: Promise<Deno.CommandStatus>;
  readonly #stderrDone: Promise<void>;
  readonly #jobs = new Set<Job>();
  #stderr = "";
  #profilePartial = "";
  #profileDiscarding = false;
  #profileEvents: ProjectProfileEvent[] = [];
  #profileBuildId: number | null = null;
  #profileActive = new Map<
    number,
    Extract<ProjectProfileEvent, { kind: "begin" }>
  >();
  #profileSlow: Extract<ProjectProfileEvent, { kind: "end" }>[] = [];
  #profileModuleTimings = new Map<string, ProjectModuleTiming>();
  #profileActiveDropped = 0;
  #profileModules = new Map<
    string,
    {
      space: ProjectProfileSpace;
      unit: number;
      filename: string;
      bytes: number;
    }
  >();
  #profilePhases: Extract<ProjectProfileEvent, { kind: "phases" }> | null =
    null;
  #profileDropped = 0;
  #buffer = new Uint8Array(0);
  #position = 0;
  #queue: Promise<void> = Promise.resolve();
  #terminal: Error | undefined;
  #accepting = true;
  #stopping: Promise<void> | undefined;
  #closing: Promise<void> | undefined;
  #identity = "";
  #sourceOverlays = false;
  #editorCompletion = false;
  #nativeAssets = false;
  #entry = "";
  #epoch = "";
  #revision = 0;
  #nextId = 1;
  #exit: Deno.CommandStatus | undefined;

  constructor(
    executable: string,
    semanticWorkers?: number,
    inferenceBudget?: number,
    frontendWorkers?: number,
    relaxedSimd?: boolean,
    tailCalls?: boolean,
    wasm3?: boolean,
    testMode?: boolean,
    stackMb?: number,
    heapMb?: number,
    transportMb?: number,
    runtimeIndexChecks?: boolean,
  ) {
    const args = ["serve-project"];
    if (runtimeIndexChecks) args.push("--runtime-index-checks");
    if (frontendWorkers !== undefined) {
      args.push("--frontend-workers", String(frontendWorkers));
    }
    if (semanticWorkers !== undefined) {
      args.push("--semantic-workers", String(semanticWorkers));
    }
    if (inferenceBudget !== undefined) {
      args.push("--inference-budget", String(inferenceBudget));
    }
    if (wasm3) {
      args.push("--wasm3");
    } else {
      if (relaxedSimd) args.push("--relaxed-simd");
      if (tailCalls) args.push("--tail-calls");
    }
    if (testMode) args.push("--test");
    if (stackMb !== undefined) args.push("--stack-mb", String(stackMb));
    if (heapMb !== undefined) args.push("--heap-mb", String(heapMb));
    if (transportMb !== undefined) {
      args.push("--transport-mb", String(transportMb));
    }
    this.#child = new Deno.Command(executable, {
      args,
      clearEnv: true,
      stdin: "piped",
      stdout: "piped",
      stderr: "piped",
    }).spawn();
    this.#reader = this.#child.stdout.getReader();
    this.#writer = this.#child.stdin.getWriter();
    this.#status = this.#child.status.then((status) => {
      this.#exit = status;
      return status;
    });
    this.#stderrDone = this.#collectStderr();
  }
  get pid() {
    return this.#child.pid;
  }
  get compilerIdentity() {
    return this.#identity;
  }
  get profileProgress(): ProjectProfileProgress {
    return {
      events: this.#profileEvents.map((event) =>
        event.kind === "phases"
          ? { ...event, phase_us: [...event.phase_us] }
          : { ...event }
      ),
      modules: [...this.#profileModules.values()].map((module) => ({
        ...module,
      })),
      phases: this.#profilePhases && {
        ...this.#profilePhases,
        phase_us: [...this.#profilePhases.phase_us],
      },
      activeRegions: [...this.#profileActive.values()].map((event) => ({
        ...event,
      })),
      slowRegions: this.#profileSlow.map((event) => ({ ...event })),
      moduleTimings: [...this.#profileModuleTimings.values()].map((item) => ({
        ...item,
      })),
      activeDropped: this.#profileActiveDropped,
      dropped: this.#profileDropped,
    };
  }
  #profileLine(line: string) {
    if (!line.startsWith("SQUID_PROFILE ")) return;
    let value: unknown;
    try {
      value = JSON.parse(line.slice("SQUID_PROFILE ".length));
    } catch {
      return;
    }
    if (!value || typeof value !== "object" || Array.isArray(value)) return;
    const item = value as Record<string, unknown>;
    const integer = (key: string) =>
      Number.isSafeInteger(item[key]) &&
      (item[key] as number) >= 0;
    const string = (key: string) => typeof item[key] === "string";
    if (
      !integer("build") || item.build !== this.#profileBuildId ||
      (item.space !== "source" && item.space !== "core")
    ) return;
    const space = item.space as ProjectProfileSpace;
    let event: ProjectProfileEvent | undefined;
    if (
      (item.kind === "begin" || item.kind === "end") && integer("id") &&
      integer("thread") && string("stage") &&
      (item.stage as string).length <= 128 && integer("unit") &&
      integer("start") && integer("end") && integer("at_us")
    ) {
      if (item.kind === "begin") {
        event = {
          kind: "begin",
          build: item.build as number,
          space,
          id: item.id as number,
          thread: item.thread as number,
          stage: item.stage as string,
          unit: item.unit as number,
          start: item.start as number,
          end: item.end as number,
          at_us: item.at_us as number,
        };
      } else if (
        integer("us") && integer("input_items") && integer("output_items") &&
        (item.cpu_us === null || integer("cpu_us"))
      ) {
        event = {
          kind: "end",
          build: item.build as number,
          space,
          id: item.id as number,
          thread: item.thread as number,
          stage: item.stage as string,
          unit: item.unit as number,
          start: item.start as number,
          end: item.end as number,
          at_us: item.at_us as number,
          us: item.us as number,
          cpu_us: item.cpu_us as number | null,
          input_items: item.input_items as number,
          output_items: item.output_items as number,
        };
      }
    } else if (
      item.kind === "module" && integer("unit") && string("filename") &&
      (item.filename as string).length <= 4096 &&
      integer("bytes")
    ) {
      const module = {
        space,
        unit: item.unit as number,
        filename: item.filename as string,
        bytes: item.bytes as number,
      };
      const moduleKey = `${space}:${module.unit}`;
      const previous = this.#profileModules.get(moduleKey);
      if (module.bytes === 0 && previous?.filename === module.filename) {
        module.bytes = previous.bytes;
      }
      this.#profileModules.set(moduleKey, module);
      if (this.#profileModules.size > 4096) {
        const oldest = this.#profileModules.keys().next().value;
        if (oldest !== undefined) this.#profileModules.delete(oldest);
        this.#profileDropped++;
      }
      event = { kind: "module", build: item.build as number, ...module };
    } else if (
      item.kind === "phases" && string("active") &&
      (item.active as string).length <= 32 && integer("at_us") &&
      Array.isArray(item.phase_us) && item.phase_us.length === 11 &&
      item.phase_us.every((entry) => Number.isSafeInteger(entry) && entry >= 0)
    ) {
      event = {
        kind: "phases",
        build: item.build as number,
        space,
        active: item.active as string,
        phase_us: [...item.phase_us] as number[],
        at_us: item.at_us as number,
      };
      this.#profilePhases = event;
    } else if (
      item.kind === "detail" && integer("thread") && string("stage") &&
      (item.stage as string).length <= 128 &&
      integer("unit") && integer("start") && integer("end") &&
      integer("items") && integer("at_us")
    ) {
      event = {
        kind: "detail",
        build: item.build as number,
        space,
        thread: item.thread as number,
        stage: item.stage as string,
        unit: item.unit as number,
        start: item.start as number,
        end: item.end as number,
        items: item.items as number,
        at_us: item.at_us as number,
      };
    }
    if (!event) return;
    if (event.kind === "begin") {
      this.#profileActive.set(event.id, event);
      if (this.#profileActive.size > 256) {
        const oldest = this.#profileActive.keys().next().value;
        if (oldest !== undefined) this.#profileActive.delete(oldest);
        this.#profileActiveDropped++;
      }
    } else if (event.kind === "end") {
      this.#profileActive.delete(event.id);
      this.#profileSlow.push(event);
      this.#profileSlow.sort((a, b) => b.us - a.us);
      if (this.#profileSlow.length > 32) this.#profileSlow.length = 32;
      if (event.stage === "check.module") {
        const moduleKey = `${event.space}:${event.unit}`;
        const previous = this.#profileModuleTimings.get(moduleKey);
        let cpuUs: number | null = event.cpu_us;
        let cpuAvailable = event.cpu_us !== null;
        if (previous) {
          if (previous.cpuAvailable && event.cpu_us !== null) {
            cpuUs = previous.cpuUs! + event.cpu_us;
          } else {
            cpuAvailable = false;
            cpuUs = null;
          }
        }
        this.#profileModuleTimings.set(moduleKey, {
          space: event.space,
          unit: event.unit,
          calls: (previous?.calls ?? 0) + 1,
          us: (previous?.us ?? 0) + event.us,
          cpuUs,
          cpuAvailable,
        });
        if (this.#profileModuleTimings.size > 4096) {
          const oldest = this.#profileModuleTimings.keys().next().value;
          if (oldest !== undefined) {
            this.#profileModuleTimings.delete(oldest);
            this.#profileDropped++;
          }
        }
      }
    }
    this.#profileEvents.push(event);
    if (this.#profileEvents.length > 256) {
      this.#profileEvents.shift();
      this.#profileDropped++;
    }
  }
  #consumeProfileText(text: string, final = false) {
    let start = 0;
    while (start < text.length) {
      const newline = text.indexOf("\n", start);
      const end = newline < 0 ? text.length : newline;
      const fragment = text.slice(start, end);
      if (!this.#profileDiscarding) {
        if (this.#profilePartial.length + fragment.length > 65_536) {
          if (
            this.#profilePartial.startsWith("SQUID_PROFILE ") ||
            (!this.#profilePartial && fragment.startsWith("SQUID_PROFILE "))
          ) {
            this.#profileDropped++;
          }
          this.#profilePartial = "";
          this.#profileDiscarding = newline < 0;
        } else {
          this.#profilePartial += fragment;
          if (newline >= 0) this.#profileLine(this.#profilePartial);
        }
      }
      if (newline < 0) {
        start = text.length;
      } else {
        this.#profilePartial = "";
        this.#profileDiscarding = false;
        start = newline + 1;
      }
    }
    if (final && !this.#profileDiscarding && this.#profilePartial) {
      this.#profileLine(this.#profilePartial);
      this.#profilePartial = "";
    }
  }
  async #collectStderr() {
    const decoder = new TextDecoder();
    try {
      for await (const bytes of this.#child.stderr) {
        const text = decoder.decode(bytes, { stream: true });
        this.#consumeProfileText(text);
        this.#stderr = (this.#stderr + text).slice(-65_536);
      }
    } finally {
      const text = decoder.decode();
      this.#consumeProfileText(text, true);
      this.#stderr = (this.#stderr + text).slice(-65_536);
    }
  }
  #failure(error: unknown): Error {
    const text = error instanceof Error ? error.message : String(error);
    return new Error(
      `Project compiler${
        this.#exit ? ` (exit ${this.#exit.code})` : ""
      }: ${text}${this.#stderr ? `\n${this.#stderr.trimEnd()}` : ""}`,
      { cause: error },
    );
  }
  async #readExact(length: number): Promise<Uint8Array<ArrayBuffer>> {
    const result = new Uint8Array(length);
    let written = 0;
    while (written < length) {
      if (this.#position === this.#buffer.length) {
        const next = await this.#reader.read();
        if (next.done) {
          throw new ProjectProtocolError(
            "Unexpected EOF or truncated response frame",
          );
        }
        this.#buffer = next.value;
        this.#position = 0;
      }
      const count = Math.min(
        length - written,
        this.#buffer.length - this.#position,
      );
      result.set(
        this.#buffer.subarray(this.#position, this.#position + count),
        written,
      );
      written += count;
      this.#position += count;
    }
    return result;
  }
  async #readFrame(): Promise<Frame> {
    const header = await this.#readExact(8);
    const view = new DataView(header.buffer);
    const metadataLength = view.getUint32(0, true),
      payloadLength = view.getUint32(4, true);
    if (
      !metadataLength || metadataLength > maxMetadataBytes ||
      8 + metadataLength + payloadLength > maxFrameBytes
    ) {
      throw new ProjectProtocolError(
        "Response frame exceeds metadata/64 MiB limits",
      );
    }
    const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true })
      .decode(await this.#readExact(metadataLength));
    const metadata = record(JSON.parse(text), "response metadata");
    return { metadata, payload: await this.#readExact(payloadLength) };
  }
  #id(): number {
    if (this.#nextId > 0xffff_ffff) {
      throw new ProjectProtocolError("Request ID space exhausted");
    }
    return this.#nextId++;
  }
  async #exchange(
    metadata: Record<string, unknown>,
    payload: readonly Uint8Array<ArrayBuffer>[] = [],
  ): Promise<Frame> {
    const bytes = new TextEncoder().encode(JSON.stringify(metadata));
    const payloadLength = payload.reduce(
      (length, part) => length + part.length,
      0,
    );
    if (
      bytes.length > maxMetadataBytes ||
      bytes.length + payloadLength + 8 > maxFrameBytes
    ) {
      throw new RangeError("Request metadata exceeds protocol limit");
    }
    const header = new Uint8Array(8);
    new DataView(header.buffer).setUint32(0, bytes.length, true);
    new DataView(header.buffer).setUint32(4, payloadLength, true);
    await this.#writer.write(header);
    await this.#writer.write(bytes);
    for (const part of payload) await this.#writer.write(part);
    const frame = await this.#readFrame();
    if (
      frame.metadata.kind !== metadata.kind || frame.metadata.id !== metadata.id
    ) {
      throw new ProjectProtocolError(
        "Response operation or request ID mismatch",
      );
    }
    return frame;
  }
  async initialize(
    open: Record<string, unknown>,
    timeout: number,
    expectedIdentity?: string,
  ) {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      await Promise.race([
        (async () => {
          const greeting = await this.#readFrame(), hello = greeting.metadata;
          if (
            greeting.payload.length || hello.kind !== "hello" ||
            hello.protocol !== "squid-project" || hello.version !== 1 ||
            hello.maxFrameBytes !== maxFrameBytes ||
            typeof hello.compilerIdentity !== "string" ||
            !/^[0-9a-f]{64}$/.test(hello.compilerIdentity)
          ) throw new ProjectProtocolError("Project hello mismatch");
          const capabilities = hello.capabilities;
          if (
            !Array.isArray(capabilities) ||
            !["project-build", "utf8_bytes", "abort-disposes-process"].every(
              (capability) => capabilities.includes(capability),
            )
          ) {
            throw new ProjectProtocolError(
              "Unsupported project capabilities",
            );
          }
          if (
            expectedIdentity && hello.compilerIdentity !== expectedIdentity
          ) throw new ProjectProtocolError("Compiler identity mismatch");
          this.#identity = hello.compilerIdentity;
          this.#sourceOverlays = capabilities.includes("source-overlays");
          this.#editorCompletion = capabilities.includes(
            "editor-completion-v1",
          );
          this.#nativeAssets = open.nativeAssets !== undefined;
          this.#entry = open.entry as string;
          if (
            this.#nativeAssets && !capabilities.includes("native-assets-v1")
          ) {
            throw new ProjectProtocolError(
              "Compiler does not support native assets",
            );
          }
          const response = await this.#exchange({
            kind: "open",
            id: this.#id(),
            version: 1,
            ...open,
          });
          if (
            response.payload.length ||
            typeof response.metadata.epoch !== "string" ||
            !response.metadata.epoch.length || response.metadata.revision !== 0
          ) {
            throw new ProjectProtocolError(
              "Invalid project open acknowledgement",
            );
          }
          this.#epoch = response.metadata.epoch;
        })(),
        new Promise<never>((_, reject) => {
          timer = setTimeout(
            () => reject(new Error("Project startup timed out")),
            timeout,
          );
        }),
      ]);
    } catch (error) {
      await this.dispose();
      throw this.#failure(error);
    } finally {
      clearTimeout(timer);
    }
  }
  #break(error: Error, cancelActive: boolean): void {
    this.#terminal ??= error;
    this.#accepting = false;
    for (const job of this.#jobs) {
      if (cancelActive || !job.active) {
        job.cancelled = true;
        job.reject(error);
        job.cleanup();
      }
    }
  }
  #shutdown(kill: boolean): Promise<void> {
    if (this.#stopping) return this.#stopping;
    return this.#stopping = (async () => {
      let timer: ReturnType<typeof setTimeout> | undefined;
      const stop = () => {
        if (!this.#exit) {
          try {
            this.#child.kill("SIGKILL");
          } catch (error) {
            // Deno can observe exit before our status callback runs. Its
            // ChildProcess then rejects kill with TypeError instead of ESRCH.
            const terminated = error instanceof TypeError &&
              /^Child process has already terminated\.?$/.test(error.message);
            if (!(error instanceof Deno.errors.NotFound) && !terminated) {
              throw error;
            }
          }
        }
      };
      if (kill) stop();
      else timer = setTimeout(stop, 1000);
      try {
        await Promise.allSettled([this.#writer.abort(), this.#reader.cancel()]);
        await this.#status;
        await this.#stderrDone;
      } finally {
        clearTimeout(timer);
        this.#writer.releaseLock();
        this.#reader.releaseLock();
      }
    })();
  }
  build(
    options: ProjectBuildOptions = {},
  ): Promise<ProjectBuildResult> {
    type Range = {
      path: string;
      start: number;
      length: number;
      deleted: boolean;
    };
    const sources: Range[] = [];
    const assetSources: Range[] = [];
    const payload: Uint8Array<ArrayBuffer>[] = [];
    try {
      keys(record(options, "build options"), [
        "signal",
        "sources",
        "assetSources",
      ], "build");
      if (options.assetSources !== undefined && !this.#nativeAssets) {
        throw new TypeError(
          "assetSources requires a native asset session or parser wrapper",
        );
      }
      let start = 0;
      const capture = (value: unknown, ranges: Range[], rawAssets: boolean) => {
        if (value === undefined) return;
        const entries = Object.entries(record(value, "source overlays"));
        if (entries.length > 4096) {
          throw new RangeError("Too many source files");
        }
        if (!rawAssets && entries.length && !this.#sourceOverlays) {
          throw new TypeError("Compiler does not support source overlays");
        }
        const names = new Set<string>();
        for (const [raw, contents] of entries) {
          let name = path(raw, "source path");
          if (rawAssets) name = resolve(dirname(this.#entry), raw);
          if (names.has(name)) throw new TypeError("Duplicate source path");
          names.add(name);
          let bytes = new Uint8Array(0);
          if (contents !== null) {
            if (typeof contents === "string") {
              if (!rawAssets && !contents.isWellFormed()) {
                throw new TypeError(
                  "Source contents must be a well-formed string or null",
                );
              }
              bytes = new TextEncoder().encode(contents);
            } else if (rawAssets && contents instanceof Uint8Array) {
              bytes = new Uint8Array(contents);
            } else {
              throw new TypeError("Invalid source overlay contents");
            }
          }
          if (bytes.length > 16 * 1024 * 1024) {
            throw new RangeError("Source exceeds 16 MiB limit");
          }
          ranges.push({
            path: name,
            start,
            length: bytes.length,
            deleted: contents === null,
          });
          start += bytes.length;
          if (start + 8 > maxFrameBytes) {
            throw new RangeError("Source payload exceeds protocol limit");
          }
          if (bytes.length) payload.push(bytes);
        }
      };
      capture(options.sources, sources, false);
      capture(options.assetSources, assetSources, true);
      // Reserve maximum ID/revision spelling before queueing. Invalid input
      // cannot consume an ID or terminate the healthy process.
      const worstRequest: Record<string, unknown> = {
        kind: "build",
        id: 0xffff_ffff,
        epoch: this.#epoch,
        revision: Number.MAX_SAFE_INTEGER,
      };
      if (sources.length) worstRequest.sources = sources;
      if (assetSources.length) worstRequest.assetSources = assetSources;
      const metadata = new TextEncoder().encode(JSON.stringify(worstRequest));
      if (
        metadata.length > maxMetadataBytes ||
        metadata.length + start + 8 > maxFrameBytes
      ) {
        throw new RangeError("Source request exceeds protocol limit");
      }
    } catch (error) {
      return Promise.reject(error);
    }
    return this.#enqueue(options.signal, async (job) => {
      const id = this.#id();
      this.#profileEvents = [];
      this.#profileModules.clear();
      this.#profilePhases = null;
      this.#profileActive.clear();
      this.#profileSlow = [];
      this.#profileModuleTimings.clear();
      this.#profileActiveDropped = 0;
      this.#profileDropped = 0;
      this.#profileBuildId = id;
      // The acknowledged revision is read here, after all prior replies.
      const request: Record<string, unknown> = {
        kind: "build",
        id,
        epoch: this.#epoch,
        revision: this.#revision,
      };
      if (sources.length) request.sources = sources;
      if (assetSources.length) request.assetSources = assetSources;
      const frame = await this.#exchange(request, payload);
      const metadata = frame.metadata,
        revision = natural(metadata.revision, "revision");
      if (
        metadata.epoch !== this.#epoch ||
        typeof metadata.success !== "boolean"
      ) {
        throw new ProjectProtocolError(
          "Response epoch or success mismatch",
        );
      }
      let value: ProjectBuildResult;
      if (metadata.success) {
        let nativeReply:
          | Awaited<ReturnType<typeof readNativeAssetReply>>
          | undefined;
        let wasm = frame.payload;
        if (this.#nativeAssets) {
          try {
            nativeReply = await readNativeAssetReply(
              metadata,
              frame.payload,
              (message) => {
                throw new ProjectProtocolError(message);
              },
            );
          } catch (error) {
            if (error instanceof Error) {
              throw new ProjectProtocolError(error.message);
            }
            throw error;
          }
          wasm = nativeReply.bytes;
        } else if (
          ["wasmBytes", "assets", "assetStats", "assetDependencies"].some((
            name,
          ) => metadata[name] !== undefined)
        ) {
          throw new ProjectProtocolError(
            "Unexpected native asset response",
          );
        }
        if (
          this.#revision === Number.MAX_SAFE_INTEGER ||
          revision !== this.#revision + 1 || !wasm.length ||
          !WebAssembly.validate(wasm)
        ) {
          throw new ProjectProtocolError(
            "Invalid successful revision or Wasm payload",
          );
        }
        value = {
          success: true,
          revision,
          bytes: wasm,
          stats: buildStats(metadata.stats),
          ...nativeReply,
        };
      } else {
        if (
          revision !== this.#revision || frame.payload.length ||
          !Array.isArray(metadata.diagnostics) ||
          !metadata.diagnostics.length
        ) {
          throw new ProjectProtocolError(
            "Invalid rejected build response",
          );
        }
        value = {
          success: false,
          revision,
          diagnostics: metadata.diagnostics.map(diagnostic),
        };
      }
      if (!job.cancelled) this.#revision = revision;
      return value;
    });
  }
  #enqueue<Result>(
    signal: AbortSignal | undefined,
    operation: (job: Job) => Promise<Result>,
  ): Promise<Result> {
    if (signal !== undefined && !(signal instanceof AbortSignal)) {
      return Promise.reject(new TypeError("signal must be an AbortSignal"));
    }
    if (signal?.aborted) return Promise.reject(abortError());
    if (!this.#accepting) {
      return Promise.reject(
        this.#terminal ?? new Error("Project compiler is closing"),
      );
    }
    let job!: Job;
    return new Promise<Result>((resolve, reject) => {
      const onAbort = () => {
        job.cancelled = true;
        reject(abortError());
        job.cleanup();
        if (job.active) {
          this.#break(abortError(), true);
          void this.#shutdown(true);
        }
      };
      job = {
        cancelled: false,
        active: false,
        reject,
        cleanup: () => {
          signal?.removeEventListener("abort", onAbort);
          this.#jobs.delete(job);
        },
      };
      this.#jobs.add(job);
      signal?.addEventListener("abort", onAbort, { once: true });
      const task = this.#queue.then(async () => {
        if (job.cancelled) return;
        if (this.#terminal) {
          reject(this.#terminal);
          job.cleanup();
          return;
        }
        job.active = true;
        try {
          const value = await operation(job);
          if (!job.cancelled) resolve(value);
        } catch (error) {
          let failure = error;
          if (!(failure instanceof Error)) failure = new Error(String(failure));
          this.#break(failure as Error, false);
          await this.#shutdown(true);
          if (!job.cancelled) reject(this.#failure(error));
        } finally {
          job.active = false;
          job.cleanup();
        }
      });
      this.#queue = task.then(() => {}, () => {});
    });
  }
  complete(
    options: ProjectCompletionOptions,
  ): Promise<ProjectCompletionResult> {
    let filename: string;
    const ranges: {
      path: string;
      start: number;
      length: number;
      deleted: boolean;
    }[] = [];
    const payload: Uint8Array<ArrayBuffer>[] = [];
    const captured = new Map<string, Uint8Array<ArrayBuffer>>();
    try {
      if (!this.#editorCompletion) {
        throw new TypeError("Compiler does not support editor completion");
      }
      options = captureCompletion(
        options,
        (value) => path(value, "completion path"),
      );
      filename = options.filename as string;
      let length = 0;
      if (options.sources !== undefined) {
        const entries = Object.entries(
          record(options.sources, "completion sources"),
        );
        if (entries.length > 4096) {
          throw new RangeError("Too many source files");
        }
        const names = new Set<string>();
        for (const [raw, text] of entries) {
          const name = path(raw, "source path");
          if (names.has(name)) throw new TypeError("Duplicate source path");
          names.add(name);
          let bytes = new Uint8Array(0);
          if (text !== null) {
            if (typeof text !== "string" || !text.isWellFormed()) {
              throw new TypeError("Invalid completion source");
            }
            bytes = new TextEncoder().encode(text);
            captured.set(name, bytes);
          }
          if (bytes.length > 16 * 1024 * 1024) {
            throw new RangeError("Source exceeds 16 MiB");
          }
          ranges.push({
            path: name,
            start: length,
            length: bytes.length,
            deleted: text === null,
          });
          length += bytes.length;
          if (bytes.length) payload.push(bytes);
        }
      }
      const source = captured.get(filename);
      if (
        source &&
        (options.position > source.length ||
          (options.position < source.length &&
            (source[options.position] & 0xc0) === 0x80))
      ) throw new RangeError("Invalid captured completion position");
      const metadata = new TextEncoder().encode(
        JSON.stringify({
          kind: "complete",
          id: 0xffff_ffff,
          epoch: this.#epoch,
          revision: Number.MAX_SAFE_INTEGER,
          snapshot: options.snapshot,
          filename,
          position: options.position,
          sources: ranges,
        }),
      );
      if (
        metadata.length > maxMetadataBytes ||
        metadata.length + length + 8 > maxFrameBytes
      ) throw new RangeError("Completion request exceeds protocol limit");
    } catch (error) {
      return Promise.reject(error);
    }
    // Capture primitive fields with the buffers; caller mutation cannot steer a queued query.
    const snapshot = options.snapshot, position = options.position;
    return this.#enqueue(options.signal, async () => {
      const echo = { revision: this.#revision, snapshot, filename, position };
      const frame = await this.#exchange({
        kind: "complete",
        id: this.#id(),
        epoch: this.#epoch,
        ...echo,
        sources: ranges,
      }, payload);
      return readCompletion(
        frame.metadata,
        echo,
        this.#epoch,
        frame.payload,
        captured.get(filename),
        diagnostic,
        (message) => {
          throw new ProjectProtocolError(message);
        },
      );
    });
  }
  close(): Promise<void> {
    if (this.#closing) return this.#closing;
    if (this.#terminal) return this.dispose();
    this.#accepting = false;
    return this.#closing = this.#queue.then(async () => {
      if (this.#terminal) {
        await this.#shutdown(true);
        return;
      }
      try {
        const response = await this.#exchange({
          kind: "close",
          id: this.#id(),
          epoch: this.#epoch,
          revision: this.#revision,
        });
        if (
          response.payload.length || response.metadata.epoch !== this.#epoch ||
          response.metadata.revision !== this.#revision
        ) throw new ProjectProtocolError("Invalid close acknowledgement");
        await this.#writer.close();
        this.#terminal = new Error("Project compiler is closed");
        await this.#shutdown(false);
        if (!this.#exit?.success) {
          throw new Error("Project compiler failed during close");
        }
      } catch (error) {
        this.#break(
          error instanceof Error ? error : new Error(String(error)),
          true,
        );
        await this.#shutdown(true);
        throw this.#failure(error);
      }
    });
  }
  dispose(): Promise<void> {
    this.#break(new Error("Project compiler is disposed"), true);
    return this.#shutdown(true);
  }
}

export async function createProjectCompiler(
  options: ProjectCompilerOptions,
): Promise<ProjectCompiler> {
  const object = record(options, "compiler options");
  keys(object, [
    "executable",
    "entry",
    "prelude",
    "stdRoot",
    "imports",
    "dependencies",
    "profileBackend",
    "profileTrace",
    "storage",
    "semanticWorkers",
    "frontendWorkers",
    "inferenceBudget",
    "runtimeIndexChecks",
    "relaxedSimd",
    "tailCalls",
    "wasm3",
    "testMode",
    "stackMb",
    "heapMb",
    "transportMb",
    "startupTimeoutMs",
    "expectedCompilerIdentity",
    "assets",
    "nativeAssets",
  ], "compiler");
  if (
    options.runtimeIndexChecks !== undefined &&
    typeof options.runtimeIndexChecks !== "boolean"
  ) {
    throw new TypeError("runtimeIndexChecks must be a boolean");
  }
  const executable = path(options.executable, "executable"),
    entry = path(options.entry, "entry");
  const assets = captureAssetImports(options.assets);
  if (options.assets !== undefined && options.nativeAssets !== undefined) {
    throw new TypeError("assets and nativeAssets cannot be used together");
  }
  const nativeAssets = captureNativeAssets(options.nativeAssets, entry);
  let storage: StorageBudgets | undefined;
  if (options.storage !== undefined) {
    const input = record(options.storage, "storage budgets");
    keys(input, [
      "temporaryBytes",
      "growerBytes",
      "persistentBytes",
      "transportBytes",
      "ownerCapacity",
    ], "storage");
    storage = {};
    for (const key of Object.keys(input) as (keyof StorageBudgets)[]) {
      const value = input[key];
      if (
        typeof value !== "number" || !Number.isInteger(value) || value <= 0 ||
        value > 0xffffffff || (key !== "ownerCapacity" && value % 16 !== 0)
      ) {
        throw new RangeError(
          `storage.${key} must be a positive U32${
            key === "ownerCapacity" ? "" : " multiple of 16"
          }`,
        );
      }
      storage[key] = value;
    }
  }
  if (
    options.profileBackend !== undefined &&
    typeof options.profileBackend !== "boolean"
  ) {
    throw new TypeError("profileBackend must be a boolean");
  }
  if (
    options.profileTrace !== undefined &&
    typeof options.profileTrace !== "boolean"
  ) {
    throw new TypeError("profileTrace must be a boolean");
  }
  if (
    options.semanticWorkers !== undefined &&
    (!Number.isInteger(options.semanticWorkers) ||
      options.semanticWorkers < 1 || options.semanticWorkers > 16)
  ) {
    throw new RangeError("semanticWorkers must be an integer in 1..16");
  }
  if (
    options.frontendWorkers !== undefined &&
    (!Number.isInteger(options.frontendWorkers) ||
      options.frontendWorkers < 1 || options.frontendWorkers > 16)
  ) {
    throw new RangeError("frontendWorkers must be an integer in 1..16");
  }
  const nullablePath = (value: unknown, name: string) =>
    value == null ? null : path(value, name);
  const imports = options.imports === undefined
    ? []
    : Object.entries(record(options.imports, "imports")).map(
      ([prefix, root]) => {
        if (
          !prefix.length || !prefix.endsWith("/") || prefix.includes("\0") ||
          !prefix.isWellFormed()
        ) throw new TypeError("Import prefix must end in /");
        return { prefix, root: path(root, "import root") };
      },
    );
  const open: Record<string, unknown> = {
    entry,
    prelude: nullablePath(options.prelude, "prelude"),
    stdRoot: nullablePath(options.stdRoot, "stdRoot"),
    imports,
    dependencies: nullablePath(options.dependencies, "dependencies"),
    ...(options.profileBackend ? { profileBackend: true } : {}),
    ...(options.profileTrace ? { profileTrace: true } : {}),
    ...(storage ? { storage } : {}),
  };
  if (nativeAssets !== undefined) open.nativeAssets = nativeAssets;
  const timeout = options.startupTimeoutMs ?? 30_000;
  if (!Number.isInteger(timeout) || timeout < 1 || timeout > 300_000) {
    throw new RangeError("startupTimeoutMs must be 1..300000");
  }
  const identity = options.expectedCompilerIdentity;
  if (
    identity !== undefined &&
    (typeof identity !== "string" || !/^[0-9a-f]{64}$/.test(identity))
  ) {
    throw new TypeError(
      "expectedCompilerIdentity must be 64 lowercase hex characters",
    );
  }
  if (
    new TextEncoder().encode(
      JSON.stringify({ kind: "open", id: 1, version: 1, ...open }),
    )
      .length > maxMetadataBytes
  ) throw new RangeError("Open metadata exceeds 16 MiB");
  if (
    options.inferenceBudget !== undefined &&
    (!Number.isSafeInteger(options.inferenceBudget) ||
      options.inferenceBudget < 1)
  ) {
    throw new RangeError("inferenceBudget must be a positive safe integer");
  }
  if (
    options.stackMb !== undefined &&
    (!Number.isInteger(options.stackMb) || options.stackMb < 1 ||
      options.stackMb > 1024)
  ) {
    throw new RangeError("stackMb must be an integer in 1..1024");
  }
  if (
    options.heapMb !== undefined &&
    (!Number.isInteger(options.heapMb) || options.heapMb < 1 ||
      options.heapMb > 1024)
  ) {
    throw new RangeError("heapMb must be an integer in 1..1024");
  }
  if (
    options.transportMb !== undefined &&
    (!Number.isInteger(options.transportMb) || options.transportMb < 1 ||
      options.transportMb > 1024)
  ) {
    throw new RangeError("transportMb must be an integer in 1..1024");
  }
  if (
    (options.stackMb ?? 128) + (options.heapMb ?? 128) +
        (options.transportMb ?? 2) > 3584
  ) {
    throw new RangeError("stackMb + heapMb + transportMb must not exceed 3584");
  }
  const process = new ProjectProcess(
    executable,
    options.semanticWorkers,
    options.inferenceBudget,
    options.frontendWorkers,
    options.relaxedSimd,
    options.tailCalls,
    options.wasm3,
    options.testMode,
    options.stackMb,
    options.heapMb,
    options.transportMb,
    options.runtimeIndexChecks,
  );
  await process.initialize(open, timeout, identity);
  if (assets !== undefined) {
    try {
      return await withAssetImports(process, entry, assets);
    } catch (error) {
      await process.dispose();
      throw error;
    }
  }
  return process;
}
