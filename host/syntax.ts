import { parserSource } from "./parser_source.ts";
import {
  type CompactFrontendProgram,
  CpuFrontend,
} from "@mewhhaha/baba/runtime/webgpu";
import {
  createParser,
  type ParserInstance,
  type Token,
} from "../generated/parser/wasm/mod.ts";
import schema from "../generated/parser/wasm/cst-schema.json" with {
  type: "json",
};
import { postfixStarts } from "./postfix_syntax.ts";
import { NumericParser } from "./numeric_parser.ts";

export interface Cst {
  readonly $: "Cst";
  readonly kind: string;
  readonly field: string;
  readonly text: string;
  readonly offset: bigint;
  readonly children: readonly Cst[];
}

export interface PreparedSource {
  readonly source: string;
  readonly originalOffsets: readonly number[];
  readonly tokens: readonly Token[];
  readonly clauseMarkers: readonly number[];
}

export interface ParseRange {
  readonly start?: number;
  readonly end?: number;
  readonly tokenStart?: number;
  readonly tokenEnd?: number;
}

export interface SyntaxFrontend {
  lex(source: string): ReturnType<ParserInstance["lex"]>;
  prepare(source: string): PreparedSource;
  parsePrepared(
    prepared: PreparedSource,
    options?: ParseRange & { readonly offsetAt?: (position: number) => bigint },
  ): { root: Cst; nodeCount: bigint };
  parse(source: string): { root: Cst; nodeCount: bigint };
  dispose(): void;
}

function annotationWhere(
  tokens: readonly Token[],
  originalOffsets: readonly number[],
): number[] {
  const markers: number[] = [];
  let braces = 0;
  let annotationDepth: number | undefined;
  // A record field also has a colon. Only declaration headers and lambda
  // parameters introduce annotations that can own a where clause.
  const annotationColon = (index: number) => {
    let nested = 0;
    for (let cursor = index - 1; cursor >= 0; cursor--) {
      const text = tokens[cursor].text;
      if ([")", "]", "}"].includes(text)) {
        nested++;
        continue;
      }
      if (["(", "[", "{"].includes(text)) {
        if (nested > 0) {
          nested--;
          continue;
        }
        if (text !== "(") return false;
      }
      if (nested > 0) continue;
      if (
        text === "let" || text === "const" || text === "func" || text === "impl"
      ) return true;
      if (["\uE000", "=", "=>", "<-", ","].includes(text)) {
        return false;
      }
    }
    return false;
  };
  for (let index = 0; index < tokens.length; index++) {
    const token = tokens[index];
    const text = token.text;
    if (text === "{") braces++;
    else if (text === "}") braces--;
    if (annotationDepth !== undefined && braces < annotationDepth) {
      annotationDepth = undefined;
    }
    const isTopLevelIo = (i: number) =>
      braces === 0 && tokens[i].text === "io" &&
      (i === 0 || tokens[i - 1].text === "\uE000" ||
        tokens[i - 1].text === "private" || tokens[i - 1].text === "]") &&
      tokens[i + 1]?.text !== "const" && tokens[i + 1]?.text !== "let";
    if (
      text === "func" || isTopLevelIo(index) ||
      (text === ":" && annotationColon(index))
    ) {
      annotationDepth = braces;
    } else if (
      annotationDepth === braces &&
      ["\uE000", "=", "=>", "<-", ":="].includes(text)
    ) annotationDepth = undefined;
    else if (
      annotationDepth === braces && tokens[index + 1]?.text === "{"
    ) {
      if (text === "where") markers.push(token.span.start);
      else if (text === "wherE") {
        throw new SourceError(
          "reserved_clause_marker",
          "The spelling 'wherE' is reserved before a clause body",
          originalOffsets[token.span.start],
          originalOffsets[token.span.end],
        );
      }
    }
  }
  return markers;
}

// Layout/delimiter boundaries are only candidates. Each slice still goes
// through the complete grammar; ambiguous boundaries require a whole parse.
export function declarationRanges(prepared: PreparedSource) {
  const closers = new Map([
    ["(", ")"],
    ["[", "]"],
    ["{", "}"],
    ["\uE001", "\uE002"],
  ]);
  const closing = new Set(closers.values());
  const pending: string[] = [];
  const ranges: { start: number; end: number }[] = [];
  let start = 0;
  for (let index = 0; index < prepared.tokens.length; index++) {
    const token = prepared.tokens[index];
    const closer = closers.get(token.text);
    if (closer) pending.push(closer);
    else if (closing.has(token.text) && pending.pop() !== token.text) {
      return undefined;
    }
    if (
      token.text === "\uE000" && pending.length === 0 &&
      prepared.tokens[index + 1]?.text !== "\uE001"
    ) {
      ranges.push({ start, end: index + 1 });
      start = index + 1;
    }
  }
  return pending.length === 0 && start === prepared.tokens.length
    ? ranges
    : undefined;
}

export class SourceError extends Error {
  constructor(
    readonly code: string,
    message: string,
    readonly start: number,
    readonly end: number = start,
    readonly origin?: { readonly filename: string; readonly source: string },
  ) {
    super(message);
    this.name = "SourceError";
  }
}

const newline = "\uE000";
const indent = "\uE001";
const dedent = "\uE002";

export function layout(source: string, lexer: ParserInstance) {
  const reserved = source.search(/[\uE000-\uE002]/);
  if (reserved !== -1) {
    throw new SourceError(
      "reserved_layout",
      "Private layout markers cannot appear in source",
      reserved,
      reserved + 1,
    );
  }
  const lexed = lexer.lex(source, { preserveTrivia: true });
  const diagnostic = lexed.diagnostics[0];
  if (diagnostic) {
    throw new SourceError(
      diagnostic.code,
      diagnostic.message,
      diagnostic.span.start,
      diagnostic.span.end,
    );
  }
  const tokens: Token[] = [];
  for (let index = 0; index < lexed.tokenTape.length; index++) {
    const token = lexed.tokenTape.token(index);
    if (!token) throw new Error(`Baba omitted token ${index}`);
    if (token.channel === "main" && token.type !== "eof") {
      if (token.text === "·") {
        throw new SourceError(
          "reserved_selector_marker",
          "Use '.' for a field selector",
          token.span.start,
          token.span.end,
        );
      }
      tokens.push(token);
    }
  }
  const insertions = new Map<number, string>();
  const frames = [{ indent: 0, depth: 0 }];
  let depth = 0;
  let effectOperationsDepth = -1;
  // Searching backward for an absent CR on every LF line is quadratic.
  // Index both terminators once, including mixed-ending sources.
  const lineStarts = [0];
  for (let position = 0; position < source.length; position++) {
    const code = source.charCodeAt(position);
    if (code === 10 || code === 13) lineStarts.push(position + 1);
  }
  const lineIndent = (token: Token) => {
    let low = 0;
    let high = lineStarts.length;
    while (low + 1 < high) {
      const middle = Math.floor((low + high) / 2);
      if (lineStarts[middle] <= token.span.start) low = middle;
      else high = middle;
    }
    const lineStart = lineStarts[low];
    const leading =
      /^[ \t]*/.exec(source.slice(lineStart, token.span.start))![0];
    if (leading.includes("\t")) {
      throw new SourceError(
        "layout_tab",
        "Use spaces for indentation",
        lineStart,
        token.span.start,
      );
    }
    return leading.length;
  };
  if (tokens.length && lineIndent(tokens[0]) !== 0) {
    throw new SourceError(
      "layout_indent",
      "Top-level declarations must start at column 1",
      tokens[0].span.start,
    );
  }
  for (let index = 0; index < tokens.length; index++) {
    const token = tokens[index];
    const previous = tokens[index - 1];
    const brokenLine = previous &&
      /[\r\n]/.test(source.slice(previous.span.end, token.span.start));
    if (
      [")", "]", "}"].includes(token.text) && frames.length > 1 &&
      frames.at(-1)!.depth === depth
    ) {
      let markers = newline;
      while (frames.length > 1 && frames.at(-1)!.depth === depth) {
        frames.pop();
        markers += dedent;
        if (frames.length > 1 && frames.at(-1)!.depth === depth) {
          markers += newline;
        }
      }
      insertions.set(token.span.start, markers);
    } else if (brokenLine && depth === effectOperationsDepth) {
      // Without this boundary, a signature's type application consumes the next member name.
      if (previous.text !== ":" && previous.text !== "->") {
        insertions.set(token.span.start, newline);
      }
    } else if (brokenLine) {
      const frame = frames.at(-1)!;
      let arrowSuite = false;
      if (previous.text === "=>" && token.text !== "type") {
        let first = index - 1;
        while (
          first > 0 &&
          !/[\r\n]/.test(
            source.slice(tokens[first - 1].span.end, tokens[first].span.start),
          )
        ) first--;
        arrowSuite = !tokens.slice(first, index - 1).some((part) =>
          part.text === "forall" || part.text === "exists"
        );
      }
      const suite = previous.text === ":" || previous.text === "of" ||
        arrowSuite;
      if (suite || depth === frame.depth) {
        const width = lineIndent(token);
        if (suite) {
          if (width <= lineIndent(previous)) {
            throw new SourceError(
              "layout_suite",
              `Expected an indented suite after '${previous.text}'`,
              token.span.start,
            );
          }
          insertions.set(token.span.start, newline + indent);
          frames.push({ indent: width, depth });
        } else if (
          width > frame.indent ||
          (width === frame.indent && token.text === "|")
        ) {
          // An indented continuation extends the preceding expression. Only
          // ':', 'of', and request-clause arrows open suites. Leading | also joins pattern alternatives
          // aligned with their first row.
        } else {
          let markers = newline;
          while (width < frames.at(-1)!.indent) {
            frames.pop();
            markers += dedent + newline;
          }
          if (width !== frames.at(-1)!.indent) {
            throw new SourceError(
              "layout_dedent",
              "Dedent must match an enclosing indentation level",
              token.span.start,
            );
          }
          insertions.set(token.span.start, markers);
        }
      }
    }
    if (
      token.text === "{" && previous?.text === "=" &&
      (tokens[index - 2]?.text === "effect" ||
        tokens[index - 2]?.text === "trait") &&
      tokens[index - 3]?.text === "is"
    ) {
      effectOperationsDepth = depth + 1;
    }
    if (["(", "[", "{"].includes(token.text)) depth++;
    if ([")", "]", "}"].includes(token.text)) depth--;
    if (depth < effectOperationsDepth) effectOperationsDepth = -1;
  }
  // End a trailing line comment before inserting the synthetic final newline.
  if (tokens.length) {
    insertions.set(
      source.length,
      "\n" + newline + (dedent + newline).repeat(frames.length - 1),
    );
  }
  const originalOffsets: number[] = [];
  const parts: string[] = [];
  let previousOffset = 0;
  for (const [offset, markers] of insertions) {
    parts.push(source.slice(previousOffset, offset), markers);
    for (let position = previousOffset; position < offset; position++) {
      originalOffsets.push(position);
    }
    for (let position = 0; position < markers.length; position++) {
      originalOffsets.push(offset);
    }
    previousOffset = offset;
  }
  parts.push(source.slice(previousOffset));
  for (let position = previousOffset; position <= source.length; position++) {
    originalOffsets.push(position);
  }
  return { source: parts.join(""), originalOffsets };
}

export type SyntaxParser = Pick<CpuFrontend, "plan" | "ingest">;

function materialize(
  frontend: SyntaxParser,
  program: CompactFrontendProgram,
  source: string,
  offsetAt: (position: number) => bigint,
) {
  const ruleNames = new Map(
    frontend.plan.islands.map((island) => [island.ruleId, island.ruleName]),
  );
  const adjacent = postfixStarts(program, source);
  let count = 0;
  function node(id: number, field: string): Cst {
    count++;
    const base = id * 8;
    const kind = ruleNames.get(program.nodes[base]);
    if (!kind) throw new Error(`Unknown Baba rule ${program.nodes[base]}`);
    const start = program.nodes[base + 2];
    const edgeStart = program.nodes[base + 4];
    const edgeCount = program.nodes[base + 5];
    const children: Cst[] = [];
    for (let index = 0; index < edgeCount; index++) {
      const edge = (edgeStart + index) * 4;
      const fieldId = program.edges[edge];
      const label = fieldId < 0 ? "" : schema.fields[fieldId];
      if (label === undefined) throw new Error(`Unknown Baba field ${fieldId}`);
      const category = program.edges[edge + 2];
      const target = program.edges[edge + 3];
      let child: Cst;
      if (category === 1) child = node(target, label);
      else if (category === 0) {
        count++;
        const token = target * 4;
        const from = program.tokens[token + 1];
        const to = program.tokens[token + 2];
        const identity = program.tokens[token + 3];
        const text = source.slice(from, to);
        child = {
          $: "Cst",
          kind: schema.tokens[identity] ?? text,
          text,
          field: label,
          offset: offsetAt(from),
          children: [],
        };
      } else throw new Error(`Unknown Baba edge category ${category}`);
      children.push(child);
    }
    // One shared name island prevents contextual alternatives from expanding
    // every parent plan. Keep the public CST's ordinary identifier leaf shape.
    if (kind === "source_identifier" && children.length === 1) {
      count--;
      return { ...children[0], kind: "IDENT", field };
    }
    return {
      $: "Cst",
      kind: kind === "atom" && field === "arguments" && adjacent.has(start)
        ? "postfix_argument"
        : kind,
      field,
      text: "",
      offset: offsetAt(start),
      children,
    };
  }
  const root = node(0, "");
  return { root, nodeCount: BigInt(count + 1) };
}

let cachedParserAssets:
  | Promise<[Uint8Array<ArrayBuffer>, Uint8Array<ArrayBuffer>]>
  | undefined;

function loadParserAssets() {
  return cachedParserAssets ??= Promise.all([
    Deno.readFile(
      new URL("../generated/parser/wasm/parser.wasm", import.meta.url),
    ),
    Deno.readFile(
      new URL("../generated/parser/wasm/parser.plan", import.meta.url),
    ),
  ]);
}

export async function createFrontend(
  makeParser: (cpu: CpuFrontend) => SyntaxParser = (cpu) =>
    new NumericParser(cpu),
): Promise<SyntaxFrontend> {
  const [bytes, plan] = await loadParserAssets();
  const lexer = createParser({ bytes, plan });
  const parser = makeParser(CpuFrontend.create(plan));
  const materializeProgram = (
    program: CompactFrontendProgram,
    source: string,
    offsetAt: (position: number) => bigint,
  ) => materialize(parser, program, source, offsetAt);
  function prepare(source: string): PreparedSource {
    const prepared = layout(source, lexer);
    const lexed = lexer.lex(prepared.source);
    const tokens: Token[] = [];
    for (let index = 0; index < lexed.tokenTape.length; index++) {
      const token = lexed.tokenTape.token(index)!;
      if (token.channel === "main" && token.type !== "eof") tokens.push(token);
    }
    return {
      ...prepared,
      tokens,
      clauseMarkers: annotationWhere(tokens, prepared.originalOffsets),
    };
  }
  function compactPrepared(
    prepared: PreparedSource,
    options: ParseRange & {
      readonly offsetAt?: (position: number) => bigint;
    } = {},
  ) {
    const start = options.start ?? 0;
    const parsed = parser.ingest(parserSource(prepared, options));
    if (!parsed.ok) {
      const diagnostic = parsed.diagnostics[0];
      if (!diagnostic) throw new Error("Baba failed without a diagnostic");
      const last = prepared.originalOffsets.at(-1)!;
      throw new SourceError(
        diagnostic.code,
        diagnostic.message,
        prepared.originalOffsets[start + diagnostic.start] ?? last,
        prepared.originalOffsets[start + diagnostic.end] ?? last,
      );
    }
    return parsed.program;
  }
  function parsePrepared(
    prepared: PreparedSource,
    options: ParseRange & { readonly offsetAt?: (position: number) => bigint } =
      {},
  ) {
    const start = options.start ?? 0;
    const offsetAt = options.offsetAt ??
      ((position: number) => BigInt(prepared.originalOffsets[position]));
    const parsed = materializeProgram(
      compactPrepared(prepared, options),
      prepared.source.slice(start, options.end),
      (position) => offsetAt(start + position),
    );
    if (prepared.tokens.some((token) => token.text === "code")) {
      const pending = [parsed.root];
      while (pending.length > 0) {
        const node = pending.pop()!;
        if (node.kind === "type_application") {
          let head = node.children.find((child) => child.field === "head");
          let argument = node.children.find((child) =>
            child.field === "arguments"
          );
          while (head?.children.length === 1) head = head.children[0];
          while (argument?.children.length === 1) {
            argument = argument.children[0];
          }
          if (head?.text === "code" && argument?.kind === "type_array") {
            const closing = argument.children.at(-1)!;
            throw new SourceError(
              "GPU_FRONTEND_SYNTAX_ERROR",
              "Typed code requires a result type and an explicit effect row",
              Number(head.offset),
              Number(closing.offset) + closing.text.length,
            );
          }
        }
        for (const child of node.children) pending.push(child);
      }
    }
    return parsed;
  }
  return {
    lex(source: string) {
      return lexer.lex(source, { preserveTrivia: true });
    },
    prepare,
    parsePrepared,
    parse(source: string) {
      return parsePrepared(prepare(source));
    },
    dispose() {
      lexer.dispose();
    },
  };
}
