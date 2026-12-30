import { createFileRoute } from "@tanstack/react-router";
import gameExcerpts from "virtual:games-excerpts";
import excerpts from "virtual:planets-excerpts";
import type { ReactNode } from "react";
import { Code } from "../components/Code";
import { Game, Tally } from "../components/Game";
import { InkEdge } from "../components/InkEdge";
import { Planets } from "../components/Planets";
import { games, numbers, type GameId } from "../games/catalogue";
import build from "../planets/build.json";
import { links, sourceOf } from "../site";

export const Route = createFileRoute("/examples")({
  head: () => ({ meta: [{ title: "Examples | Squid" }] }),
  component: Examples,
});

/** What the quoted part of each game shows, and a word about it. */
const quotes: Record<GameId, { what: string; note: ReactNode }> = {
  blocks: {
    what: "decides what an animal leaves behind",
    note: <>Add a sixth animal and this does not compile until you say what it leaves behind.</>,
  },
  drive: {
    what: "catches a spin",
    note: "With assists on, the driver corrects a slide about 240 times a second. Press T to take over.",
  },
  bunker: {
    what: "draws the first floor of the bunker as text",
    note: "A level is a picture made of letters. Change one, build, and there is a door.",
  },
  flyer: {
    what: "paints one column of hills",
    note: "Walk away from the camera and only paint what rises above the land in front of it.",
  },
  tide: {
    what: "lets the sand fall",
    note: (
      <>
        The function owns the beach, moves the grains where they lie and hands it back. Nothing is
        copied.
      </>
    ),
  },
  squidlings: {
    what: "tells the demo how to solve each level",
    note: "The demo plays by the same rules you do, so it also proves each level can be done.",
  },
  snack: {
    what: "places the slalom gates",
    note: "The mountain has no end and is never stored. Every patch of snow works out what stands on it.",
  },
};

function Examples() {
  return (
    <main id="main">
      <section className="band intro">
        <h1>Examples.</h1>
        <p className="lede">
          Seven games you may think you recognise, each written from scratch in Squid and running
          right here. Hover over a game or tab to it for a preview. On a touchscreen, scroll it into
          view. Press Play to take over.
        </p>
        <nav className="contents" aria-label="The examples">
          <ul>
            {games.map(({ id, name }) => (
              <li key={id}>
                <a href={`#${id}`}>{name}</a>
              </li>
            ))}
            <li>
              <a href="#planets">Planets</a>
            </li>
          </ul>
        </nav>
      </section>

      <InkEdge kind="cloud" />
      <div className="ink band arcade">
        {games.map((game) => (
          <article key={game.id} id={game.id} className="cabinet">
            <header>
              <h2>{game.name}</h2>
              <p className="after">In the spirit of {game.after}</p>
            </header>
            <Game game={game} />
            <div className="cabinet-foot">
              <div className="cabinet-text">
                <p>{game.pitch}</p>
                <dl className="keys">
                  {game.keys.map(([keys, action]) => (
                    <div key={keys}>
                      <dt>{keys}</dt>
                      <dd>{action}</dd>
                    </div>
                  ))}
                </dl>
                <Tally {...numbers.games[game.id]} />
                <p className="small">
                  <a href={sourceOf(game.source)}>Read the source of {game.name}</a>
                </p>
              </div>
              <Code
                lang="squid"
                code={gameExcerpts[game.id]}
                dense
                label={`The part of ${game.name} that ${quotes[game.id].what}`}
                note={quotes[game.id].note}
              />
            </div>
          </article>
        ))}

        <section className="orrery" id="planets">
          <div className="orrery-text">
            <h2>Planets.</h2>
            <p>
              Not a game, just nice to look at. The page hands it six numbers and gets a picture
              back: the orbits, the seas, the clouds and the rings.
            </p>
          </div>
          <Planets />
          <div className="orrery-foot">
            <p className="hint">Drag to turn it. Poke it to deal a new one.</p>
            <Tally {...build} />
          </div>
        </section>

        <section className="feature feature-quote">
          <div className="feature-text">
            <h2>Chance is an effect.</h2>
            <p>
              <code>scatter</code> asks <code>Dice.roll</code> where to put each planet. The handler
              starts from a seed, so the same seed always gives you the same sky. A click changes
              just that one number.
            </p>
            <p className="small">
              <a href={links.planets}>Read all {build.lines} lines</a>.
            </p>
          </div>
          <Code
            lang="squid"
            code={excerpts.dice}
            dense
            label="The part of the planets program that rolls its dice through an effect"
          />
        </section>

        <p className="small fineprint">
          Line counts include the drawing library the games share. Each game shows the median of 15{" "}
          <code>squid build</code> runs. We used Squid {numbers.squid} on a {numbers.cpu} by
          default.{" "}
          {games.map(({ id, name }) => {
            const result: { squid?: string; cpu?: string; lines: number } = numbers.games[id];
            return result.cpu
              ? `${name} was measured with Squid ${result.squid} on a ${result.cpu}. `
              : null;
          })}
          The Apex Ink build used a{" "}
          <a href={sourceOf("website/src/games/drive/README.md#working-on-the-race")}>
            development compiler
          </a>{" "}
          on a shared machine. The planets were measured on a {build.cpu.replace(/^AMD /, "")}. The
          games are independent tributes. Their makers have no affiliation with the makers of the
          originals.
        </p>
      </div>
      <InkEdge kind="drips" />
      <div className="band" />
    </main>
  );
}
