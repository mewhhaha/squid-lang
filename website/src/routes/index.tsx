import { Link, createFileRoute } from "@tanstack/react-router";
import { useState } from "react";
import excerpts from "virtual:planets-excerpts";
import { Code } from "../components/Code";
import { InkEdge } from "../components/InkEdge";
import { Planets } from "../components/Planets";
import { Race } from "../components/Race";
import { SquidStage } from "../components/SquidStage";
import { install } from "../content/samples";
import { jolt } from "../jolt";
import measurements from "../measurements.json";
import build from "../planets/build.json";
import { VERSION, links } from "../site";

export const Route = createFileRoute("/")({ component: Home });

const SPECS: Array<[name: string, value: string]> = [
  ["Version", VERSION],
  ["Compiles to", "WebAssembly, or a native x64 or ARM64 binary"],
  ["Memory", "One owner per value, updated in place. No garbage collector."],
  ["Effects", "Typed and algebraic, with handlers you can swap"],
  ["Parallelism", "SIMD with @spark, every core with @par_spark and @par_reduce"],
  ["Compile time", "#for, #if and #fields in ordinary Squid. No macros."],
  ["Tools", "Formatter, language server, test runner, package manager, docs"],
  ["Runs on", "Linux, macOS and Windows"],
  ["License", "MIT"],
  ["Cost", "Free"],
];

function Home() {
  const [shaken, setShaken] = useState(false);

  return (
    <main id="main">
      <section className="hero">
        <h1 className="wordmark">Squid</h1>
        <SquidStage onPoke={() => jolt() && setShaken(true)} />
        <div className="hero-copy">
          <p className="lede">
            A language that builds a {measurements.modules}-module game in {measurements.coldMs} ms.
            No garbage collector. No lifetimes.
          </p>
          <div className="actions">
            <Link to="/" hash="get" className="button">
              Get Squid
            </Link>
            <Link to="/tour" className="button button-quiet">
              Take the tour
            </Link>
          </div>
          <p className="small">
            <Link to="/tour" hash="streams">
              Try single-use streams in Squid {VERSION}
            </Link>
          </p>
          <p className="hero-hint" aria-live="polite">
            {shaken
              ? `That shake lasted ${measurements.coldMs} ms. So did the median build.`
              : "Drag the squid. Don’t poke it."}
          </p>
        </div>
      </section>

      <InkEdge kind="cloud" />
      <div className="ink band">
        <section className="feature">
          <div className="feature-text">
            <h2>Done before you look up.</h2>
            <p>
              Squid {VERSION} for Linux x64 compiled all {measurements.modules} modules of Gdev from
              scratch in {measurements.coldMs} ms on a Ryzen 7 7800X3D. Taking that WebAssembly all
              the way to a native x64 library with <code>wtime-aot</code> took{" "}
              {measurements.nativeMs} ms in total.
            </p>
            <p>
              With the project open, toggling the sun in a lighting preset took{" "}
              {measurements.editMs} ms to rebuild. Squid checked the inputs again, reused{" "}
              {measurements.modules - 1} modules and patched four constants in the WebAssembly.
            </p>
            <p className="small">
              Build times are medians on a machine running other workloads.{" "}
              <a href={links.benchmarks}>See the measurements</a>.
            </p>
          </div>
          <Race />
        </section>

        <section className="orrery">
          <div className="orrery-text">
            <h2>This is a Squid program.</h2>
            <p>
              Every pixel of it: the orbits, the seas, the clouds, the rings. The page hands it six
              numbers and gets a picture back, up to sixty times a second.
            </p>
          </div>
          <Planets />
          <div className="orrery-foot">
            <p className="hint">Drag to turn it. Poke it to deal a new one.</p>
            <dl className="tally">
              <div>
                <dt>{build.lines}</dt>
                <dd>lines of Squid</dd>
              </div>
              <div>
                <dt>{build.buildMs} ms</dt>
                <dd>to compile them</dd>
              </div>
              <div>
                <dt>{Math.round(build.bytes / 1024)} KiB</dt>
                <dd>of WebAssembly</dd>
              </div>
            </dl>
          </div>
          <p className="orrery-note small">
            Compiled with Squid {build.squid} on a {build.cpu.replace(/^AMD /, "")}, start to finish
            of <code>squid build</code>.
          </p>
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Chance is an effect.</h2>
            <p>
              <code>scatter</code> lays out the planets by rolling dice, and never learns where the
              dice come from. Here the handler rolls from a seed, so the same seed always deals the
              same system, and a click only has to change one number.
            </p>
          </div>
          <Code
            lang="squid"
            code={excerpts.dice}
            dense
            label="The part of the planets program that rolls its dice through an effect"
          />
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Four kinds of body.</h2>
            <p>
              A body is a world, a giant, a moon or the sun, and a <code>case</code> has to answer
              for all four. Add a fifth and the compiler lists every place that forgot it.
            </p>
          </div>
          <Code
            lang="squid"
            code={excerpts.kinds}
            dense
            label="The part of the planets program that colours each kind of body"
          />
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>One owner.</h2>
            <p>
              <code>own</code> hands the canvas to <code>plot</code>, which writes into it and hands
              it back. Nothing is copied, and nothing is left for a collector. The bounds check is
              the <code>if</code>: an index the compiler cannot prove is in range does not compile.
            </p>
          </div>
          <Code
            lang="squid"
            code={excerpts.owner}
            dense
            label="The part of the planets program that writes one pixel"
          />
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Four pixels at a time.</h2>
            <p>
              <code>@spark</code> turns a comprehension into WebAssembly SIMD. The empty sky behind
              the planets is worked out four pixels at once.
            </p>
            <p className="small">
              <a href={links.planets}>Read all {build.lines} lines</a>.
            </p>
          </div>
          <Code
            lang="squid"
            code={excerpts.spark}
            dense
            label="The part of the planets program that draws the stars"
          />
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
            <code>PATH</code>, and try the stream example from the extracted folder.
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
        <Code lang="shell" code={install} label="Commands to check and run the stream example" />
      </section>
    </main>
  );
}
