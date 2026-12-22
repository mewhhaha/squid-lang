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
  ["Compiles to", "WebAssembly, or a native x64 or ARM64 binary"],
  ["Memory", "Checked ownership and borrows. No garbage collector."],
  ["Effects", "Typed operations with handlers that can return results"],
  ["Parallelism", "SIMD with @spark, multiple cores with @par_spark and @par_reduce"],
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
            A language for games that compiles straight to WebAssembly. Squid built a{" "}
            {measurements.modules}-module game in {measurements.coldMs} ms.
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
              Follow a hit from stream to score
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
              In the December 18 benchmark on Linux x64, Squid compiled all {measurements.modules}{" "}
              modules of Gdev from scratch in {measurements.coldMs} ms on a Ryzen 7 7800X3D. Taking
              that WebAssembly all the way to a native x64 library with <code>wtime-aot</code> took{" "}
              {measurements.nativeMs} ms in total.
            </p>
            <p>
              With the project open, toggling the sun in a lighting preset took{" "}
              {measurements.editMs} ms to rebuild. Squid checked the inputs again, reused{" "}
              {measurements.modules - 1} modules and patched four constants in the WebAssembly.
            </p>
            <p className="small">
              Build times are medians under light system load.{" "}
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
            Median time for <code>squid build</code> on a {build.cpu.replace(/^AMD /, "")}.
          </p>
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Chance is an effect.</h2>
            <p>
              <code>scatter</code> asks <code>Dice.roll</code> where to put each planet. The handler
              starts from a seed, so the same seed always gives you the same sky. A click changes
              just that one number.
            </p>
            <p>
              <Link to="/tour" hash="effects">
                See how a handler adds up five rolls
              </Link>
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
              <code>plot</code> takes ownership of the canvas, writes one pixel and hands the canvas
              back. The <code>if</code> rules out indices past either array, so the compiler knows
              the writes are in bounds.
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
              Each pixel of the night sky can be drawn independently. With <code>@spark</code>,
              Squid uses WebAssembly SIMD to calculate four pixels at once.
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
            <code>PATH</code>, and run these commands from the extracted folder.
          </p>
          <p>
            The stream yields 7 and 9. Stop at the first hit or get both the first hit and the total
            in one pass.
          </p>
          <p>
            The wallet starts with 10 and spends 3. Spend 2 more and you get receipt 42 with 5 left.
            Try to spend 8 instead and the handler returns the rejected cost and the remaining 7.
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
          label="Run the stream and wallet examples and open the effects guide"
        />
      </section>
    </main>
  );
}
