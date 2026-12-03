# Opt-in derivation

Use `@[derive(Eq, Hash, Ord, Codec)]` on a data record or sum to synthesize
implementations of the standard structural traits. Select the traits that
callers need.

```squid
import { Eq } from "std/equality"
import { Hash } from "std/hash"
import { Ord } from "std/ord"

@[derive(Eq, Hash, Ord)]
type Ticket is data = $Ticket { number: U32, active: Bool } | $Empty
```

With the native toolchain, run `squid check model.sq` on the module containing
the declaration. The compiler checks the generated implementations, including
the requirements on the fields. See the [language specification](../language/spec.md)
and [standard library](../../std/README.md).

For a persisted format with explicitly versioned variant and field IDs, define
the `Codec` implementation and migrations in source. The earlier schema-based
generator and its format are recorded in the [original derivation guide](https://github.com/mewhhaha/squid-lang/blob/7836b9da281bf6fb43aab955ccec4594e0eeb593/docs/host/derive.md).
