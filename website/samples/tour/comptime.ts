// The fields again, as an object that exists at run time.
const playerFields = {
  id: { fieldId: 10 },
  hp: { fieldId: 20 },
  cachedScore: { skip: true },
} as const;

type Player = Record<keyof typeof playerFields, number>;

function encodeFields(val: Player): number[] {
  const out: number[] = [];
  for (const [name, tags] of Object.entries(playerFields)) {
    if ("fieldId" in tags) {
      out.push(tags.fieldId, val[name as keyof Player]);
    }
  }
  return out;
}

console.log(encodeFields({ id: 7, hp: 100, cachedScore: 0 })); // [10, 7, 20, 100]
