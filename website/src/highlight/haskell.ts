import {
  defineLanguage,
  type HighlightTokenClass,
  type TokenRange,
} from "@tanstack/highlight/core";

const KEYWORDS = new Set(
  (
    "as case class data default deriving do else forall hiding if import in infix infixl infixr " +
    "instance let module newtype of qualified then type where"
  ).split(" "),
);

// One alternative per kind of token. Order matters: earlier ones win.
const TOKEN = new RegExp(
  [
    /(?<pragma>\{-#[\s\S]*?#-\})/,
    /(?<comment>--[^\n]*|\{-[\s\S]*?(?:-\}|$))/,
    /(?<string>"(?:\\.|[^"\\\n])*"?|(?<![\w'])'(?:\\.|[^'\\\n])'(?!'))/,
    /(?<number>\b0[xX][\da-fA-F_]+\b|\b0[bB][01_]+\b|\b\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d+)?\b)/,
    /(?<infix>`[A-Za-z_][\w'.]*`)/,
    /(?<operator>[-!#$%&*+./<=>?@\\^|~:]+)/,
    /(?<upper>\b[A-Z][\w']*)/,
    /(?<lower>\b[a-z_][\w']*)/,
  ]
    .map((part) => part.source)
    .join("|"),
  "g",
);

const FIXED: Record<string, HighlightTokenClass> = {
  pragma: "meta",
  comment: "comment",
  string: "string",
  number: "number",
  infix: "operator",
  operator: "operator",
  upper: "type",
};

/**
 * Haskell for TanStack Highlight. The bundled grammar marks only keywords,
 * strings and comments; this one also marks types and constructors, numbers,
 * operators, and the name a line declares or gives a type to.
 */
export const haskell = defineLanguage({
  name: "haskell",
  aliases: ["hs"],
  tokenize(code) {
    const ranges: Array<TokenRange> = [];

    for (const match of code.matchAll(TOKEN)) {
      const kind = Object.entries(match.groups ?? {}).find(([, text]) => text !== undefined)?.[0];
      if (!kind) continue;
      const text = match[0];
      const end = match.index + text.length;
      let className: HighlightTokenClass | undefined = FIXED[kind];

      if (kind === "lower") {
        const atLineStart = match.index === 0 || code[match.index - 1] === "\n";
        if (KEYWORDS.has(text)) className = "keyword";
        // `name ::` gives a type, and a name at the left margin starts a definition.
        else if (atLineStart || /^\s*::/.test(code.slice(end, end + 12))) className = "function";
      } else if (kind === "operator" && /^\((?:\S+)\)\s*::/.test(code.slice(match.index - 1))) {
        // `(<+>) ::` gives a type to an operator.
        className = "function";
      }

      if (className) ranges.push({ start: match.index, end, className });
    }

    return ranges;
  },
});
