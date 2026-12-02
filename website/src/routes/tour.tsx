import { createFileRoute } from "@tanstack/react-router";
import { Code } from "../components/Code";
import { InkEdge } from "../components/InkEdge";
import { comptime, effects, packed, spark, tree } from "../content/samples";
import { links } from "../site";

export const Route = createFileRoute("/tour")({
  head: () => ({ meta: [{ title: "The tour | Squid" }] }),
  component: Tour,
});

function Tour() {
  return (
    <main id="main">
      <section className="band intro">
        <h1>The tour.</h1>
        <p className="lede">Five things Squid does its own way, with the code to show for each.</p>
      </section>

      <InkEdge kind="cloud" />
      <div className="ink band">
        <section className="feature">
          <div className="feature-text">
            <h2>Owned, in place.</h2>
            <p>
              Mark a parameter <code>own</code> and you may update it where it sits, whether it is
              an array or a whole tree. Nothing is collected later and nothing is aliased by
              accident.
            </p>
            <p>When you do want a second version, you say which kind:</p>
            <dl className="terms">
              <div>
                <dt>x.copy</dt>
                <dd>An independent copy of your own.</dd>
              </div>
              <div>
                <dt>freeze x</dt>
                <dd>A read-only handle, shared for free.</dd>
              </div>
              <div>
                <dt>fork x:</dt>
                <dd>Trial edits that roll back when the block ends.</dd>
              </div>
            </dl>
          </div>
          <Code
            lang="squid"
            code={tree}
            label="Squid code that updates a tree and an array in place"
          />
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>Layout is a symbol.</h2>
            <p>
              Memory layout is part of the type. Here <code>%[Event]</code> packs a list of hits and
              misses into dense streams, and the loop over it reads like any other.
            </p>
          </div>
          <Code lang="squid" code={packed} label="Squid code that sums damage from packed events" />
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>Effects that compose.</h2>
            <p>
              Randomness and logging are effects here, each with its own handler. Stack handlers
              with <code>layer</code> and a program becomes something you can test and replay
              exactly.
            </p>
          </div>
          <Code lang="squid" code={effects} label="Squid code that layers two effect handlers" />
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>Reflection, before it runs.</h2>
            <p>
              Tag record fields with <code>@[...]</code>, then walk them with <code>#fields</code>{" "}
              while compiling. There are no macros to learn, and nothing is inspected at run time.
            </p>
          </div>
          <Code lang="squid" code={comptime} label="Squid code that encodes tagged record fields" />
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>SIMD for a word.</h2>
            <p>
              Put <code>spark</code> in front of an elementwise comprehension and it compiles to
              WebAssembly SIMD, four lanes at a time.
            </p>
          </div>
          <Code lang="squid" code={spark} label="Squid code that vectorizes a loop with spark" />
        </section>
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
