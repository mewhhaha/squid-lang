import {
  defineLanguage,
  type HighlightTokenClass,
  type TokenRange,
} from "@tanstack/highlight/core";

const words = (list: string) => new Set(list.split(" "));

const KEYWORDS = words(
  "abort and as break case catch complete const continue contract copy data do effect else ever export " +
    "finally for from func handler if impl import in io is layer let not of opaque or panic private " +
    "produce rec return scoped test then trait try type use where while yield",
);

// The words Squid adds to say who owns a value and how wide it runs. With `:=`
// and `self` they are the point of the language, so they share the loud colour.
const OWNERSHIP = words("fork own par_reduce par_spark region self spark");

const LITERALS = words("false true");

// A name straight after one of these is being bound.
const BINDERS = words("const for let");

// The name after one of these is the function being declared.
const DECLARERS = words("func io");

// A word after one of these may be a function being applied.
const BEFORE_A_CALL = words("and break case do else if in not of or return then while yield");

// One alternative per kind of token. Order matters: earlier ones win.
const TOKEN = new RegExp(
  [
    /(?<comment>\/\/[^\n]*)/,
    /(?<stringPattern>[s$]"(?:\\.|[^"\\\n])*"?)/,
    /(?<string>b?"(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])+')/,
    /(?<directive>#(?:for|if|else|fields|variants|kernel|process|run)\b)/,
    /(?<attribute>@\[)/,
    /(?<intrinsic>@[a-z_][\w.]*)/,
    /(?<constructor>\$[A-Z]\w*)/,
    /(?<number>\b0x[\da-fA-F_]+(?:[ui](?:8|16|32|64))?\b|\b\d[\d_]*(?:\.\d[\d_]*)?(?:[uif](?:8|16|32|64))?\b)/,
    // A layout: `#[`, `%[`, `~[` and `&[`, and the `*` of a frozen handle such as `*Table`.
    /(?<sigil>[#%~&]\[|(?<![\w)\]])\*(?=[A-Z#%~(]))/,
    /(?<update>:=)/,
    /(?<infix>`[A-Za-z_][\w.]*`)/,
    /(?<operator><\$>|\.\.[.=<]?|[-+*/%&|^<>=!~?]+)/,
    /(?<upper>\b[A-Z]\w*\b)/,
    /(?<lower>\b[a-z_]\w*\b)/,
    /(?<open>[([{])/,
    /(?<close>[)\]}])/,
    /(?<punct>[,;:.])/,
    /(?<newline>\n)/,
  ]
    .map((part) => part.source)
    .join("|"),
  "g",
);

type Kind =
  | "comment"
  | "string"
  | "stringPattern"
  | "directive"
  | "attribute"
  | "intrinsic"
  | "constructor"
  | "number"
  | "sigil"
  | "update"
  | "infix"
  | "operator"
  | "upper"
  | "lower"
  | "open"
  | "close"
  | "punct"
  | "newline";

type Token = { kind: Kind; text: string; start: number; end: number };

const FIXED: Partial<Record<Kind, HighlightTokenClass>> = {
  comment: "comment",
  string: "string",
  directive: "meta",
  attribute: "meta",
  intrinsic: "meta",
  constructor: "tag",
  number: "number",
  sigil: "selector",
  update: "variable",
  infix: "function",
  operator: "operator",
  upper: "type",
};

function lex(code: string): Array<Token> {
  const tokens: Array<Token> = [];
  for (const match of code.matchAll(TOKEN)) {
    const kind = Object.entries(match.groups ?? {}).find(([, text]) => text !== undefined)?.[0];
    if (!kind) continue;
    tokens.push({
      kind: kind as Kind,
      text: match[0],
      start: match.index,
      end: match.index + match[0].length,
    });
  }
  return tokens;
}

const isOneOf = (token: Token | undefined, among: ReadonlySet<string>) =>
  token?.kind === "lower" && among.has(token.text);

// What follows a name that is being given a type or a value, as in `x: F32`.
// The colon that opens a block ends its line, and `:=` is an update.
const LABEL = /:[ \t]+(?!\/\/)\S/y;

/** Whether a token is a layout sigil that opens a bracket, such as `#[`. */
const isLayout = (token: Token) => token.kind === "sigil" && token.text.endsWith("[");

/** Whether a token can only be the start of a value, so the word before it is being applied. */
function startsArgument(token: Token | undefined): boolean {
  if (!token) return false;
  if (token.kind === "lower") return !KEYWORDS.has(token.text);
  if (token.kind === "open") return token.text === "(";
  if (token.kind === "sigil") return isLayout(token);
  return ["upper", "number", "string", "constructor", "intrinsic"].includes(token.kind);
}

/** Whether a word here would start an expression, and not continue one. */
function startsExpression(token: Token | undefined): boolean {
  if (!token) return true;
  if (token.kind === "lower") return BEFORE_A_CALL.has(token.text);
  if (token.kind === "punct") return token.text === "," || token.text === ":";
  return ["newline", "open", "sigil", "operator", "update"].includes(token.kind);
}

/**
 * Squid for TanStack Highlight. Beyond the lexical kinds it tells apart the
 * things a reader scans for: the name a line declares, a name being bound or
 * given a type, a function being applied, a member after a dot, a layout sigil
 * with its bracket, and what happens while compiling.
 */
export const squid = defineLanguage({
  name: "squid",
  aliases: ["sq"],
  tokenize(code) {
    // Comments are set aside, so that each token's neighbours are code.
    const ranges: Array<TokenRange> = [];
    const tokens = lex(code).filter((token) => {
      if (token.kind !== "comment") return true;
      ranges.push({ start: token.start, end: token.end, className: "comment" });
      return false;
    });

    // Functions this snippet declares, so their uses can be marked too.
    const declared = new Set(
      Array.from(
        code.matchAll(/\b(?:func|io)\s+(?:[A-Z]\w*\.)?([a-z_]\w*)\s*\(/g),
        (match) => match[1],
      ),
    );

    // What each open bracket is, so its partner can match it.
    const brackets: Array<HighlightTokenClass | undefined> = [];

    const classifyWord = (index: number): HighlightTokenClass | undefined => {
      const word = tokens[index]!;
      const before = tokens[index - 1];
      const after = tokens[index + 1];
      const afterDot = before?.text === "." && before.end === word.start;

      if (afterDot) {
        // `func Vec2.add` declares `add`. Any other word after a dot is a member.
        const owner = tokens[index - 2];
        const declaring = owner?.kind === "upper" && isOneOf(tokens[index - 3], DECLARERS);
        return declaring ? "function" : "property";
      }
      if (brackets.at(-1) === "meta" && !KEYWORDS.has(word.text)) return "meta";
      // Attached loop labels `for[outer]`, `while[scan]`, `break[outer]`, `continue[scan]`
      // and targeted returns `return[name]` / `return[do]`.
      const targetKw = tokens[index - 2];
      if (
        before?.text === "[" &&
        after?.text === "]" &&
        targetKw?.kind === "lower" &&
        targetKw.end === before.start
      ) {
        if (["for", "while", "break", "continue"].includes(targetKw.text)) return "attr";
        if (targetKw.text === "return") return word.text === "do" ? "keyword" : "function";
      }
      if (OWNERSHIP.has(word.text)) return "variable";
      if (LITERALS.has(word.text)) return "literal";
      if (KEYWORDS.has(word.text)) return "keyword";
      // `name: Type` and `field: value` inside delimiters or binders,
      // but not single-line clauses like `if ready: break` or `else ok: continue`.
      LABEL.lastIndex = word.end;
      if ((brackets.length > 0 || isOneOf(before, BINDERS)) && LABEL.test(code)) return "attr";
      if (isOneOf(before, DECLARERS)) {
        // `func x => ...` is a function without a name, and `x` is its argument.
        return after?.text === "=>" || after?.text === "->" ? "attr" : "function";
      }
      if (isOneOf(before, BINDERS) || before?.text === "#for") return "attr";
      if (before?.text === "use" && after?.text === "<-") return "attr";
      if (declared.has(word.text) || before?.text === "|>") return "function";
      if (startsExpression(before) && startsArgument(after)) return "function";
      return undefined;
    };

    tokens.forEach((token, index) => {
      let className = FIXED[token.kind];

      if (token.kind === "stringPattern") {
        let start = token.start;
        // Consume doubled braces and escapes before considering captures.
        for (const match of token.text.matchAll(/\\.|\{\{|\}\}|\{([a-z_]\w*)\}/g)) {
          if (match[1] === undefined) continue;
          const capture = token.start + match.index + 1;
          ranges.push({ start, end: capture, className: "string" });
          start = capture + match[1].length;
          ranges.push({ start: capture, end: start, className: "attr" });
        }
        ranges.push({ start, end: token.end, className: "string" });
        return;
      } else if (token.kind === "lower") {
        className = classifyWord(index);
      } else if (token.kind === "open" || token.kind === "attribute" || isLayout(token)) {
        brackets.push(className);
      } else if (token.kind === "close") {
        className = brackets.pop();
      } else if (token.kind === "operator") {
        // `func (<*>) ...` declares an operator.
        const named = tokens[index - 1]?.text === "(" && isOneOf(tokens[index - 2], DECLARERS);
        if (named) className = "function";
      }

      if (className) ranges.push({ start: token.start, end: token.end, className });
    });

    return ranges;
  },
});
