import { type ParseRange, type PreparedSource, SourceError } from "./syntax.ts";

// Baba parses INTEGER tokens as signed I32. Neutralize just those spans while
// leaving the original source available for CST text and Squid's U32 policy.
// Slices also preserve UTF-16 offsets, including astral Unicode and CRLF.
export function parserSource(
  prepared: PreparedSource,
  range: ParseRange = {},
): string {
  const start = range.start ?? 0;
  const end = range.end ?? prepared.source.length;
  const parts: string[] = [];
  let position = start;
  // Both marker positions and token spans are already sorted by the lexer.
  // Binary search keeps declaration-sized reparses from scanning old markers.
  let low = 0, high = prepared.clauseMarkers.length;
  while (low < high) {
    const middle = (low + high) >>> 1;
    if (prepared.clauseMarkers[middle] < start) low = middle + 1;
    else high = middle;
  }
  let marker = low;
  const markersBefore = (limit: number) => {
    while (marker < prepared.clauseMarkers.length) {
      const at = prepared.clauseMarkers[marker];
      if (at >= limit || at + 5 > end) break;
      parts.push(prepared.source.slice(position, at + 4), "E");
      position = at + 5;
      marker++;
    }
  };
  const replace = (from: number, to: number, value: string) => {
    const left = Math.max(start, from), right = Math.min(end, to);
    if (left >= right) return;
    markersBefore(left);
    parts.push(
      prepared.source.slice(position, left),
      value.slice(left - from, right - from),
    );
    position = right;
  };
  const reservedMarker = (token: PreparedSource["tokens"][number]) =>
    new SourceError(
      "reserved_declaration_marker",
      "Use ordinary declaration spellings",
      prepared.originalOffsets[token.span.start],
      prepared.originalOffsets[token.span.end],
    );
  let moduleDeclaration = false;
  let declarationStart = true;
  let sawPrivate = false;
  let delimiters = 0;
  let indentation = 0;
  for (
    let index = range.tokenStart ?? 0;
    index < (range.tokenEnd ?? prepared.tokens.length);
    index++
  ) {
    const token = prepared.tokens[index];
    // Normalize the constructor sigil for the shared CST grammar without
    // changing spans or the original text used by formatting and diagnostics.
    if (
      token.text === "$" &&
      prepared.tokens[index + 1]?.span.start === token.span.end &&
      /^[A-Za-z_]/.test(prepared.tokens[index + 1]?.text ?? "")
    ) replace(token.span.start, token.span.end, "#");
    // Normalize packed (`%[`) and sequence (`~[`) sigils for the shared CST
    // grammar without changing spans or the original text used by formatting
    // and diagnostics. Splitting a trailing `%` or `~` off a combined symbol
    // token also handles `*%[T]`, `*~[T]`, `=%[1, 2]`, `=~[1, 2]`, and `=>~[1]`.
    if (
      (token.text.endsWith("%") || token.text.endsWith("~")) &&
      prepared.tokens[index + 1]?.text === "[" &&
      prepared.tokens[index + 1]?.span.start === token.span.end
    ) replace(token.span.end - 1, token.span.end, "#");
    if (token.type === "named" && token.kind === "INTEGER") {
      replace(
        token.span.start,
        token.span.end,
        "0".repeat(token.span.end - token.span.start),
      );
    }
    // Declaration words remain ordinary names outside a top-level header.
    // Same-width markers preserve original CST text and source offsets.
    const topLevel = delimiters === 0 && indentation === 0;
    const next = prepared.tokens[index + 1];
    // Keep the header open across attribute prefixes, including line breaks.
    const attributeOpener = (token.text === "@" && next?.text === "[") ||
      (token.text === "[" && prepared.tokens[index - 1]?.text === "@");
    if (
      topLevel && declarationStart && !attributeOpener &&
      token.text !== "\uE000"
    ) {
      if (["privatE", "exporT", "impL", "tesT", "iO"].includes(token.text)) {
        throw reservedMarker(token);
      }
      const testName = next?.text === "expect_trap"
        ? prepared.tokens[index + 2]
        : next;
      if (token.text === "private") {
        sawPrivate = true;
        replace(token.span.end - 1, token.span.end, "E");
      } else {
        declarationStart = false;
        if (token.text === "io") {
          replace(token.span.end - 1, token.span.end, "O");
        } else if (
          token.text === "export" && prepared.tokens[index + 1]?.text === "{"
        ) {
          replace(token.span.end - 1, token.span.end, "T");
          moduleDeclaration = true;
        } else if (token.text === "impl") {
          replace(token.span.end - 1, token.span.end, "L");
        } else if (
          !sawPrivate && token.text === "test" &&
          testName?.type === "named" && testName.kind === "STRING"
        ) {
          replace(token.span.end - 1, token.span.end, "T");
        } else if (token.text === "import") moduleDeclaration = true;
      }
    }
    // `is` occurs only in type headers, where `opaque` names the kind.
    if (prepared.tokens[index - 1]?.text === "is") {
      if (token.text === "opaquE") throw reservedMarker(token);
      if (token.text === "opaque") {
        replace(token.span.end - 1, token.span.end, "E");
      }
    }
    // `region:` starts a deterministic scratch region block when immediately followed by `:` + newline.
    if (
      (token.text === "region" || token.text === "regioN") &&
      next?.text === ":" &&
      (token.span.end === next.span.start ||
        prepared.tokens[index + 2]?.text === "\uE000") &&
      prepared.tokens[index + 2]?.text === "\uE000"
    ) {
      if (token.text === "regioN") throw reservedMarker(token);
      replace(token.span.end - 1, token.span.end, "N");
    }
    // `handler <name> : <Effect> =>` is contextual at statement start.
    const prevText = prepared.tokens[index - 1]?.text;
    const atStatementStart = !topLevel && delimiters === 0 &&
      (prevText === "\uE000" || prevText === "\uE001" ||
        prevText === "\uE002");
    if (
      atStatementStart && (token.text === "handler" || token.text === "handleR")
    ) {
      const nameTok = prepared.tokens[index + 1];
      const colonTok = prepared.tokens[index + 2];
      if (
        nameTok?.type === "named" && nameTok.kind === "IDENT" &&
        colonTok?.text === ":"
      ) {
        let nesting = 0;
        let hasArrow = false;
        for (let k = index + 3; k < prepared.tokens.length; k++) {
          const t = prepared.tokens[k].text;
          if (nesting === 0) {
            if (t === "=>") {
              hasArrow = true;
              break;
            }
            if (t === "\uE000" || t === "\uE002") break;
          }
          if (t === "(" || t === "[" || t === "{") nesting++;
          else if ((t === ")" || t === "]" || t === "}") && nesting > 0) {
            nesting--;
          }
        }
        if (hasArrow) {
          if (token.text === "handleR") throw reservedMarker(token);
          replace(token.span.end - 1, token.span.end, "R");
        }
      }
    }
    if (token.text === "\uE000" && topLevel) {
      if (!declarationStart) sawPrivate = false;
      declarationStart = true;
      moduleDeclaration = false;
    }
    if (["(", "[", "{"].includes(token.text)) delimiters++;
    else if ([")", "]", "}"].includes(token.text)) delimiters--;
    if (token.text === "\uE001") indentation++;
    else if (token.text === "\uE002") {
      indentation--;
      if (indentation === 0 && delimiters === 0) {
        declarationStart = true;
        sawPrivate = false;
      }
    }
    if (
      moduleDeclaration && token.text === "froM" &&
      prepared.tokens[index + 1]?.text.startsWith('"')
    ) {
      throw new SourceError(
        "reserved_import_marker",
        "Use 'from' in an import or export declaration",
        prepared.originalOffsets[token.span.start],
        prepared.originalOffsets[token.span.end],
      );
    }
    if (
      moduleDeclaration && token.text === "from" &&
      prepared.tokens[index + 1]?.text.startsWith('"')
    ) {
      replace(token.span.start + 3, token.span.start + 4, "M");
    }
    if (token.text === ".") {
      const next = prepared.tokens[index + 1];
      if (next?.text === "(" && token.span.end === next.span.start) {
        replace(token.span.start, token.span.end, "·");
        continue;
      }
      const previous = prepared.tokens[index - 1];
      const adjacent = previous?.span.end === token.span.start;
      let chainContinuation = false;
      if (
        !adjacent && previous &&
        /[\r\n]/.test(
          prepared.source.slice(previous.span.end, token.span.start),
        )
      ) {
        chainContinuation = (previous.type === "named" && (
          previous.kind === "IDENT" || previous.kind === "TYPE_IDENT" ||
          previous.kind === "INTEGER" || previous.kind === "FLOAT" ||
          previous.kind === "CHAR" || previous.kind === "BYTE_STRING" ||
          previous.kind === "STRING"
        )) ||
          ["true", "false", ")", "]", "}", "\uE002"].includes(previous.text);
      }
      if (
        !chainContinuation && (
          !adjacent ||
          !/[a-zA-Z0-9_\])}"]/.test(prepared.source[token.span.start - 1] ?? "")
        )
      ) replace(token.span.start, token.span.end, "·");
    }
  }
  markersBefore(end);
  if (parts.length === 0) return prepared.source.slice(start, end);
  parts.push(prepared.source.slice(position, end));
  return parts.join("");
}
