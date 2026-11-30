# Beat Goose performance branch

The Squid baseline is `a8caf073`. All timed runs check the complete output
packet against the pinned Goose reference. Timings are child user and system
CPU, with baseline, candidate and Goose rotated on the recorded logical core.

## Response serialization

| Requests | Baseline CPU | Candidate CPU | Goose CPU | Paired CPU reduction |
| ---: | ---: | ---: | ---: | ---: |
| 100,000 | 32.40 ms | 22.12 ms | 28.18 ms | 31.9% |
| 400,000 | 128.56 ms | 87.01 ms | 111.27 ms | 32.5% |
| 1,600,000 | 513.61 ms | 348.25 ms | 443.59 ms | 32.3% |

The serializer hashes dynamic bytes as it emits fields and advances the FNV-1a
state across each fixed fragment using one multiplication and a low-byte
lookup. The writer emits the same bytes. The correctness run compared 256
complete serialized responses and verified every individual hash against the
byte loop on all 400,000 medium inputs. Interleaving two independent hashes
saved 19.3% in the first screen. Interleaving three or four saved less, and
the fixed fragments performed better at all three sizes.

[Medium samples](respond-confirm.json) · [Small samples](respond-small.json) ·
[Large samples](respond-large.json) · [Correctness witness](respond-verify.json).
