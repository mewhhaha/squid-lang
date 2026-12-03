import {
  defineLanguage,
  type HighlightTokenClass,
  type LanguageDefinition,
  type TokenRange,
} from "@tanstack/highlight/core";

// A name straight before a colon and a space: a parameter, a field, a binding with a type.
const LABEL = /\b[a-z_]\w*(?=:\s)/g;

/**
 * A bundled grammar, adjusted to this site's theme: some of its classes are
 * renamed to the ones the theme gives the same meaning, and names being given a
 * type or a value are marked, as the Squid grammar marks them.
 */
export function labelled<Name extends string>(
  language: LanguageDefinition<Name>,
  rename: Partial<Record<HighlightTokenClass, HighlightTokenClass>> = {},
): LanguageDefinition<Name> {
  return defineLanguage({
    ...language,
    tokenize(code, context) {
      const ranges: Array<TokenRange> = language
        .tokenize(code, context)
        .map(({ start, end, className }) => ({
          start,
          end,
          className: rename[className] ?? className,
        }));

      const taken = new Uint8Array(code.length);
      for (const { start, end } of ranges) taken.fill(1, start, end);

      for (const match of code.matchAll(LABEL)) {
        const end = match.index + match[0].length;
        if (taken.subarray(match.index, end).some(Boolean)) continue;
        ranges.push({ start: match.index, end, className: "attr" });
      }

      return ranges;
    },
  });
}
