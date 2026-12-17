import { createFileRoute } from "@tanstack/react-router";
import type { ReactNode } from "react";
import { Compare } from "../components/Compare";
import { InkEdge } from "../components/InkEdge";
import type { LanguageId, TourId } from "../content/tour";
import { links } from "../site";

export const Route = createFileRoute("/tour")({
  head: () => ({ meta: [{ title: "The tour | Squid" }] }),
  component: Tour,
});

type Stop = {
  id: TourId;
  title: string;
  /** What the code does, to finish the sentence "Squid code that ...". */
  what: string;
  text: ReactNode;
  /** What to notice in each of the other languages' versions. */
  notes: Record<Exclude<LanguageId, "squid">, ReactNode>;
};

const stops: Array<Stop> = [
  {
    id: "owned",
    title: "Owned, in place.",
    what: "updates a tree and an array in place",
    text: (
      <>
        <p>
          Mark a parameter <code>own</code> and you may update it where it sits, whether it is an
          array or a whole tree. Nothing is collected later and nothing is aliased by accident.
        </p>
        <p>When you do want a second version, you say which kind:</p>
        <dl className="terms">
          <div>
            <dt>x.copy</dt>
            <dd>An independent copy of your own.</dd>
          </div>
          <div>
            <dt>@freeze x</dt>
            <dd>A read-only handle, shared for free.</dd>
          </div>
        </dl>
      </>
    ),
    notes: {
      rust: (
        <>
          In place here too. Rust is the nearest relative on this page: it spells ownership{" "}
          <code>mut</code>, <code>&amp;mut</code> and <code>Box</code>.
        </>
      ),
      haskell:
        "Shorter, and nothing is updated: each call builds a new tree and a new list, and leaves the old ones to the garbage collector.",
      typescript:
        "Updated in place, for everyone who holds the same array. Nothing says who else that is.",
    },
  },
  {
    id: "fork",
    title: "Try it, take it back.",
    what: "scores a move on a board without keeping the move",
    text: (
      <p>
        <code>fork</code> runs a block against a value, then puts the value back the way it was. It
        keeps a journal of what the block overwrote, so taking a move back costs the edits, not the
        size of the board.
      </p>
    ),
    notes: {
      rust: "The undo is yours to write, and to keep in step with every edit. The other way is to clone the board first.",
      haskell: (
        <>
          Nothing to undo: <code>adjust'</code> returns a changed board that shares the rest with
          the old one. The price is a tree where Squid has a flat array.
        </>
      ),
      typescript: (
        <>
          Undo by hand again. <code>structuredClone</code> would copy the whole board to try one
          move.
        </>
      ),
    },
  },
  {
    id: "packed",
    title: "Layout is a symbol.",
    what: "sums damage from packed events",
    text: (
      <>
        <p>
          Memory layout is part of the type. Here <code>%[Event]</code> packs a list of hits and
          misses into dense streams, and the loop over it reads like any other.
        </p>
        <dl className="terms">
          <div>
            <dt>#[T]</dt>
            <dd>An array: one block, indexed.</dd>
          </div>
          <div>
            <dt>%[T]</dt>
            <dd>Packed: a stream for each field or variant.</dd>
          </div>
          <div>
            <dt>~[T]</dt>
            <dd>A sequence that reverses and copies in constant time.</dd>
          </div>
          <div>
            <dt>&amp;[T]</dt>
            <dd>A borrowed view, read-only.</dd>
          </div>
        </dl>
      </>
    ),
    notes: {
      rust: (
        <>
          A <code>Vec&lt;Event&gt;</code> spends eight bytes on every event, hit or miss. Splitting
          it into a stream of tags and a stream of damage means writing a second type by hand.
        </>
      ),
      haskell:
        "A linked list of pointers to events on the heap. A flat layout comes from a library, with functions of its own.",
      typescript:
        "An array of objects, each allocated on its own. A dense layout means typed arrays and index arithmetic.",
    },
  },
  {
    id: "streams",
    title: "Stop at the first hit.",
    what: "finds the first positive damage value",
    text: (
      <>
        <p>
          In the 0.17.0 preview, <code>[U32]</code> is a stream you can traverse once. Pass a view
          straight to <code>hits</code>. The <code>produce</code> block starts when the loop asks
          for a value.
        </p>
        <p>
          Given <code>#[0, 7, 9]</code>, the producer skips zero and yields seven. Returning from
          the loop stops the producer before it reads nine. No list of hits is built.
        </p>
      </>
    ),
    notes: {
      rust: (
        <>
          The iterator advances when <code>next()</code> asks for a hit. It borrows the slice for
          its lifetime.
        </>
      ),
      haskell:
        "The filtered list is lazy. Matching its first element only forces the input through the first hit.",
      typescript: (
        <>
          Calling <code>next()</code> runs the generator up to its first yield. An empty generator
          gives <code>undefined</code>.
        </>
      ),
    },
  },
  {
    id: "lengths",
    title: "Lengths are types.",
    what: "uses array lengths and number ranges as types",
    text: (
      <p>
        Two arrays typed <code>#[n; F32]</code> are the same length. <code>#[1..; F32]</code> is
        never empty, and <code>1..</code> is never zero. What a type rules out is not checked again
        when the code runs.
      </p>
    ),
    notes: {
      rust: (
        <>
          Const generics tie the two lengths together when they are known at compile time.{" "}
          <code>NonZeroU32</code> matches <code>1..</code>, and a slice that is never empty is left
          to a crate.
        </>
      ),
      haskell: (
        <>
          <code>NonEmpty</code> is in the standard library. Lengths in types take a library, and
          division still looks for zero as it runs.
        </>
      ),
      typescript:
        "A tuple type can say one or more. Nothing ties two lengths together, and any number may be zero.",
    },
  },
  {
    id: "bitfield",
    title: "A record in one word.",
    what: "packs a record into sixteen bits",
    text: (
      <p>
        <code>@[packed]</code> fits a record into one machine word. Each field takes the bits its
        type needs, four for <code>0..=15</code>, and you still read and write it by name.
      </p>
    ),
    notes: {
      rust: "Masks and shifts, kept in step by hand, or a crate that generates them. Nothing here stops a height of 16 from running into the next field.",
      haskell: (
        <>
          The same masks and shifts, with <code>Data.Bits</code>.
        </>
      ),
      typescript: (
        <>
          The same again, on a <code>number</code>, where bitwise operators see 32 bits.
        </>
      ),
    },
  },
  {
    id: "patterns",
    title: "Match on anything.",
    what: "matches on options, pairs and arrays",
    text: (
      <p>
        <code>let ... else</code> takes a value apart or leaves early. <code>case</code> can match
        several values at once, and an array pattern names the first element, the last, and what
        lies between. A <code>case</code> that misses a case does not compile.
      </p>
    ),
    notes: {
      rust: "Almost line for line. Rust and Squid agree about patterns.",
      haskell:
        "Home ground for Haskell. A list only comes apart from the front, though, so reaching the last element walks all of it.",
      typescript: (
        <>
          <code>if</code> and <code>switch</code> do the matching. A rest element has to come last,
          and it copies.
        </>
      ),
    },
  },
  {
    id: "effects",
    title: "Effects that compose.",
    what: "layers two effect handlers",
    text: (
      <p>
        Randomness and logging are effects here, each with its own handler. Stack handlers with{" "}
        <code>layer</code> and a program becomes something you can test and replay exactly.
      </p>
    ),
    notes: {
      rust: (
        <>
          No effects, so each capability is a trait, and <code>rng</code> and <code>log</code> are
          handed to every function that needs them.
        </>
      ),
      haskell:
        "The classic answer: a class for each effect, and one monad that carries the state for both.",
      typescript: (
        <>
          Close, as long as you remember to pass <code>rng</code> and <code>log</code> along. No
          signature says that a function rolls dice.
        </>
      ),
    },
  },
  {
    id: "comptime",
    title: "Reflection, before it runs.",
    what: "encodes tagged record fields",
    text: (
      <p>
        Tag record fields with <code>@[...]</code>, then walk them with <code>#fields</code> while
        compiling. There are no macros to learn, and nothing is inspected at run time.
      </p>
    ),
    notes: {
      rust: "A macro can do it, by matching tokens. The encoder lives inside the macro, so another function over the same fields means another macro, or a procedural one in a crate of its own.",
      haskell: (
        <>
          Written by hand for each type. <code>GHC.Generics</code> can derive it from the names and
          types of the fields, but a field has nowhere to carry a tag.
        </>
      ),
      typescript:
        "Types are erased before the code runs, so the fields live in an object, and every call walks it.",
    },
  },
  {
    id: "operators",
    title: "Operators are functions.",
    what: "gives a vector type its own operators",
    text: (
      <p>
        <code>+</code> and <code>*</code> are ordinary functions, found on the type of what they are
        given, so a vector can have them. A new operator is a function with its name in parentheses,
        and <code>|&gt;</code> passes a value along.
      </p>
    ),
    notes: {
      rust: "Operators are traits: one impl for each pair of types. There are no new operators, so the dot product is a method.",
      haskell: (
        <>
          Haskell defines operators freely too. <code>+</code> belongs to <code>Num</code>, which
          also wants <code>abs</code>, <code>signum</code> and <code>fromInteger</code>, so vectors
          get operators of their own.
        </>
      ),
      typescript: "No operator overloading, so the arithmetic reads inside out.",
    },
  },
  {
    id: "spark",
    title: "SIMD for a word.",
    what: "vectorizes a loop with @spark",
    text: (
      <p>
        Put <code>@spark</code> in front of an elementwise comprehension and it compiles to
        WebAssembly SIMD, four lanes at a time.
      </p>
    ),
    notes: {
      rust: "LLVM will usually vectorize this loop. Whether it did is something you find out by reading the assembly.",
      haskell:
        "GHC has no vectorizer of its own, and a list is a chain of boxed numbers, read one at a time.",
      typescript: "JavaScript has no SIMD. The engine runs this one number at a time.",
    },
  },
];

function Tour() {
  return (
    <main id="main">
      <section className="band intro">
        <h1>The tour.</h1>
        <p className="lede">
          Eleven things Squid does its own way. Each comes with the code, and with the same code in
          Rust, Haskell and TypeScript.
        </p>
        <nav className="contents" aria-label="On this page">
          <ul>
            {stops.map((stop) => (
              <li key={stop.id}>
                <a href={`#${stop.id}`}>{stop.title.replace(/\.$/, "")}</a>
              </li>
            ))}
          </ul>
        </nav>
      </section>

      <InkEdge kind="cloud" />
      <div className="ink band">
        {stops.map((stop) => (
          <section className="feature feature-compare" id={stop.id} key={stop.id}>
            <div className="feature-text">
              <h2>{stop.title}</h2>
              {stop.text}
            </div>
            <Compare id={stop.id} what={stop.what} notes={stop.notes} />
          </section>
        ))}
        <p className="small tour-proof">
          Every sample here compiles with the compiler of its own language.{" "}
          <a href={links.samples}>Read the files</a>.
        </p>
      </div>
      <InkEdge kind="drips" />

      <section className="band outro">
        <h2>Keep going.</h2>
        <div className="actions">
          <a href={links.cheatsheet} className="button">
            Read the cheatsheet
          </a>
          <a href={links.guide} className="button button-quiet">
            Read the language guide
          </a>
          <a href={links.idioms} className="button button-quiet">
            Learn the idioms
          </a>
        </div>
      </section>
    </main>
  );
}
