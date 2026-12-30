import { Link, createFileRoute } from "@tanstack/react-router";
import { useState } from "react";
import gameExcerpts from "virtual:games-excerpts";
import excerpts from "virtual:planets-excerpts";
import { Code } from "../components/Code";
import { Game, Tally } from "../components/Game";
import { InkEdge } from "../components/InkEdge";
import { Preview } from "../components/Preview";
import { Race } from "../components/Race";
import { SquidStage } from "../components/SquidStage";
import { install, loop } from "../content/samples";
import { games, numbers, totals } from "../games/catalogue";
import { jolt } from "../jolt";
import measurements from "../measurements.json";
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

const world = games[0]!;
const race = games.find(({ kind }) => kind === "road")!;
const retro = games.filter(({ kind }) => kind === "screen");

function Home() {
  const [shaken, setShaken] = useState(false);

  return (
    <main id="main">
      <section className="hero">
        <h1 className="wordmark">Squid</h1>
        <SquidStage onPoke={() => jolt() && setShaken(true)} />
        <div className="hero-copy">
          <p className="lede">
            A language for making games. It compiles to WebAssembly before you can blink, catches
            your mistakes before your players do, and never stops to collect garbage.
          </p>
          <div className="actions">
            <Link to="/" hash="get" className="button">
              Get Squid
            </Link>
            <Link to="/examples" className="button button-quiet">
              Play the examples
            </Link>
          </div>
          <p className="small">
            <Link to="/tour">Or take the tour of the language</Link>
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
        <section className="front">
          <h2>This is a Squid program.</h2>
          <p>The hills, the caves, the crafting, the cows and the thing behind you in the dark.</p>
          <Game game={world} />
          <div className="orrery-foot">
            <p className="hint">
              Click to walk in. Punch a tree. Be indoors by night. In the spirit of {world.after}.
            </p>
            <Tally {...numbers.games.blocks} />
          </div>
        </section>

        <section className="front">
          <h2>So is this one.</h2>
          <p>
            Squid builds the mountain road, forest and six rally cars as you load the race. The
            sound of each engine follows the throttle.
          </p>
          <div className="front-shot">
            <Link to="/examples" hash={race.id}>
              <img src={race.poster} alt={race.alt} width={960} height={600} loading="lazy" />
              <span>Race in {race.name}</span>
            </Link>
            <Preview src={race.preview} name={race.name} />
          </div>
          <div className="orrery-foot">
            <p className="hint">In the spirit of {race.after}. It likes a good graphics card.</p>
            <Tally {...numbers.games[race.id]} />
          </div>
        </section>

        <section className="shelf">
          <h2>And so are these.</h2>
          <p>
            Five more games from the years when they came on floppy disks, rebuilt from nothing. All
            seven together are {totals.lines.toLocaleString("en")} lines of Squid and{" "}
            {Math.round(totals.bytes / 1024)} KiB of WebAssembly.
          </p>
          <ul>
            {retro.map((game) => (
              <li key={game.id}>
                <Link to="/examples" hash={game.id}>
                  <img src={game.poster} alt={game.alt} width={320} height={200} loading="lazy" />
                  <strong>{game.name}</strong>
                  <span>In the spirit of {game.after}</span>
                </Link>
                <Preview src={game.preview} name={game.name} />
              </li>
            ))}
          </ul>
        </section>

        <section className="feature feature-compare">
          <div className="feature-text">
            <h2>Change it while it runs.</h2>
            <p>
              <a href={links.pen}>Pen</a> is the engine that goes with Squid. Save a file and the
              game you are playing carries on with the new code: same level, same health, same crab
              about to bite you. If an edit changes the shape of what the game remembers, Pen
              refuses it and the last good build plays on. Pause, step, or rewind a few seconds and
              try that again.
            </p>
            <p>
              Your agent gets the same loop. It can pause the game, press the buttons, send it
              commands, and take a picture of a point, a region or a whole stretch of film. A
              compile error comes back with its file and line. Keep your map in a Pen scene and it
              is also a text file: edit the text or use your game’s own editor, and each keeps up
              with the other while the game runs.
            </p>
            <p className="small">
              <a href={links.penAgents}>How an agent works with Pen</a>
            </p>
          </div>
          <Code
            lang="shell"
            code={loop}
            label="Commands for running a game with Pen and steering it while it plays"
            note="pen live needs Pen 0.2.5. The last two names are examples: a game declares its own knobs and events."
          />
        </section>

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

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Five kinds of animal.</h2>
            <p>
              A <code>case</code> has to answer for every one of them. Add a sixth and this does not
              compile until you say what it leaves behind.
            </p>
          </div>
          <Code
            lang="squid"
            code={gameExcerpts.blocks}
            dense
            label="The part of Inkblocks that decides what an animal leaves behind"
          />
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>One owner.</h2>
            <p>
              <code>trickle</code> takes ownership of the beach in Low Tide, moves the sand where it
              lies and hands the beach back. No copy, no collector. The <code>if</code> rules out
              indices past the end, so the compiler knows every write is in bounds.
            </p>
          </div>
          <Code
            lang="squid"
            code={gameExcerpts.tide}
            dense
            label="The part of Low Tide that lets the sand fall"
          />
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Four pixels at a time.</h2>
            <p>
              Each pixel of the night sky behind the planets can be drawn independently. With{" "}
              <code>@spark</code>, Squid uses WebAssembly SIMD to calculate four pixels at once.
            </p>
            <p className="small">
              <Link to="/examples" hash="planets">
                See the sky it draws
              </Link>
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
