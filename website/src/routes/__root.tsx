import { HeadContent, Link, Outlet, createRootRoute } from "@tanstack/react-router";
import { InkEdge } from "../components/InkEdge";
import { SquidMark } from "../components/SquidMark";
import { links } from "../site";

export const Route = createRootRoute({
  head: () => ({ meta: [{ title: "Squid" }] }),
  component: Root,
  notFoundComponent: NotFound,
});

function Root() {
  return (
    <>
      <HeadContent />
      <a className="skip" href="#main">
        Skip to content
      </a>
      <header className="site-header">
        <Link to="/" className="brand">
          <SquidMark tone="solid" />
          <span>Squid</span>
        </Link>
        <nav className="site-nav" aria-label="Site">
          <Link to="/examples">Examples</Link>
          <Link to="/tour">Tour</Link>
          <Link to="/" hash="specs" className="nav-wide">
            Specs
          </Link>
          <a href={links.repo} className="nav-wide">
            GitHub
          </a>
          <Link to="/" hash="get" className="button button-small">
            Get Squid
          </Link>
        </nav>
      </header>
      <Outlet />
      <InkEdge kind="cloud" />
      <footer className="site-footer ink">
        <SquidMark />
        <p>
          Squid is open source under the <a href={links.license}>MIT license</a>. The language can
          change before 1.0.
        </p>
        <nav aria-label="More about Squid">
          <a href={links.repo}>GitHub</a>
          <a href={links.releases}>Download</a>
          <a href={links.cheatsheet}>Cheatsheet</a>
          <a href={links.guide}>Guide</a>
          <a href={links.benchmarks}>Benchmarks</a>
        </nav>
      </footer>
    </>
  );
}

function NotFound() {
  return (
    <main id="main" className="lost">
      <h1>Nothing here but water.</h1>
      <p>That page does not exist, or it swam off.</p>
      <Link to="/" className="button">
        Back to the squid
      </Link>
    </main>
  );
}
