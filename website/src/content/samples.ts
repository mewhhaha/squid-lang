// Shown on the home page. The tour's code lives in samples/tour, one file per language.

export const install = `squid run examples/scalar.sq answer
squid check app.sq
squid build app.sq app.wasm --aot -o app
`;
