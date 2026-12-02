import {
  defineLanguage,
  type HighlightTokenClass,
  type TokenRange,
} from "@tanstack/highlight/core";

const KEYWORDS = new Set(
  (
    "and as break case complete const continue contract copy data do effect else ever export " +
    "for fork freeze from func handler if impl import in io is layer let not of opaque or own " +
    "panic par_reduce par_spark private rec region return spark test then trait type use where yield"
  ).split(" "),
);

// The keywords that are followed by the name they declare.
const DECLARES = new Set(["func", "io"]);

// One alternative per token kind. Order matters: earlier groups win.
const TOKEN = new RegExp(
  [
    /(\/\/[^\n]*)/, // 1 comment
    /(b?"(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])+')/, // 2 string, byte string, char
    /(#(?:for|if|else|fields|kernel|process)\b)/, // 3 compile-time directive
    /(@[a-z_][\w.]*)/, // 4 intrinsic
    /(\$[A-Z]\w*)/, // 5 constructor
    /(\b0x[\da-fA-F_]+(?:[ui](?:8|16|32|64))?\b|\b\d[\d_]*(?:\.\d[\d_]*)?(?:[uif](?:8|16|32|64))?\b)/, // 6 number
    /(:=)/, // 7 in-place update
    /(\b[A-Z]\w*\b)/, // 8 type
    /(\b[a-z_]\w*\b)/, // 9 word
  ]
    .map((part) => part.source)
    .join("|"),
  "g",
);

const BY_GROUP: ReadonlyArray<HighlightTokenClass | undefined> = [
  undefined,
  "comment",
  "string",
  "meta",
  "meta",
  "tag",
  "number",
  "operator",
  "type",
];

function classifyWord(word: string, declaring: boolean): HighlightTokenClass | undefined {
  if (KEYWORDS.has(word)) return "keyword";
  if (word === "true" || word === "false") return "literal";
  if (word === "self") return "variable";
  return declaring ? "function" : undefined;
}

/**
 * Squid for TanStack Highlight. It classifies what a reader scans for (keywords,
 * `$Constructors`, types, `:=` and `self`) and leaves everything else as plain text.
 */
export const squid = defineLanguage({
  name: "squid",
  aliases: ["sq"],
  tokenize(code) {
    const ranges: Array<TokenRange> = [];
    let declaring = false;

    for (const match of code.matchAll(TOKEN)) {
      const group = match.findIndex((value, index) => index > 0 && value !== undefined);
      const text = match[0];
      const className = group === 9 ? classifyWord(text, declaring) : BY_GROUP[group];

      declaring = group === 9 && DECLARES.has(text);
      if (!className) continue;
      ranges.push({ start: match.index, end: match.index + text.length, className });
    }

    return ranges;
  },
});
