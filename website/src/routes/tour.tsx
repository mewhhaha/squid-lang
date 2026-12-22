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
      haskell:
        "Both functions return new values. The caller can still use the original tree and list.",
      typescript:
        "Both functions change their inputs in place. Anyone holding a reference to the array sees those updates.",
    },
  },
  {
    id: "fork",
    title: "Try it, take it back.",
    what: "scores a move on a board without keeping the move",
    text: (
      <p>
        <code>fork</code> runs a block against a value, then puts the value back the way it was. It
        records each write, so undoing a move only touches the cells that changed.
      </p>
    ),
    notes: {
      haskell: (
        <>
          <code>adjust'</code> returns a new sequence that shares unchanged parts with the original
          board.
        </>
      ),
      typescript: (
        <>The last subtraction undoes the move. Each additional edit needs its own undo step.</>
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
            <dd>An indexed array in one block.</dd>
          </div>
          <div>
            <dt>%[T]</dt>
            <dd>Packed storage with separate columns for fields or variants.</dd>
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
      haskell:
        "The list comprehension matches Hit and skips Miss, so only damage values reach sum.",
      typescript:
        "The events share an array. Checking the kind field tells TypeScript which events have a damage field.",
    },
  },
  {
    id: "streams",
    title: "Stop at the first hit.",
    what: "finds the first positive damage value",
    text: (
      <>
        <p>
          In Squid, <code>[U32]</code> is a stream you can traverse once. Pass a view straight to{" "}
          <code>hits</code>. The <code>produce</code> block starts when the loop asks for a value.
        </p>
        <p>
          Given <code>#[0, 7, 9]</code>, the producer skips zero and yields seven. Returning from
          the loop stops the producer before it reads nine. No list of hits is built.
        </p>
      </>
    ),
    notes: {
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
    id: "consume",
    title: "Keep the first hit and the total.",
    what: "gets two results from a single pass over the hits",
    text: (
      <>
        <p>
          What if the scoreboard needs the first hit and the total damage? A consumer tells{" "}
          <code>iter.reduce</code> what to keep as each item arrives. <code>consume.both</code>{" "}
          feeds two consumers from one stream.
        </p>
        <p>
          With <code>#[0, 7, 9]</code>, the first consumer stops at 7. The sum keeps going through
          9. The result is <code>($Just 7, 16)</code>. With no hits you get{" "}
          <code>($Nothing, 0)</code>.
        </p>
      </>
    ),
    notes: {
      haskell: (
        <>
          The fold carries a pair. The first hit sets the first field to <code>Just 7</code>. Later
          hits change only the total.
        </>
      ),
      typescript: (
        <>
          <code>??=</code> sets the first hit once. If every shot misses, <code>first</code> stays{" "}
          <code>undefined</code>.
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
      haskell: (
        <>
          <code>NonEmpty</code> guarantees a first element. In the dot product, <code>zipWith</code>{" "}
          stops when either list ends.
        </>
      ),
      typescript:
        "The tuple guarantees at least one element. The two arrays in the dot product can have different lengths.",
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
      haskell:
        "The pattern takes the first element in one step. Finding the last element requires walking the rest of the list.",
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
    title: "What did the player roll?",
    what: "uses two handlers to replay and total five rolls",
    text: (
      <>
        <p>
          <code>roll_loot</code> asks for random numbers, logs the loot and returns <code>()</code>.
          Where does the score come from?
        </p>
        <p>
          <code>layer</code> combines two handlers. The first starts each run with seed 42, so the
          loot is always 37, 75, 32, 85 and 19. The second keeps a running total. Its{" "}
          <code>try</code> block calls <code>run ()</code> and returns that total,{" "}
          <strong>248</strong>. Use <code>handler:</code> without a <code>try</code> block to keep
          the original <code>()</code>.
        </p>
      </>
    ),
    notes: {
      haskell: (
        <>
          The <code>Game</code> type keeps the seed and total together. <code>execState</code>{" "}
          returns the final pair and <code>snd</code> picks the total.
        </>
      ),
      typescript: (
        <>
          <code>rollLoot</code> takes <code>rng</code> and <code>log</code> as arguments. The caller
          reads <code>total</code> after the fifth roll.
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
      haskell: (
        <>
          The <code>Encode</code> instance lists each field to write next to its numeric tag.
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
      haskell: (
        <>
          Haskell defines operators freely too. <code>+</code> belongs to <code>Num</code>, which
          also wants <code>abs</code>, <code>signum</code> and <code>fromInteger</code>, so vectors
          get operators of their own.
        </>
      ),
      typescript:
        "The step function scales the velocity by the time interval, then adds it to the position.",
    },
  },
  {
    id: "spark",
    title: "Four floats at a time.",
    what: "vectorizes a loop with @spark",
    text: (
      <p>
        Each output depends only on the two inputs at the same index. With <code>@spark</code>,
        Squid can use WebAssembly SIMD to do the same arithmetic on four floats at a time.
      </p>
    ),
    notes: {
      haskell:
        "After the length check, zipWith pairs up the inputs and applies the same function to each pair.",
      typescript: "The loop reads two typed arrays and writes each result to a new Float32Array.",
    },
  },
];

function Tour() {
  return (
    <main id="main">
      <section className="band intro">
        <h1>The tour.</h1>
        <p className="lede">
          Preview a move, add up the damage and roll for loot. Compare each Squid example with
          Haskell and TypeScript.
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
