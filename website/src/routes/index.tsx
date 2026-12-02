import { Link, createFileRoute } from "@tanstack/react-router";
import { Code } from "../components/Code";
import { InkEdge } from "../components/InkEdge";
import { SquidStage } from "../components/SquidStage";
import { clock, install, ownership } from "../content/samples";
import { VERSION, links } from "../site";

export const Route = createFileRoute("/")({ component: Home });

const SPECS: Array<[name: string, value: string]> = [
  ["Version", VERSION],
  ["Compiles to", "WebAssembly, or a native x64 or ARM64 binary"],
  ["Memory", "One owner per value, updated in place. No garbage collector."],
  ["Effects", "Typed and algebraic, with handlers you can swap"],
  ["Parallelism", "SIMD with spark, every core with par_spark and par_reduce"],
  ["Compile time", "#for, #if and #fields in ordinary Squid. No macros."],
  ["Tools", "Formatter, language server, test runner, package manager, docs"],
  ["Runs on", "Linux, macOS and Windows"],
  ["License", "MIT"],
  ["Cost", "Free"],
];

function Home() {
  return (
    <main id="main">
      <section className="hero">
        <h1 className="wordmark">Squid</h1>
        <SquidStage />
        <div className="hero-copy">
          <p className="lede">
            It&rsquo;s a small, fast programming language with no garbage collector and no
            lifetimes. It compiles straight to WebAssembly in milliseconds.
          </p>
          <div className="actions">
            <Link to="/" hash="get" className="button">
              Get Squid {VERSION}
            </Link>
            <Link to="/tour" className="button button-quiet">
              Take the tour
            </Link>
          </div>
          <p className="hero-hint">Drag the squid around. Poke it for ink.</p>
        </div>
      </section>

      <InkEdge kind="cloud" />
      <div className="ink band">
        <section className="feature">
          <div className="feature-text">
            <h2>One owner.</h2>
            <p>
              Every value has exactly one owner. Update it in place with <code>:=</code>, and it is
              freed the moment its scope ends. There is no collector to wait for and no lifetime to
              annotate.
            </p>
          </div>
          <Code
            lang="squid"
            code={ownership}
            label="Squid code that scales an owned array in place"
          />
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>Straight to Wasm.</h2>
            <p>
              The compiler writes compact WebAssembly itself, with no LLVM in between. So builds
              finish before you look up, and the result keeps pace with native code.
            </p>
            <p className="small">
              Measured on a Ryzen 7 7800X3D. <a href={links.benchmarks}>See how</a>.
            </p>
          </div>
          <dl className="ledger">
            <div>
              <dt>607 ms</dt>
              <dd>to compile a 3D game of 326 modules from scratch</dd>
            </div>
            <div>
              <dt>31 ms</dt>
              <dd>from source to a native binary, across 16 benchmark programs</dd>
            </div>
            <div>
              <dt>0.68&times;</dt>
              <dd>the CPU time of expert C++ on those 16 programs</dd>
            </div>
          </dl>
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>Effects you can swap.</h2>
            <p>
              Clocks, randomness, files, the network: everything outside your program arrives
              through a typed effect. Change the handler and the same code runs in a test, in a
              replay, or for real.
            </p>
          </div>
          <Code lang="squid" code={clock} label="Squid code that handles a Clock effect" />
        </section>

        <section className="feature">
          <div className="feature-text">
            <h2>Layout is a symbol.</h2>
            <p>
              Choose how data sits in memory by changing one character of its type. The code that
              reads it stays the same.
            </p>
          </div>
          <dl className="ledger ledger-code">
            <div>
              <dt>#[T]</dt>
              <dd>An array. Contiguous, and updated in place.</dd>
            </div>
            <div>
              <dt>%[T]</dt>
              <dd>Packed. Records are stored a column at a time.</dd>
            </div>
            <div>
              <dt>~[T]</dt>
              <dd>A sequence. Reverses and copies in constant time.</dd>
            </div>
            <div>
              <dt>*T</dt>
              <dd>Frozen. Read-only, and shared without copying.</dd>
            </div>
          </dl>
        </section>
      </div>
      <InkEdge kind="drips" />

      <section className="band split" id="specs">
        <h2>The specs.</h2>
        <dl className="specs">
          {SPECS.map(([name, value]) => (
            <div key={name}>
              <dt>{name}</dt>
              <dd>{value}</dd>
            </div>
          ))}
        </dl>
      </section>

      <section className="band split" id="get">
        <div>
          <h2>Get Squid.</h2>
          <p>
            Download the bundle for your system, put its <code>bin</code> folder on your{" "}
            <code>PATH</code>, and run something.
          </p>
          <div className="actions">
            <a href={links.releases} className="button">
              Download Squid {VERSION}
            </a>
            <a href={links.cheatsheet} className="button button-quiet">
              Read the cheatsheet
            </a>
          </div>
        </div>
        <Code
          lang="shell"
          code={install}
          label="Commands to run, check and build a Squid program"
        />
      </section>
    </main>
  );
}
