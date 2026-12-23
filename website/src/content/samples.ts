// Shown on the home page. The tour's code lives in samples/tour, one file per language.

export const install = `squid check examples/streams.sq
squid run examples/streams.sq run 7      # 7
squid run examples/streams.sq summary 7  # #[7, 16]
squid run examples/effects.sq run 2      # #[42, 5]
squid run examples/effects.sq run 8      # #[8, 7]
squid guide effects
`;

export const loop = `# Runs, and reloads when you save.
pen dev

# Wait for the last edit, then look.
pen live built shot=after

# Turn a knob, or send an event.
pen live tune=GRAVITY=12
pen live game=SPAWN_CRAB
`;
